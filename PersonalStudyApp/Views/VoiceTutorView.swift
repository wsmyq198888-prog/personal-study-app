import SwiftUI
import Speech
import AVFoundation
import UIKit

// MARK: - 语音讲题通话模式
// 像和真人语音通话一样讲题：中文识别 + 流式生成按句朗读 + 随时打断。
// 教学节奏写死在 AIService.voiceSystemPrompt：讲 2-3 步停下来确认懂没懂。

enum VoiceTutorState: Equatable {
    case idle          // 未开始
    case listening     // 聆听用户
    case thinking      // AI 生成中（尚未出声）
    case speaking      // AI 朗读中
    case paused        // 静音/暂停
}

struct VoiceTurn: Identifiable {
    let id = UUID()
    var role: AIChatRole
    var text: String
}

@MainActor
final class VoiceTutorController: NSObject, ObservableObject {
    @Published var state: VoiceTutorState = .idle
    @Published var partialText: String = ""
    @Published var currentSpokenText: String = ""
    @Published var turns: [VoiceTurn] = []
    @Published var audioLevel: CGFloat = 0
    @Published var errorText: String?
    @Published var isMuted: Bool = false
    @Published var savedMessage: String?

    let questionText: String
    let imageData: Data?
    let subject: Subject?
    let sourceMistakeId: String?
    private let database: AppDatabase

    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    // Silero VAD：开口即打断 + 说完断句；加载失败自动降级为原有文本打断路径
    private let vadEngine = SageVADEngine()

    private var streamTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var firstTokenWatchdog: Task<Void, Never>?
    // 反应时长：停顿判定（说完到发请求）压到 0.7 秒；短答/句号结尾再快一点
    private let silenceFinalizeDelay: TimeInterval = 0.7
    private let shortAnswerFinalizeDelay: TimeInterval = 0.45
    // 首段攒够约 12 字就开口，后续整段 36 字衔接保流畅
    private let firstChunkMinLength = 12
    private let laterChunkMinLength = 36
    private var lastFinalizedNormalized: String = ""
    private var lastFinalizedAt: Date = .distantPast
    private var prewarmedThisUtterance = false
    private var preparedImageData: Data?
    private let requestBox = RecognitionRequestBox()
    private var sentenceBuffer: String = ""
    // 流畅度优先：整段攒够再朗读，片段直接排进合成器内部队列无缝衔接，
    // 不再一句一停等 didFinish 才发下一句（那是卡顿主因）。
    private var pendingOriginalTexts: [String] = []   // 已排队未开始念的原文
    private var currentOriginalText: String = ""
    private var activeUtterances: Set<ObjectIdentifier> = []
    // 真人语音包朗读状态：每段合成完且排队样本全部播完才算念完
    private var kokoroChunks: [Int: (synthDone: Bool, scheduled: Int, played: Int)] = [:]
    private var kokoroChunkSeq = 0
    private var kokoroFallbackNotified = false
    private var kokoroFailedThisTurn = false
    private var chunksEnqueuedThisTurn = 0
    private var generationFinished = true
    private var spokenNormalizedAll: String = ""
    private var pickerPausedSpeaking = false
    private var started = false
    // 阶段3·语音量化：说完时刻/首声已记/打断判定时刻，自动计时落记录
    private var lastPartialAt: Date?
    private var speechEndedAt: Date?
    private var firstVoiceRecordedThisTurn = true
    private var interruptionObserver: NSObjectProtocol?

    init(questionText: String, imageData: Data?, subject: Subject?, sourceMistakeId: String?, database: AppDatabase) {
        self.questionText = questionText
        self.imageData = imageData
        self.subject = subject
        self.sourceMistakeId = sourceMistakeId
        self.database = database
        super.init()
        synthesizer.delegate = self
        vadEngine.onInterrupt = { [weak self] in
            Task { @MainActor in
                guard let self, !self.isMuted,
                      self.state == .speaking || self.state == .thinking else { return }
                let interruptDetectedAt = Date()
                // VAD 判定用户开口：立刻停朗读/生成转聆听，
                // 用户这句由常开识别接住（比等识别出字再打断快约半秒）
                self.interrupt(manual: false)
                VoiceTestStore.add(VoiceTestRecord(
                    kind: "interrupt",
                    seconds: Date().timeIntervalSince(interruptDetectedAt),
                    note: "VAD开口判定→停声"))
            }
        }
        vadEngine.onSpeechStart = { [weak self] in
            Task { @MainActor in
                guard let self, self.state == .listening, !self.prewarmedThisUtterance else { return }
                self.prewarmedThisUtterance = true
                AIService.prewarm(config: self.voiceConfig(hasImage: false))
            }
        }
        vadEngine.onEndOfSpeech = { [weak self] in
            Task { @MainActor in
                guard let self, self.state == .listening,
                      !self.partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                // VAD 判定说完（静音 0.8 秒，不短于原 0.7 秒停顿判定）且已有识别文字：收尾发送
                self.finalizeUserUtterance()
            }
        }
    }

