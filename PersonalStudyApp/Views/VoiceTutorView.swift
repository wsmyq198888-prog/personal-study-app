import SwiftUI
import Speech
import AVFoundation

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

    private var streamTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var sentenceBuffer: String = ""
    private var spokenQueue: [String] = []
    private var isSpeakingSentence = false
    private var generationFinished = true
    private var lastSpokenNormalized: String = ""
    private var started = false
    private var interruptionObserver: NSObjectProtocol?

    init(questionText: String, imageData: Data?, subject: Subject?, sourceMistakeId: String?, database: AppDatabase) {
        self.questionText = questionText
        self.imageData = imageData
        self.subject = subject
        self.sourceMistakeId = sourceMistakeId
        self.database = database
        super.init()
        synthesizer.delegate = self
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
        streamTask?.cancel()
        silenceTask?.cancel()
        synthesizer.stopSpeaking(at: .immediate)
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
    }

    /// 手动打断：任何状态都立刻生效，禁止无反应。
    /// 说话/思考中：停朗读、取消生成、转聆听；
    /// 聆听/静音中：清掉半句、重启识别会话、切聆听等用户说话（静音时保持静音态）。
    func interrupt(manual: Bool = true) {
        synthesizer.stopSpeaking(at: .immediate)
        streamTask?.cancel()
        silenceTask?.cancel()
        spokenQueue.removeAll()
        sentenceBuffer = ""
        isSpeakingSentence = false
        generationFinished = true
        currentSpokenText = ""
        if manual { partialText = "" }
        if isMuted {
            state = .paused
        } else {
            state = .listening
            if manual {
                // 手动按下：重启识别会话，保证立刻是干净的聆听状态
                stopRecognition()
                startRecognition()
            } else if recognitionTask == nil {
                // 语音打断：识别会话继续跑，不丢用户正在说的话
                startRecognition()
            }
        }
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
                    self.stopRecognition()
                } else if type == .ended {
                    self.configureAudioSession()
                    self.synthesizer.continueSpeaking()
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
        spokenQueue.removeAll()

        var messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: AIService.voiceSystemPrompt(subject: subject))
        ]
        // 历史轮次（不含图片，控制上下文长度）
        for turn in turns.suffix(12) {
            messages.append(AIChatMessage(role: turn.role, text: turn.text))
        }
        let attachImage = isOpening ? imageData : nil
        var userText = trimmed
        if isOpening, !questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userText += "\n题目文字：\(questionText)"
        }
        messages.append(AIChatMessage(role: .user, text: userText, imageData: attachImage))

        let config = voiceConfig(hasImage: attachImage != nil)
        let database = self.database
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            guard let self else { return }
            var fullText = ""
            do {
                let stream = AIService.streamChat(
                    config: config,
                    messages: messages,
                    purpose: "voice_tutor",
                    contextId: "voice-\(self.sourceMistakeId ?? "free")",
                    useCache: false,
                    database: database
                )
                for try await event in stream {
                    if Task.isCancelled { return }
                    switch event {
                    case .delta(let delta):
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
                self.generationFinished = true
                self.errorText = "AI 回复失败：\(error.localizedDescription)。检查网络后点麦克风再说一次。"
                self.state = .listening
                if !self.isMuted { self.startRecognition() }
            }
        }
        // 生成期间保持识别开着，方便语音打断
        if !isMuted { startRecognition() }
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

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorText = "麦克风暂时不可用，请检查权限后重试。"
            return
        }
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            // 音量电平驱动光球动画
            if let channel = buffer.floatChannelData?[0] {
                let frames = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<frames { sum += channel[i] * channel[i] }
                let rms = frames > 0 ? sqrt(sum / Float(frames)) : 0
                let level = CGFloat(min(1, rms * 8))
                DispatchQueue.main.async { self?.audioLevel = level }
            }
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorText = "麦克风启动失败：\(error.localizedDescription)"
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.handlePartial(text, isFinal: result.isFinal)
                }
                if error != nil || (result?.isFinal ?? false) {
                    self.stopRecognition()
                    // 聆听状态下识别会话结束（静音超时等）自动重启，保持常听
                    if self.state == .listening, !self.isMuted {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if self.state == .listening, !self.isMuted { self.startRecognition() }
                    }
                }
            }
        }
    }

    private func stopRecognition() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioLevel = 0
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
            // 回声过滤：识别到的若是 AI 正在念的内容，忽略
            let heard = normalized(trimmed)
            if !isStop, heard.count >= 2, lastSpokenNormalized.contains(heard) {
                return
            }
            if isStop || heard.count >= 3 {
                // 语音打断：立刻停朗读与生成，用户这句作为新一轮输入
                interrupt(manual: false)
                partialText = trimmed
                scheduleSilenceFinalize()
            }
            return
        }

        guard state == .listening else { return }
        partialText = trimmed
        if isFinal {
            finalizeUserUtterance()
        } else {
            scheduleSilenceFinalize()
        }
    }

    private func scheduleSilenceFinalize() {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.state == .listening { self.finalizeUserUtterance() }
        }
    }

    private func finalizeUserUtterance() {
        let text = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, state == .listening else { return }
        partialText = ""
        stopRecognition()
        sendUserTurn(text)
    }

    // MARK: 按句朗读

    private func enqueueSentences(from delta: String, flush: Bool) {
        sentenceBuffer += delta
        let terminators: Set<Character> = ["。", "！", "？", "；", "\n"]
        while let idx = sentenceBuffer.firstIndex(where: { terminators.contains($0) }) {
            let sentence = String(sentenceBuffer[...idx])
            sentenceBuffer = String(sentenceBuffer[sentenceBuffer.index(after: idx)...])
            let cleaned = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.count >= 2 { spokenQueue.append(cleaned) }
        }
        if flush {
            let rest = sentenceBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { spokenQueue.append(rest) }
            sentenceBuffer = ""
        }
        speakNextIfNeeded()
    }

    private func speakNextIfNeeded() {
        guard !isSpeakingSentence, let next = spokenQueue.first else {
            maybeFinishSpeaking()
            return
        }
        spokenQueue.removeFirst()
        isSpeakingSentence = true
        state = .speaking
        currentSpokenText = next
        lastSpokenNormalized = normalized(next)
        synthesizer.speak(SageVoice.makeUtterance(Self.speakable(next)))
    }

    private func maybeFinishSpeaking() {
        guard generationFinished, !isSpeakingSentence, spokenQueue.isEmpty else { return }
        if state == .speaking || state == .thinking {
            state = isMuted ? .paused : .listening
            currentSpokenText = ""
            if !isMuted { startRecognition() }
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
        if let imageData, let path = try? ImageStore.save(imageData) {
            mistake.imagePath = path
        }
        do {
            try database.saveMistake(mistake)
            database.bumpDataVersion()
            savedMessage = "已存为错题，明天进入复习。"
        } catch {
            errorText = "保存失败：\(error.localizedDescription)"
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
            errorText = "保存失败：\(error.localizedDescription)"
        }
    }
}

extension VoiceTutorController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeakingSentence = false
            self.speakNextIfNeeded()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeakingSentence = false
        }
    }
}

// MARK: - 通话界面

struct VoiceTutorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var controller: VoiceTutorController
    @State private var showSaveMenu = false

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
        TimelineView(.animation) { timeline in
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
                    .blur(radius: 18)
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
