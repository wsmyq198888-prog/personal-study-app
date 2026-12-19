import Foundation
import CoreML
import CryptoKit

// MARK: - Silero VAD（端侧人声检测）
// 模型：Silero VAD v6.0.0（Silero Team，MIT），CoreML fp16 转换版
// （FluidInference 转换，MIT；经 paean-ai/silero-vad-swift 仓库取得，MIT）。
// 封装逻辑参考 paean-ai/silero-vad-swift 的 SileroVAD.swift（MIT），
// 改为内嵌模型运行时解码（见 SileroVADModelData.swift），零 SPM 依赖、
// 零构建脚本，自签零风险。模型加载/校验失败时整体降级关闭，
// 语音讲题退回原有「识别文本打断 + 0.7 秒停顿收尾」路径，不崩不卡。

/// Silero VAD CoreML 推理：16kHz 单声道、每帧 576 采样（36ms），
/// 输出人声概率 0~1，LSTM 状态跨帧携带。非线程安全，只在专用串行队列调用。
final class SageSileroVAD {
    static let sampleRate = 16000
    static let chunkSize = 576

    private let model: MLModel
    private var hiddenState: MLMultiArray
    private var cellState: MLMultiArray
    private static let stateShape: [NSNumber] = [1, 128]

    init(modelURL: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        model = try MLModel(contentsOf: modelURL, configuration: config)
        hiddenState = try MLMultiArray(shape: Self.stateShape, dataType: .float32)
        cellState = try MLMultiArray(shape: Self.stateShape, dataType: .float32)
    }

    func process(_ samples: [Float]) throws -> Float {
        guard samples.count == Self.chunkSize else {
            throw NSError(domain: "SageSileroVAD", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "chunk 必须是 576 采样"])
        }
        let audioInput = try MLMultiArray(shape: [1, NSNumber(value: Self.chunkSize)], dataType: .float32)
        let pointer = audioInput.dataPointer.bindMemory(to: Float.self, capacity: samples.count)
        for i in 0..<samples.count { pointer[i] = samples[i] }
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "audio_input": MLFeatureValue(multiArray: audioInput),
            "hidden_state": MLFeatureValue(multiArray: hiddenState),
            "cell_state": MLFeatureValue(multiArray: cellState),
        ])
        let result = try model.prediction(from: provider)
        if let newH = result.featureValue(for: "new_hidden_state")?.multiArrayValue {
            hiddenState = newH
        }
        if let newC = result.featureValue(for: "new_cell_state")?.multiArrayValue {
            cellState = newC
        }
        guard let output = result.featureValue(for: "vad_output")?.multiArrayValue else {
            throw NSError(domain: "SageSileroVAD", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "模型无 vad_output"])
        }
        return output[0].floatValue
    }

    func reset() {
        hiddenState = (try? MLMultiArray(shape: Self.stateShape, dataType: .float32)) ?? hiddenState
        cellState = (try? MLMultiArray(shape: Self.stateShape, dataType: .float32)) ?? cellState
    }

    /// 把内嵌 base64 模型解码到 Application Support 并逐文件校验 SHA-256。
    /// 已存在且校验通过则直接复用；任何一步失败返回 nil（上层降级关闭 VAD）。
    static func materializeModel() -> URL? {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let modelDir = support.appendingPathComponent("SageVAD/silero_vad.mlmodelc", isDirectory: true)
        for file in SileroVADModelData.files {
            let dest = modelDir.appendingPathComponent(file.relativePath)
            if let existing = try? Data(contentsOf: dest), sha256Hex(existing) == file.sha256 {
                continue
            }
            guard let data = Data(base64Encoded: file.base64Chunks.joined()),
                  sha256Hex(data) == file.sha256 else {
                return nil
            }
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try data.write(to: dest, options: .atomic)
            } catch {
                return nil
            }
        }
        return modelDir
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - VAD 引擎（重采样 + 状态机）
// 职责只有两件：AI 说话/思考时用户开口即打断；聆听时说完自动断句。
// 阈值保守：外放（回声残留风险高）门槛更高、需更多连续帧；
// 耳机/蓝牙门槛低、反应更快。断句静音 0.8 秒，不短于原有 0.7 秒停顿判定，
// 不误切思考停顿。原有识别文本打断、按钮打断、回声文本过滤全部保留并行。
final class SageVADEngine: @unchecked Sendable {
    enum Mode {
        case off        // 静音/挂断：不喂音频、不判定
        case listening  // 聆听用户：人声开始预热、说完断句
        case speaking   // AI 思考/朗读：用户开口即打断
    }

    // 可调阈值（真机按外放/耳机手感微调只改这里）
    static let speechThreshold: Float = 0.50            // 聆听时判定「在说话」
    static let silenceThreshold: Float = 0.35           // 聆听时判定「已停下」
    static let interruptThresholdSpeaker: Float = 0.65  // 外放打断门槛（防回声误触发）
    static let interruptThresholdHeadphones: Float = 0.50
    static let interruptFramesSpeaker = 4               // 连续 4 帧 ≈144ms
    static let interruptFramesHeadphones = 3            // 连续 3 帧 ≈108ms
    static let echoGuardSeconds: TimeInterval = 0.20    // AI 刚开口 0.2 秒内不打断（回声起音保护）
    static let endOfSpeechSilenceSeconds: TimeInterval = 0.8
    private static let frameSeconds: TimeInterval = 0.036  // 576/16000