    private var isSpeakerOutput: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }

    /// VAD 模式跟随通话状态：思考/朗读=听打断，聆听=听断句，静音/挂断=关。
    private func syncVADMode() {
        if isMuted {
            vadEngine.setMode(.off)
            return
        }
        switch state {
        case .speaking, .thinking:
            vadEngine.setMode(.speaking, speakerOutput: isSpeakerOutput)
        case .listening:
            vadEngine.setMode(.listening)
        case .idle, .paused:
            vadEngine.setMode(.off)
        }
    }

    // MARK: 生命周期

    func start() {
        guard !started else { return }
        started = true
        let config = AIConfig.load()
        guard config.isConfigured else {
            errorText = "还没配置 AI 接口，请先去设置里填 B.AI 密钥。"
            return
        }
        // 进通话界面立刻预热连接（与权限弹窗并行），首轮请求免握手等待
        AIService.prewarm(config: voiceConfig(hasImage: imageData != nil))
        // VAD 模型后台预加载（解码校验+CoreML 编译），首轮打断不等待
        vadEngine.preload()
        // 真人语音包模型后台预加载，首句不等加载
        if KokoroPack.isActive { KokoroEngine.shared.preload() }
        // 题目图片提前在后台压缩，开场请求不卡在图片处理上
        if let imageData {
            Task.detached(priority: .userInitiated) { [weak self] in
                let compressed = Self.compressForVoice(imageData)
                await MainActor.run { self?.preparedImageData = compressed }
            }
        }
        requestPermissions { [weak self] granted, message in
            guard let self else { return }
            if granted {
                self.configureAudioSession()
                self.observeInterruptions()
                self.beginConversation()
            } else {
                self.errorText = message
            }
        }
    }

    func endCall() {
        vadEngine.setMode(.off)
        vadEngine.reset()
        streamTask?.cancel()
        silenceTask?.cancel()
        firstTokenWatchdog?.cancel()
        synthesizer.stopSpeaking(at: .immediate)
        KokoroSpeaker.shared.stop()
        kokoroChunks.removeAll()
        stopRecognition()
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
        started = false
    }

    func toggleMute() {
        // 任何状态都立刻生效：静音停识别，取消静音立刻恢复识别
        isMuted.toggle()
        if isMuted {
            stopRecognition()
            if state == .listening { state = .paused }
        } else {
            if state == .paused || state == .idle { state = .listening }
            startRecognition()
        }
        syncVADMode()
    }

    /// 手动打断：任何状态都立刻生效，禁止无反应。
    /// 说话/思考中：停朗读、取消生成、转聆听；
    /// 聆听/静音中：清掉半句、重启识别会话、切聆听等用户说话（静音时保持静音态）。
    func interrupt(manual: Bool = true) {
        synthesizer.stopSpeaking(at: .immediate)
        KokoroSpeaker.shared.stop()
        kokoroChunks.removeAll()
        streamTask?.cancel()
        silenceTask?.cancel()
        firstTokenWatchdog?.cancel()
        pendingOriginalTexts.removeAll()
        activeUtterances.removeAll()
        currentOriginalText = ""
        sentenceBuffer = ""
        spokenNormalizedAll = ""
        generationFinished = true
        currentSpokenText = ""
        if manual { partialText = "" }
        if isMuted {
            state = .paused
        } else {
            state = .listening
            if manual {
                // 手动按下：重启识别会话（引擎不停），立刻是干净的聆听状态
                stopRecognition(keepEngine: true)
                startRecognition()
            } else if recognitionTask == nil {
                // 语音打断：识别会话继续跑，不丢用户正在说的话
                startRecognition()
            }
        }
        syncVADMode()
    }

    private func requestPermissions(completion: @escaping (Bool, String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                switch status {
                case .authorized:
                    if #available(iOS 17.0, *) {
                        Task {
                            let granted = await AVAudioApplication.requestRecordPermission()
                            await MainActor.run {
                                completion(granted, granted ? nil : "麦克风权限被拒绝，请在系统设置里允许 Sage 使用麦克风和语音识别。")
                            }
                        }
                    } else {
                        AVAudioSession.sharedInstance().requestRecordPermission { granted in
                            DispatchQueue.main.async {
                                completion(granted, granted ? nil : "麦克风权限被拒绝，请在系统设置里允许 Sage 使用麦克风和语音识别。")
                            }
                        }
                    }
                case .denied, .restricted:
                    completion(false, "语音识别权限被拒绝，请在系统设置里允许 Sage 使用语音识别和麦克风。")
                case .notDetermined:
                    completion(false, "语音识别权限尚未确定，请重试。")
                @unknown default:
                    completion(false, "语音识别不可用，请检查系统设置。")
                }
            }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // playAndRecord + voiceChat：系统回声消除，降低朗读被自己识别的概率
        try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
        // 较大的 IO 缓冲换取朗读连续性，避免小缓冲下的一卡一卡
        try? session.setPreferredIOBufferDuration(0.02)
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in
                if type == .began {
                    self.synthesizer.pauseSpeaking(at: .immediate)
                    KokoroSpeaker.shared.pause()
                    self.stopRecognition()
                } else if type == .ended {
                    self.configureAudioSession()
                    self.synthesizer.continueSpeaking()
                    KokoroSpeaker.shared.resume()
                    if !self.isMuted, self.state == .listening { self.startRecognition() }
                }
            }
        }
    }

    // MARK: 对话

    private func beginConversation() {
        let intro: String
        if imageData != nil || !questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            intro = "请开始语音讲这道题。先用一句话说清这道题考什么，然后讲第一步，讲完停下来问我懂了没有。"
        } else {
            intro = "你好，我想语音聊一道题。请先简短打个招呼，问我想讲哪道题或哪个知识点。"
        }
        sendUserTurn(intro, isOpening: true)
    }

    private func voiceConfig(hasImage: Bool) -> AIConfig {
        var config = AIConfig.load()
        let defaults = UserDefaults.standard
        let voiceModel = (defaults.string(forKey: AISettingsKeys.voiceModelName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 带图的第一轮必须用能看图的主模型；之后默认快速模型保证反应
        if !hasImage {
            if !voiceModel.isEmpty {
                config.model = voiceModel
            } else if !config.lightModel.isEmpty {
                config.model = config.lightModel
                if !config.lightAPIKey.isEmpty { config.apiKey = config.lightAPIKey }
            } else {
                config.model = "claude-haiku-5.5"
            }
        }
        config.streaming = true
        return config
    }

    private func sendUserTurn(_ text: String, isOpening: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isOpening {
            turns.append(VoiceTurn(role: .user, text: trimmed))
        }
        partialText = ""
        state = .thinking
        generationFinished = false
        sentenceBuffer = ""
        pendingOriginalTexts.removeAll()
        activeUtterances.removeAll()
        kokoroChunks.removeAll()
        kokoroFallbackNotified = false
        kokoroFailedThisTurn = false
        currentOriginalText = ""
        spokenNormalizedAll = ""
        chunksEnqueuedThisTurn = 0

        var messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: AIService.voiceSystemPrompt(subject: subject) + "\n" + AgentCenter.shared.profileContext(database: database))
        ]
        // 历史轮次裁剪：只带最近 8 轮且单轮截断，上下文越短模型首字越快
        for turn in turns.suffix(8) {
            let limit = turn.role == .assistant ? 300 : 200
            messages.append(AIChatMessage(role: turn.role, text: String(turn.text.prefix(limit))))
        }
        let attachImage = isOpening ? (preparedImageData ?? imageData) : nil
        var userText = trimmed
        if isOpening, !questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userText += "\n题目文字：\(String(questionText.prefix(1000)))"
        }
        messages.append(AIChatMessage(role: .user, text: userText, imageData: attachImage))

        let config = voiceConfig(hasImage: attachImage != nil)
        let database = self.database
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            guard let self else { return }
            var fullText = ""
            // 首字看门狗：15 秒没等到第一个字就停下立刻提示，不让用户干等
            self.firstTokenWatchdog?.cancel()
            self.firstTokenWatchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled, self.state == .thinking else { return }
                self.streamTask?.cancel()
                self.generationFinished = true
                self.errorText = "AI 这次反应太慢，已停下。检查网络后点打断再说一次。"
                self.state = self.isMuted ? .paused : .listening
                if !self.isMuted { self.startRecognition() }
                self.syncVADMode()
            }
            do {
                let stream = AIService.streamChat(
                    config: config,
                    messages: messages,
                    purpose: "voice_tutor",
                    contextId: "voice-\(self.sourceMistakeId ?? "free")",
                    useCache: false,
                    database: database,
                    maxTokens: 600,
                    requestTimeout: 30
                )
                for try await event in stream {
                    if Task.isCancelled { return }
                    switch event {
                    case .delta(let delta):
                        if fullText.isEmpty { self.firstTokenWatchdog?.cancel() }
                        fullText += delta
                        self.enqueueSentences(from: delta, flush: false)
                    case .finished:
                        break
                    }
                }
                if Task.isCancelled { return }
                self.enqueueSentences(from: "", flush: true)
                self.generationFinished = true
                let finalText = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !finalText.isEmpty {
                    self.turns.append(VoiceTurn(role: .assistant, text: finalText))
                }
                self.maybeFinishSpeaking()
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                self.firstTokenWatchdog?.cancel()
                self.generationFinished = true
                self.errorText = "AI 回复失败：\(chineseErrorMessage(error))。检查网络后点麦克风再说一次。"
                self.state = .listening
                if !self.isMuted { self.startRecognition() }
                self.syncVADMode()
            }
        }
        // 生成期间保持识别开着，方便语音打断；VAD 同步切到听打断模式
        if !isMuted { startRecognition() }
        syncVADMode()
    }

    // MARK: 语音识别（常开，支持打断）

    private func startRecognition() {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            if state == .listening { errorText = "语音识别暂不可用，请检查网络或稍后再试。" }
            return
        }
        if recognitionTask != nil { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        recognitionRequest = request
        requestBox.request = request

        // 引擎已在跑（上一句刚收尾/打断重启）：只换识别请求，
        // 不停引擎、不重装 tap，省掉每轮停启麦克风的几百毫秒
        if audioEngine.isRunning {
            beginRecognitionTask(recognizer: recognizer, request: request)
            return
        }
        let inputNode = audioEngine.inputNode
        // 系统回声消除（AEC）+ 降噪 + 自动增益：必须在引擎启动前开启，
        // 开启后输入格式可能变化，所以先开再读格式装 tap。
        // 失败不崩：降级回原路径（voiceChat 模式本身仍有系统回声抑制），
        // 回声文本过滤与 VAD 高门槛继续兜底。
        if !inputNode.isVoiceProcessingEnabled {
            try? inputNode.setVoiceProcessingEnabled(true)
        }
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorText = "麦克风暂时不可用，请检查权限后重试。"
            return
        }
        inputNode.removeTap(onBus: 0)
        // 大缓冲减少回调次数；电平计算抽样 + 节流到约 8fps，
        // 不让识别回调挤占主线程导致朗读/界面卡顿
        var lastLevelUpdate = Date.distantPast
        let box = requestBox
        let vad = vadEngine
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            box.request?.append(buffer)
            // 同一份回声消除后的音频喂 VAD（内部重采样到 16kHz 切 36ms 帧）
            if let channel = buffer.floatChannelData?[0] {
                let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                vad.feed(samples: samples, sampleRate: buffer.format.sampleRate)
            }
            let now = Date()
            guard now.timeIntervalSince(lastLevelUpdate) > 0.12 else { return }
            lastLevelUpdate = now
            if let channel = buffer.floatChannelData?[0] {
                let frames = Int(buffer.frameLength)
                var sum: Float = 0
                var count = 0
                var i = 0
                while i < frames { sum += channel[i] * channel[i]; count += 1; i += 8 }
                let rms = count > 0 ? sqrt(sum / Float(count)) : 0
                let level = CGFloat(min(1, rms * 8))
                DispatchQueue.main.async { [weak self] in
                    guard let self, abs(self.audioLevel - level) > 0.03 else { return }
                    self.audioLevel = level
                }
            }
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorText = "麦克风启动失败：\(chineseErrorMessage(error))"
            return
        }
        beginRecognitionTask(recognizer: recognizer, request: request)
    }

    private func beginRecognitionTask(recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest) {
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                // 已被新一轮识别替换的旧会话回调直接忽略，
                // 防止旧会话的取消回调误杀新会话/停引擎
                guard self.recognitionRequest === request else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.handlePartial(text, isFinal: result.isFinal)
                }
                if error != nil || (result?.isFinal ?? false) {
                    self.stopRecognition(keepEngine: true)
                    // 聆听状态下识别会话结束（静音超时等）自动重启，保持常听
                    if self.state == .listening, !self.isMuted {
                        try? await Task.sleep(nanoseconds: 80_000_000)
                        if self.state == .listening, !self.isMuted { self.startRecognition() }
                    }
                }
            }
        }
    }

    /// keepEngine=true 时只结束识别会话、引擎与 tap 继续跑，
    /// 下一轮识别立刻接上（收尾发请求/打断重启都走这条快路）。
    private func stopRecognition(keepEngine: Bool = false) {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        requestBox.request = nil
        if !keepEngine {
            if audioEngine.isRunning { audioEngine.stop() }
            audioEngine.inputNode.removeTap(onBus: 0)
            audioLevel = 0
        }
    }

    /// 题目图片压缩：长边 1280、JPEG 0.75，后台线程执行，减小上传与模型看图耗时。
    nonisolated static func compressForVoice(_ data: Data) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let maxSide: CGFloat = 1280
        let size = image.size
        guard max(size.width, size.height) > maxSide else {
            return image.jpegData(compressionQuality: 0.75) ?? data
        }
        let scale = maxSide / max(size.width, size.height)
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.75) ?? data
    }

    private func normalized(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !"，。！？；：、,.!?;:\"'“”‘’()（）".contains($0) }
    }

    private func handlePartial(_ text: String, isFinal: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let stopWords = ["等一下", "等一等", "停一下", "没懂", "听不懂", "不理解", "先停"]
        let isStop = stopWords.contains { trimmed.contains($0) }

        if state == .speaking || state == .thinking {
            // 刚收尾那句的识别残留（同一句被重复上报）不算打断
            let heardNow = normalized(trimmed)
            if Date().timeIntervalSince(lastFinalizedAt) < 3,
               !lastFinalizedNormalized.isEmpty,
               lastFinalizedNormalized.contains(heardNow) || heardNow == lastFinalizedNormalized {
                return
            }
            // 回声过滤：识别到的若是 AI 正在念的内容，忽略
            let heard = normalized(trimmed)
            if !isStop, heard.count >= 2, spokenNormalizedAll.contains(heard) {
                return
            }
            if isStop || heard.count >= 3 {
                // 语音打断：立刻停朗读与生成，用户这句作为新一轮输入
                let interruptDetectedAt = Date()
                interrupt(manual: false)
                VoiceTestStore.add(VoiceTestRecord(
                    kind: "interrupt",
                    seconds: Date().timeIntervalSince(interruptDetectedAt),
                    note: "文本判定→停声"))
                partialText = trimmed
                scheduleSilenceFinalize()
            }
            return
        }

        guard state == .listening else { return }
        partialText = trimmed
        lastPartialAt = Date()
        // 用户一开口就预热连接（不提前发请求），说完发请求时连接已就绪
        if !prewarmedThisUtterance {
            prewarmedThisUtterance = true
            AIService.prewarm(config: voiceConfig(hasImage: false))
        }
        if isFinal {
            finalizeUserUtterance()
        } else {
            scheduleSilenceFinalize()
        }
    }

    private func scheduleSilenceFinalize() {
        silenceTask?.cancel()
        // 停顿判定 0.7 秒（原 1.2 秒）；短答（懂了/继续/没懂）或句号结尾 0.45 秒立刻发
        let text = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortAnswers = ["懂了", "理解了", "继续", "没懂", "听不懂", "不理解", "好", "嗯", "对", "会了", "明白了"]
        let isShort = text.count <= 6 && shortAnswers.contains { text.contains($0) }
        let delay = (isShort || text.hasSuffix("。") || text.hasSuffix("？")) ? shortAnswerFinalizeDelay : silenceFinalizeDelay
        silenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.state == .listening { self.finalizeUserUtterance() }
        }
    }

    private func finalizeUserUtterance() {
        let text = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, state == .listening else { return }
        partialText = ""
        prewarmedThisUtterance = false
        speechEndedAt = lastPartialAt ?? Date()
        firstVoiceRecordedThisTurn = false
        lastFinalizedNormalized = normalized(text)
        lastFinalizedAt = Date()
        // 轻震动确认「听到了」，界面立刻切思考中，等待可感知
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // 只结束识别会话、引擎不停，sendUserTurn 里立刻接上新识别听打断
        stopRecognition(keepEngine: true)
        sendUserTurn(text)
    }

    // MARK: 按句朗读

    /// 流畅度第一：攒够完整意群再发声。首段短一点保证开口快，
    /// 后续段落合并多句（约 36 字以上）整段排进合成器队列，
    /// 段与段之间由系统无缝衔接，不再一句一卡。
    private func enqueueSentences(from delta: String, flush: Bool) {
        sentenceBuffer += delta
        let terminators: Set<Character> = ["。", "！", "？", "；", "\n"]
        while true {
            let minLength = chunksEnqueuedThisTurn == 0 ? firstChunkMinLength : laterChunkMinLength
            if let lastTerm = sentenceBuffer.lastIndex(where: { terminators.contains($0) }) {
                let head = String(sentenceBuffer[...lastTerm])
                if head.count >= minLength || flush {
                    sentenceBuffer = String(sentenceBuffer[sentenceBuffer.index(after: lastTerm)...])
                    enqueueChunk(head)
                    continue
                }
            }
            if chunksEnqueuedThisTurn == 0, sentenceBuffer.count >= 24 {
                // 首句太长还没句号：在逗号处先开口，不等整句生成完
                if let cut = sentenceBuffer.lastIndex(where: { "，、：".contains($0) }),
                   sentenceBuffer.distance(from: sentenceBuffer.startIndex, to: cut) >= 10 {
                    let head = String(sentenceBuffer[...cut])
                    sentenceBuffer = String(sentenceBuffer[sentenceBuffer.index(after: cut)...])
                    enqueueChunk(head)
                    continue
                }
            }
            if sentenceBuffer.count >= 90 {
                // 长时间没有句末标点：在最后一个逗号/顿号处切，避免干等
                let cut = sentenceBuffer.lastIndex(where: { "，、：".contains($0) }) ?? sentenceBuffer.index(sentenceBuffer.startIndex, offsetBy: 60)
                let head = String(sentenceBuffer[...cut])
                sentenceBuffer = String(sentenceBuffer[sentenceBuffer.index(after: cut)...])
                enqueueChunk(head)
                continue
            }
            break
        }
        if flush {
            let rest = sentenceBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { enqueueChunk(rest) }
            sentenceBuffer = ""
        }
        maybeFinishSpeaking()
    }

    /// 首声时刻：系统声音 didStart / 真人包首片排队时记首字延迟（每轮一次）。
    private func markFirstVoiceIfNeeded() {
        guard !firstVoiceRecordedThisTurn, let ended = speechEndedAt else { return }
        firstVoiceRecordedThisTurn = true
        let seconds = Date().timeIntervalSince(ended)
        if seconds >= 0 && seconds < 120 {
            VoiceTestStore.add(VoiceTestRecord(kind: "firstVoice", seconds: seconds,
                                               note: "说完→出声"))
        }
    }

    private func enqueueChunk(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 2 else { return }
        chunksEnqueuedThisTurn += 1
        if chunksEnqueuedThisTurn == 1 {
            // 本轮第一次出声：VAD 回声保护计时从此刻起算
            vadEngine.markAssistantSpeechStarted()
        }
        pendingOriginalTexts.append(cleaned)
        spokenNormalizedAll += normalized(cleaned)
        state = .speaking
        if KokoroPack.isActive, !kokoroFailedThisTurn {
            enqueueKokoroChunk(cleaned)
            return
        }
        let utterance = SageVoice.makeUtterance(Self.speakable(cleaned))
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        activeUtterances.insert(ObjectIdentifier(utterance))
        synthesizer.speak(utterance)
    }

    /// 真人语音包朗读一段：合成样本分片排队连读，首片即出声；
    /// 合成失败自动回退系统声音念这一段，并中文提示（每轮只提示一次）。
    private func enqueueKokoroChunk(_ cleaned: String) {
        kokoroChunkSeq += 1
        let chunkId = kokoroChunkSeq
        kokoroChunks[chunkId] = (synthDone: false, scheduled: 0, played: 0)
        let rate = UserDefaults.standard.object(forKey: AISettingsKeys.voiceRate) as? Double ?? 0.48
        let speed = Float(min(max(rate / 0.48, 0.7), 1.4))
        var firstBuffer = true
        KokoroSpeaker.shared.speak(
            text: Self.speakable(cleaned),
            sid: KokoroPack.selectedSid,
            speed: speed,
            onBufferScheduled: { [weak self] in
                guard let self, self.kokoroChunks[chunkId] != nil else { return }
                self.kokoroChunks[chunkId]?.scheduled += 1
                if firstBuffer {
                    firstBuffer = false
                    self.markFirstVoiceIfNeeded()
                    if !self.pendingOriginalTexts.isEmpty {
                        self.currentOriginalText = self.pendingOriginalTexts.removeFirst()
                        self.currentSpokenText = self.currentOriginalText
                    }
                }
            },
            onBufferPlayed: { [weak self] in
                guard let self, self.kokoroChunks[chunkId] != nil else { return }
                self.kokoroChunks[chunkId]?.played += 1
                self.maybeFinishSpeaking()
            },
            onSynthDone: { [weak self] success in
                guard let self, self.kokoroChunks[chunkId] != nil else { return }
                self.kokoroChunks[chunkId]?.synthDone = true
                if (self.kokoroChunks[chunkId]?.scheduled ?? 0) == 0 {
                    // 一个样本都没合成出来才整段回退，避免与已播部分重叠重复；
                    // 本轮后续段落直接走系统声音，不再反复失败
                    self.kokoroFailedThisTurn = true
                    if !self.kokoroFallbackNotified {
                        self.kokoroFallbackNotified = true
                        self.errorText = "真人语音包这次没合成出来，已自动改用系统声音继续讲。"
                    }
                    let utterance = SageVoice.makeUtterance(Self.speakable(cleaned))
                    utterance.preUtteranceDelay = 0
                    utterance.postUtteranceDelay = 0
                    self.activeUtterances.insert(ObjectIdentifier(utterance))
                    self.synthesizer.speak(utterance)
                }
                self.maybeFinishSpeaking()
            }
        )
    }

    /// 通话中换声音：停掉当前朗读，把正在念和排队的段落用新声音重念一遍立刻生效。
    func applyVoiceChange() {
        let remaining = ([currentOriginalText] + pendingOriginalTexts)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !remaining.isEmpty, state == .speaking || state == .thinking else { return }
        synthesizer.stopSpeaking(at: .immediate)
        KokoroSpeaker.shared.stop()
        kokoroChunks.removeAll()
        activeUtterances.removeAll()
        pendingOriginalTexts.removeAll()
        currentOriginalText = ""
        for text in remaining { enqueueChunk(text) }
    }

    /// 打开换声音面板时暂停朗读（试听不与讲解重叠），关掉后继续。
    func setVoicePickerPresented(_ presented: Bool) {
        if presented {
            if synthesizer.isSpeaking || KokoroSpeaker.shared.isPlaying {
                pickerPausedSpeaking = true
                synthesizer.pauseSpeaking(at: .immediate)
                KokoroSpeaker.shared.pause()
            }
        } else if pickerPausedSpeaking {
            pickerPausedSpeaking = false
            synthesizer.continueSpeaking()
            KokoroSpeaker.shared.resume()
        }
    }

    private func maybeFinishSpeaking() {
        let kokoroDone = kokoroChunks.values.allSatisfy { $0.synthDone && $0.played >= $0.scheduled }
        guard generationFinished, activeUtterances.isEmpty, pendingOriginalTexts.isEmpty, kokoroDone else { return }
        if state == .speaking || state == .thinking {
            state = isMuted ? .paused : .listening
            currentSpokenText = ""
            if !isMuted { startRecognition() }
            syncVADMode()
        }
    }

    /// 把公式与 Markdown 转成口语读法，避免念符号。
    static func speakable(_ text: String) -> String {
        var s = text
        let replacements: [(String, String)] = [
            ("$$", ""), ("$", ""), ("**", ""), ("#", ""),
            ("\\frac", "分之"), ("\\sqrt", "根号"), ("\\times", "乘"), ("\\div", "除以"),
            ("\\pm", "正负"), ("\\leq", "小于等于"), ("\\geq", "大于等于"), ("\\neq", "不等于"),
            ("^2", "的平方"), ("^3", "的立方"), ("^", "的"),
            ("_", ""), ("{", ""), ("}", ""), ("\\", ""),
            ("=", "等于"), ("<", "小于"), (">", "大于"), ("*", "乘"), ("/", "除以"),
            ("`", ""), ("|", "")
        ]
        for (from, to) in replacements {
            s = s.replacingOccurrences(of: from, with: to)
        }
        return s
    }

    // MARK: 保存记录

    var transcriptText: String {
        turns.map { ($0.role == .user ? "我：" : "Sage：") + $0.text }.joined(separator: "\n")
    }

    func saveAsMistake() {
        let explanation = turns.filter { $0.role == .assistant }.map(\.text).joined(separator: "\n")
        var mistake = Mistake(
            subjectRaw: (subject ?? .math).rawValue,
            questionText: questionText,
            errorReasonRaw: ErrorReason.noMethod.rawValue,
            explanationText: explanation
        )
        mistake.reflection = "语音讲题记录\n" + transcriptText
        // 阶段2：语音 AI 讲解存错题默认待核验，考点本地匹配
        mistake.verifyStatus = VerifyStatus.pending.rawValue
        let voiceMatch = KnowledgeTree.localMatch(
            database: database, subject: subject ?? .math, text: questionText)
        mistake.primaryNodeId = voiceMatch.primary
        mistake.secondaryNodeIds = voiceMatch.secondary
        mistake.classifyState = voiceMatch.primary.isEmpty ? "待归类" : "已归类"
        if let imageData, let path = try? ImageStore.save(imageData) {
            mistake.imagePath = path
        }
        do {
            try database.saveMistake(mistake)
            database.bumpDataVersion()
            savedMessage = "已存为错题，明天进入复习。"
        } catch {
            errorText = "保存失败：\(chineseErrorMessage(error))"
        }
    }

    func saveAsCard() {
        let explanation = turns.filter { $0.role == .assistant }.map(\.text).joined(separator: "\n")
        let card = KnowledgeCard(
            subjectRaw: (subject ?? .math).rawValue,
            title: questionText.isEmpty ? "语音讲题要点" : String(questionText.prefix(30)),
            front: questionText.isEmpty ? "这道题的关键是什么？" : questionText,
            back: explanation,
            sourceMistakeId: sourceMistakeId
        )
        do {
            try database.saveKnowledgeCard(card)
            database.bumpDataVersion()
            savedMessage = "已存为知识卡。"
        } catch {
            errorText = "保存失败：\(chineseErrorMessage(error))"
        }
    }
}

/// 识别请求盒：tap 回调在音频线程读、主线程换请求，锁保护。
/// 引擎与 tap 常驻、只换请求，省掉每轮停启麦克风的延迟。
final class RecognitionRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SFSpeechAudioBufferRecognitionRequest?
    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

extension VoiceTutorController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.markFirstVoiceIfNeeded()
            if !self.pendingOriginalTexts.isEmpty {
                self.currentOriginalText = self.pendingOriginalTexts.removeFirst()
                self.currentSpokenText = self.currentOriginalText
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.activeUtterances.remove(ObjectIdentifier(utterance))
            self.maybeFinishSpeaking()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.activeUtterances.remove(ObjectIdentifier(utterance))
        }
    }
}

// MARK: - 通话界面

struct VoiceTutorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var controller: VoiceTutorController
    @State private var showSaveMenu = false
    @State private var showVoicePicker = false

    init(questionText: String, imageData: Data?, subject: Subject?, sourceMistakeId: String?, database: AppDatabase) {
        _controller = StateObject(wrappedValue: VoiceTutorController(
            questionText: questionText,
            imageData: imageData,
            subject: subject,
            sourceMistakeId: sourceMistakeId,
            database: database
        ))
    }

    private var accent: Color { AppTheme.accent(colorScheme) }

    private var stateLabel: String {
        switch controller.state {
        case .idle: return "准备中…"
        case .listening: return controller.partialText.isEmpty ? "我在听，你说" : controller.partialText
        case .thinking: return "思考中…"
        case .speaking: return controller.currentSpokenText
        case .paused: return "已静音"
        }
    }

    var body: some View {
        ZStack {
            AuroraBackground().ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 18) {
                header
                if let imageData = controller.imageData, let image = UIImage(data: imageData) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal, 20)
                } else if !controller.questionText.isEmpty {
                    GlassCard {
                        Text(controller.questionText)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 20)
                }

                Spacer(minLength: 0)
                orb
                Text(stateLabel)
                    .font(.title3.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 28)
                    .animation(.easeInOut(duration: 0.25), value: stateLabel)
                if controller.state == .thinking {
                    ProgressView()
                        .controlSize(.small)
                }
                if let error = controller.errorText {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                if let saved = controller.savedMessage {
                    Text(saved)
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
                Spacer(minLength: 0)
                controls
            }
            .padding(.vertical, 16)
        }
        .onAppear { controller.start() }
        .onDisappear { controller.endCall() }
        .sheet(isPresented: $showVoicePicker, onDismiss: { controller.setVoicePickerPresented(false) }) {
            VoicePickerSheet { controller.applyVoiceChange() }
        }
        .onChange(of: showVoicePicker) { _, shown in
            if shown { controller.setVoicePickerPresented(true) }
        }
        .confirmationDialog("保存通话记录", isPresented: $showSaveMenu, titleVisibility: .visible) {
            Button("存为错题") { controller.saveAsMistake() }
            Button("存为知识卡") { controller.saveAsCard() }
            Button("取消", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Sage 语音讲题")
                    .font(.headline)
                Text(controller.subject?.rawValue ?? "自由提问")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showVoicePicker = true
            } label: {
                Label("换声音", systemImage: "waveform")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(accent.opacity(0.15)))
            }
            Button {
                showSaveMenu = true
            } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.title3)
            }
            .disabled(controller.turns.isEmpty)
        }
        .padding(.horizontal, 20)
    }

    private var orb: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let breathe: CGFloat = controller.state == .thinking
                ? 1 + 0.08 * CGFloat(sin(t * 4))
                : 1 + 0.03 * CGFloat(sin(t * 1.6))
            let levelBoost = controller.state == .listening ? controller.audioLevel * 0.35 : 0
            let speakBoost: CGFloat = controller.state == .speaking ? 0.06 * CGFloat(sin(t * 9)) + 0.06 : 0
            ZStack {
                Circle()
                    .fill(accent.opacity(0.18))
                    .frame(width: 230, height: 230)
                    .scaleEffect(breathe + levelBoost + speakBoost)
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [accent.opacity(0.95), accent.opacity(0.45), Color.purple.opacity(0.55)],
                            center: .topLeading,
                            startRadius: 10,
                            endRadius: 130
                        )
                    )
                    .frame(width: 170, height: 170)
                    .scaleEffect(breathe + levelBoost * 0.7 + speakBoost * 0.7)
                    .shadow(color: accent.opacity(0.45), radius: 30, y: 10)
                Image(systemName: orbIcon)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(height: 250)
        }
        .allowsHitTesting(false)
    }

    private var orbIcon: String {
        switch controller.state {
        case .listening: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "waveform"
        case .paused: return "mic.slash.fill"
        case .idle: return "phone.fill"
        }
    }

    // 三按钮永远可点、永远不置灰：任何状态按下立刻生效
    private var controls: some View {
        HStack(spacing: 24) {
            controlButton(
                icon: controller.isMuted ? "mic.slash.fill" : "mic.fill",
                label: controller.isMuted ? "取消静音" : "静音",
                color: controller.isMuted ? .orange : .gray
            ) {
                controller.toggleMute()
            }
            controlButton(icon: "hand.raised.fill", label: "打断", color: .orange) {
                controller.interrupt()
            }
            controlButton(icon: "phone.down.fill", label: "挂断", color: .red) {
                controller.endCall()
                dismiss()
            }
        }
        .padding(.bottom, 12)
        .zIndex(10)
    }

    private func controlButton(icon: String, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(color.opacity(0.95)))
                    .shadow(color: color.opacity(0.4), radius: 10, y: 4)
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
            }
            // 点击热区远大于图标本身，手指粗一点也点得中
            .frame(width: 92, height: 104)
            .contentShape(Rectangle())
        }
        .buttonStyle(VoiceControlButtonStyle())
        .accessibilityLabel(label)
    }
}