    var onInterrupt: (@Sendable () -> Void)?
    var onSpeechStart: (@Sendable () -> Void)?
    var onEndOfSpeech: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "sage.vad", qos: .userInitiated)
    private var vad: SageSileroVAD?
    private var loadAttempted = false
    private var inferenceFailures = 0
    private var mode: Mode = .off
    private var speakerOutput = true
    private var modeSince = Date.distantPast
    private var consecutiveSpeechFrames = 0
    private var silenceFrames = 0
    private var speechSeen = false

    // 音频线程喂入侧（锁保护）：任意采样率 → 16kHz 线性重采样 → 576 帧切分。
    // 线性插值无抗混叠滤波，对人声概率判定足够；识别仍走原始音频不受影响。
    private let feedLock = NSLock()
    private var modeMirror: Mode = .off
    private var inputCarry: [Float] = []
    private var readPos: Double = 0
    private var pending16k: [Float] = []

    /// 进通话时后台预加载模型（解码+校验+CoreML 编译），首轮打断不等待。
    func preload() {
        queue.async { [weak self] in self?.ensureLoaded() }
    }

    func setMode(_ newMode: Mode, speakerOutput: Bool = true) {
        feedLock.lock()
        modeMirror = newMode
        if newMode == .off {
            inputCarry.removeAll()
            pending16k.removeAll()
            readPos = 0
        }
        feedLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.mode = newMode
            self.speakerOutput = speakerOutput
            self.modeSince = Date()
            self.consecutiveSpeechFrames = 0
            self.silenceFrames = 0
            self.speechSeen = false
            self.vad?.reset()
        }
    }

    /// AI 本轮第一次真正出声时调用：回声保护计时从出声起算，不从思考起算。
    func markAssistantSpeechStarted() {
        queue.async { [weak self] in
            guard let self, self.mode == .speaking else { return }
            self.modeSince = Date()
            self.consecutiveSpeechFrames = 0
        }
    }

    func reset() {
        feedLock.lock()
        inputCarry.removeAll()
        pending16k.removeAll()
        readPos = 0
        feedLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.consecutiveSpeechFrames = 0
            self.silenceFrames = 0
            self.speechSeen = false
            self.vad?.reset()
        }
    }

    /// 音频 tap 回调调用（音频线程）：只做重采样切帧，推理在串行队列。
    func feed(samples: [Float], sampleRate: Double) {
        guard sampleRate > 0, !samples.isEmpty else { return }
        var chunks: [[Float]] = []
        feedLock.lock()
        if modeMirror != .off {
            inputCarry.append(contentsOf: samples)
            let step = sampleRate / Double(SageSileroVAD.sampleRate)
            while readPos + 1 < Double(inputCarry.count) {
                let i = Int(readPos)
                let frac = Float(readPos - Double(i))
                pending16k.append(inputCarry[i] * (1 - frac) + inputCarry[i + 1] * frac)
                readPos += step
            }
            let drop = min(Int(readPos), inputCarry.count)
            if drop > 0 {
                inputCarry.removeFirst(drop)
                readPos -= Double(drop)
            }
            while pending16k.count >= SageSileroVAD.chunkSize {
                chunks.append(Array(pending16k.prefix(SageSileroVAD.chunkSize)))
                pending16k.removeFirst(SageSileroVAD.chunkSize)
            }
        }
        feedLock.unlock()
        for chunk in chunks {
            queue.async { [weak self] in self?.process(chunk) }
        }
    }

    private func ensureLoaded() {
        guard !loadAttempted else { return }
        loadAttempted = true
        guard let url = SageSileroVAD.materializeModel() else { return }
        vad = try? SageSileroVAD(modelURL: url)
    }

    private func process(_ chunk: [Float]) {
        guard mode != .off else { return }
        ensureLoaded()
        guard let vad else { return }
        let probability: Float
        do {
            probability = try vad.process(chunk)
            inferenceFailures = 0
        } catch {
            inferenceFailures += 1
            if inferenceFailures == 1 {
                NSLog("Sage VAD 推理失败，降级为文本打断路径：%@", error.localizedDescription)
            }
            if inferenceFailures >= 30 {
                // 连续失败约 1 秒：熔断关闭 VAD，不空转耗电，原有路径继续工作
                self.vad = nil
                mode = .off
                feedLock.lock()
                modeMirror = .off
                feedLock.unlock()
            }
            return
        }
        switch mode {
        case .off:
            return
        case .speaking:
            let threshold = speakerOutput ? Self.interruptThresholdSpeaker
                                          : Self.interruptThresholdHeadphones
            let required = speakerOutput ? Self.interruptFramesSpeaker
                                         : Self.interruptFramesHeadphones
            if probability > threshold {
                consecutiveSpeechFrames += 1
                if consecutiveSpeechFrames >= required,
                   Date().timeIntervalSince(modeSince) > Self.echoGuardSeconds {
                    consecutiveSpeechFrames = 0
                    // 先关判定防重复触发，控制器打断后会切到 listening
                    mode = .off
                    feedLock.lock()
                    modeMirror = .off
                    feedLock.unlock()
                    onInterrupt?()
                }
            } else {
                consecutiveSpeechFrames = 0
            }
        case .listening:
            if probability > Self.speechThreshold {
                silenceFrames = 0
                if !speechSeen {
                    speechSeen = true
                    onSpeechStart?()
                }
            } else if speechSeen, probability < Self.silenceThreshold {
                silenceFrames += 1
                if Double(silenceFrames) * Self.frameSeconds >= Self.endOfSpeechSilenceSeconds {
                    speechSeen = false
                    silenceFrames = 0
                    onEndOfSpeech?()
                }
            }
            // 概率在两阈值之间：保持现状（迟滞），不误判停顿
        }
    }
}