/// 通话三按钮专用按压样式：按下立刻明显缩放+变亮+轻震动，反馈极其灵敏。
struct VoiceControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .brightness(configuration.isPressed ? 0.12 : 0)
            .animation(.spring(response: 0.18, dampingFraction: 0.55), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .medium), trigger: configuration.isPressed) { _, isPressed in isPressed }
    }
}

/// 语音讲题声音目录：手机已装的全部中文系统声音，高级/增强排前面。
/// 用户在设置里选的声音持久保存；没选时自动用最好的高级中文声。
enum SageVoice {
    static var chineseVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("zh") }
            .sorted { rank($0) < rank($1) || (rank($0) == rank($1) && $0.name < $1.name) }
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        switch voice.quality {
        case .premium: return 0
        case .enhanced: return 1
        default: return 2
        }
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String? {
        switch voice.quality {
        case .premium: return "高级"
        case .enhanced: return "增强"
        default: return nil
        }
    }

    /// 当前生效的声音：用户选的优先（选的声音被删了自动回退），否则最好的高级中文声。
    static func selectedVoice() -> AVSpeechSynthesisVoice? {
        let saved = UserDefaults.standard.string(forKey: AISettingsKeys.voiceIdentifier) ?? ""
        if !saved.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: saved) {
            return voice
        }
        return chineseVoices.first ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    /// 自然参数：语速默认略慢（0.48）、音调适中，避免机械默认声。
    static func makeUtterance(_ text: String, voice: AVSpeechSynthesisVoice? = nil) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice ?? selectedVoice()
        let rate = UserDefaults.standard.object(forKey: AISettingsKeys.voiceRate) as? Double ?? 0.48
        utterance.rate = Float(min(max(rate, 0.35), 0.65))
        let pitch = UserDefaults.standard.object(forKey: AISettingsKeys.voicePitch) as? Double ?? 1.0
        utterance.pitchMultiplier = Float(min(max(pitch, 0.5), 2.0))
        return utterance
    }
}

// MARK: - 十款声音预设（温柔类型为主）
// 每款 = 手机已装中文系统声音里最接近的一个 + 音调/语速组合。
// 手机声音种类不够时靠参数拉开差异，界面如实标注所用系统声音。

struct SageVoicePreset: Identifiable {
    let id: String
    let name: String
    let detail: String
    let female: Bool
    let pitch: Double
    let rate: Double
}

extension SageVoice {
    static let presets: [SageVoicePreset] = [
        SageVoicePreset(id: "young_female", name: "青年女声", detail: "清新自然，像年轻老师", female: true, pitch: 1.12, rate: 0.50),
        SageVoicePreset(id: "young_male", name: "青年男声", detail: "清爽有朝气", female: false, pitch: 0.98, rate: 0.50),
        SageVoicePreset(id: "mature_female", name: "成熟女声", detail: "稳重温和", female: true, pitch: 0.92, rate: 0.47),
        SageVoicePreset(id: "mature_male", name: "成熟男声", detail: "沉稳可靠", female: false, pitch: 0.84, rate: 0.46),
        SageVoicePreset(id: "gentle_female", name: "温柔女声", detail: "柔和亲切，慢慢讲", female: true, pitch: 1.05, rate: 0.44),
        SageVoicePreset(id: "soft_female", name: "轻柔女声", detail: "轻声细语，不急不躁", female: true, pitch: 1.10, rate: 0.42),
        SageVoicePreset(id: "warm_female", name: "温暖女声", detail: "暖暖的，像姐姐陪读", female: true, pitch: 1.00, rate: 0.45),
        SageVoicePreset(id: "gentle_male", name: "柔和男声", detail: "温和耐心", female: false, pitch: 0.92, rate: 0.44),
        SageVoicePreset(id: "warm_male", name: "温暖男声", detail: "亲切舒缓", female: false, pitch: 0.88, rate: 0.43),
        SageVoicePreset(id: "magnetic_male", name: "磁性男声", detail: "低沉有磁性", female: false, pitch: 0.74, rate: 0.45),
    ]

    /// 为预设挑最接近的已装中文声音：性别匹配优先、高级优先、普通话优先；
    /// 同性别有多个声音时轮流取用，让十款尽量用上不同真音色。
    static func resolvedVoice(for preset: SageVoicePreset) -> AVSpeechSynthesisVoice? {
        let voices = chineseVoices
        guard !voices.isEmpty else { return AVSpeechSynthesisVoice(language: "zh-CN") }
        var pool = voices.filter { genderGuess($0) == preset.female }
        if pool.isEmpty { pool = voices }
        pool.sort {
            let a = ($0.language == "zh-CN" ? 0 : 1, rank($0))
            let b = ($1.language == "zh-CN" ? 0 : 1, rank($1))
            return a < b
        }
        let sameGenderPresets = presets.filter { $0.female == preset.female }
        let index = sameGenderPresets.firstIndex { $0.id == preset.id } ?? 0
        return pool[min(index, pool.count - 1)]
    }

    /// 系统声音没有公开性别字段，按已知中文/通用声音名称判断性别，未知返回 nil。
    static func genderGuess(_ voice: AVSpeechSynthesisVoice) -> Bool? {
        let key = (voice.name + " " + voice.identifier).lowercased()
        let femaleHints = ["tingting", "ting-ting", "meijia", "sinji", "yu-shu", "yushu", "sandy", "shelley", "flo", "grandma", "婷婷", "美佳", "善怡"]
        let maleHints = ["li-mu", "limu", "eddy", "reed", "rocko", "grandpa", "力牧"]
        if femaleHints.contains(where: { key.contains($0) }) { return true }
        if maleHints.contains(where: { key.contains($0) }) { return false }
        return nil
    }

    static var selectedPresetId: String {
        UserDefaults.standard.string(forKey: AISettingsKeys.voicePresetId) ?? ""
    }

    /// 点选预设立刻生效并持久保存（声音+音调+语速一起写入）。
    static func apply(_ preset: SageVoicePreset) {
        let defaults = UserDefaults.standard
        if let voice = resolvedVoice(for: preset) {
            defaults.set(voice.identifier, forKey: AISettingsKeys.voiceIdentifier)
        }
        defaults.set(preset.pitch, forKey: AISettingsKeys.voicePitch)
        defaults.set(preset.rate, forKey: AISettingsKeys.voiceRate)
        defaults.set(preset.id, forKey: AISettingsKeys.voicePresetId)
    }

    private static let previewSynthesizer = AVSpeechSynthesizer()

    static func preview(_ preset: SageVoicePreset) {
        previewSynthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: "你好，我是 Sage。我们一起把这道题慢慢讲清楚，懂了没有？")
        utterance.voice = resolvedVoice(for: preset)
        utterance.pitchMultiplier = Float(preset.pitch)
        utterance.rate = Float(preset.rate)
        previewSynthesizer.speak(utterance)
    }

    static func stopPreview() {
        previewSynthesizer.stopSpeaking(at: .immediate)
    }
}

/// 预设行：设置页与通话换声音面板共用。
struct VoicePresetRow: View {
    let preset: SageVoicePreset
    let isSelected: Bool
    var onSelect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name)
                            .foregroundStyle(.primary)
                        Text("\(preset.detail) · 基于系统声音 \(SageVoice.resolvedVoice(for: preset)?.name ?? "默认") 调音")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button("试听") { SageVoice.preview(preset) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

/// 通话界面上方「换声音」面板：十款预设 + 完整声音列表，点选立刻生效。
struct VoicePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AISettingsKeys.voicePresetId) private var presetId = ""
    @AppStorage(AISettingsKeys.voiceIdentifier) private var voiceIdentifier = ""
    var onChanged: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if KokoroPack.isInstalled {
                    KokoroVoiceSections(configureSessionForPreview: false) { onChanged() }
                    Section("系统声音（点选立刻生效）") {
                        Text("选系统声音后真人包暂停使用；再点上面任意真人音色就切回来。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("真人语音包") {
                        Text("还没下载真人语音包。去设置页下载（\(KokoroPack.totalSizeText)）后，这里有 50 款精选真人音色可选。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("选一种声音（点选立刻生效）") {
                    ForEach(SageVoice.presets) { preset in
                        VoicePresetRow(preset: preset, isSelected: presetId == preset.id) {
                            KokoroPack.deselect()
                            SageVoice.apply(preset)
                            presetId = preset.id
                            voiceIdentifier = UserDefaults.standard.string(forKey: AISettingsKeys.voiceIdentifier) ?? ""
                            onChanged()
                        }
                    }
                }
                Section("手机里的全部中文声音") {
                    let voices = SageVoice.chineseVoices
                    if voices.isEmpty {
                        Text("手机里还没有中文声音。去 iPhone 设置 → 辅助功能 → 朗读内容 → 声音 → 中文，下载高级声音后回来选。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(voices, id: \.identifier) { voice in
                            Button {
                                KokoroPack.deselect()
                                voiceIdentifier = voice.identifier
                                presetId = ""
                                UserDefaults.standard.set("", forKey: AISettingsKeys.voicePresetId)
                                onChanged()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: voiceIdentifier == voice.identifier && presetId.isEmpty ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(voiceIdentifier == voice.identifier && presetId.isEmpty ? Color.accentColor : Color.secondary)
                                    Text(voice.name)
                                        .foregroundStyle(.primary)
                                    if let label = SageVoice.qualityLabel(voice) {
                                        Text(label)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.orange.opacity(0.2)))
                                            .foregroundStyle(.orange)
                                    }
                                    Spacer()
                                    Text(voice.language)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("十款预设是手机已装中文声音加上音调、语速调出来的；下载高级声音后，十款都会更好听。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("换声音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onDisappear {
                SageVoice.stopPreview()
                KokoroPreview.stop()
            }
        }
        .presentationDetents([.medium, .large])
    }
}
