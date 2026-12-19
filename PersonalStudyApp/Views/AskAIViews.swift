import SwiftUI
import PhotosUI
import PDFKit
import UIKit

private struct AlertItem: Identifiable {
    let id = UUID()
    let text: String
}

private struct ImagePreviewItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct MistakePayload: Identifiable {
    let id = UUID()
    let subject: Subject
    let question: String
    let explanation: String
    let image: UIImage?
    let materialId: String?
}

private struct ChatMessage: Identifiable {
    enum Role {
        case user
        case assistant
    }

    let id: UUID
    var role: Role
    var text: String
    var imageData: Data?
    var modelName: String?
    var isStreaming: Bool
    var stopped: Bool
    var cached: Bool
    var usage: AIUsageInfo?
    var errorText: String?

    init(id: UUID = UUID(),
         role: Role,
         text: String,
         imageData: Data? = nil,
         modelName: String? = nil,
         isStreaming: Bool = false,
         stopped: Bool = false,
         cached: Bool = false,
         usage: AIUsageInfo? = nil,
         errorText: String? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.imageData = imageData
        self.modelName = modelName
        self.isStreaming = isStreaming
        self.stopped = stopped
        self.cached = cached
        self.usage = usage
        self.errorText = errorText
    }
}

struct AskAIView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var mode: AIMode = .guide
    @State private var selectedSubject: Subject?
    @State private var selectedMaterial: Material?
    @State private var config: AIConfig = AIConfig.load()

    @State private var messages: [ChatMessage] = []
    @State private var draftText: String = ""
    @State private var pendingImageData: Data?

    @State private var isGenerating: Bool = false
    @State private var streamTask: Task<Void, Never>?
    @State private var activeAssistantId: UUID?

    @State private var showSettings: Bool = false
    @State private var showCamera: Bool = false
    @State private var showFiles: Bool = false
    @State private var showMaterialPicker: Bool = false
    @State private var showPhotoPicker: Bool = false
    @State private var photoItem: PhotosPickerItem?

    @State private var showClearConfirm: Bool = false
    @State private var alertItem: AlertItem?
    @State private var previewItem: ImagePreviewItem?
    @State private var mistakePayload: MistakePayload?
    @State private var copiedId: UUID?

    private var canSend: Bool {
        guard config.isConfigured else { return false }
        if !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if pendingImageData != nil { return true }
        return false
    }

    var body: some View {
        NavigationStack {
        ZStack {
            AuroraBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                if !config.isConfigured {
                    configGuideCard
                }
                conversationArea
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            inputBar
        }
        .onAppear {
            config = AIConfig.load()
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, newItem in
            handlePickedPhoto(newItem)
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            config = AIConfig.load()
        }) {
            NavigationStack {
                SettingsView()
            }
        }
        .sheet(isPresented: $showCamera) {
            CameraPickerView(onPick: { image in
                showCamera = false
                attachImage(image)
            }, onCancel: {
                showCamera = false
            })
        }
        .sheet(isPresented: $showFiles) {
            DocumentPickerView(onPick: { urls in
                showFiles = false
                handleFileURLs(urls)
            }, onCancel: {
                showFiles = false
            })
        }
        .sheet(isPresented: $showMaterialPicker) {
            MaterialPickerSheet(onPick: { material in
                selectedMaterial = material
                showMaterialPicker = false
            })
        }
        .sheet(item: $mistakePayload) { payload in
            SaveMistakeSheet(subject: payload.subject,
                             questionText: payload.question,
                             explanation: payload.explanation,
                             image: payload.image,
                             sourceMaterialId: payload.materialId,
                             onSaved: {
                                 database.bumpDataVersion()
                                 mistakePayload = nil
                             })
        }
        .fullScreenCover(item: $previewItem) { item in
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: item.image)
                    .resizable()
                    .scaledToFit()
                    .ignoresSafeArea()
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            previewItem = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .padding()
                    }
                    Spacer()
                }
            }
        }
        .alert(item: $alertItem) { item in
            Alert(title: Text("提示"), message: Text(item.text), dismissButton: .default(Text("好")))
        }
        .navigationTitle("问 AI")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("清空对话？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                clearConversation()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有消息将被删除，且无法恢复。")
        }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("模式", selection: $mode) {
                    ForEach(AIMode.allCases, id: \.rawValue) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 230)

                Spacer(minLength: 0)

                Menu {
                    Button {
                        selectedSubject = nil
                    } label: {
                        if selectedSubject == nil {
                            Label("自动判断", systemImage: "checkmark")
                        } else {
                            Text("自动判断")
                        }
                    }
                    Divider()
                    ForEach(Subject.allCases, id: \.rawValue) { subject in
                        Button {
                            selectedSubject = subject
                        } label: {
                            if selectedSubject?.rawValue == subject.rawValue {
                                Label(subject.rawValue, systemImage: "checkmark")
                            } else {
                                Text(subject.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "book.closed")
                        Text(selectedSubject?.rawValue ?? "自动")
                            .lineLimit(1)
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                Button {
                    if !messages.isEmpty {
                        showClearConfirm = true
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(messages.isEmpty ? Color.secondary.opacity(0.4) : Color.primary)
                        .padding(8)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .disabled(messages.isEmpty)
            }

            HStack(spacing: 8) {
                Button {
                    showMaterialPicker = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text.magnifyingglass")
                        Text(selectedMaterial?.title ?? "基于资料")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(selectedMaterial == nil ? Color.primary : AppTheme.accent(colorScheme))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())

                if selectedMaterial != nil {
                    Button {
                        selectedMaterial = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var configGuideCard: some View {
        GlassCard(radius: 22, padding: 16, level: .hero) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.headline)
                        .foregroundStyle(AppTheme.accent(colorScheme))
                    Text("先配置 AI 接口")
                        .font(.headline)
                }
                Text("Ask AI 需要在设置中填写接口地址、模型名称与密钥，配置完成后即可开始对话。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("B.AI 地址：https://api.b.ai/v1")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Button {
                    showSettings = true
                } label: {
                    Text("去设置配置 AI")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent(colorScheme))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(AppTheme.accent(colorScheme).opacity(0.14), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - Conversation

    private var conversationArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if messages.isEmpty {
                        emptyState
                    }
                    ForEach(messages) { message in
                        messageRow(message)
                            .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _, _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: messages.last?.text) { _, _ in
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(AppTheme.accent(colorScheme).opacity(0.85))
                .padding(.top, 50)

            Text("问点什么吧")
                .font(.headline)

            VStack(spacing: 10) {
                hintRow(icon: "camera.viewfinder", text: "拍一张题目照片，我来帮你拆解")
                hintRow(icon: "keyboard", text: "直接打字描述你的疑问")
                hintRow(icon: "doc.text", text: "基于某份资料提问，答案更贴合")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 30)
    }

    private func hintRow(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundStyle(AppTheme.accent(colorScheme))
                .frame(width: 20)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 24)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        if message.role == .user {
            userBubble(message)
        } else {
            assistantBubble(message)
        }
    }

    private func userBubble(_ message: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 44)
            VStack(alignment: .trailing, spacing: 8) {
                if let data = message.imageData, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 130, height: 130)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
                        )
                        .onTapGesture {
                            previewItem = ImagePreviewItem(image: image)
                        }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 16))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            AppTheme.accent(colorScheme),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                }
            }
        }
    }

    @ViewBuilder
    private func assistantBubble(_ message: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if let errorText = message.errorText {
                    errorCard(message: message, errorText: errorText)
                } else {
                    GlassCard(radius: 20, padding: 14, level: .regular) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                Text("AI 生成")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                if let model = message.modelName, !model.isEmpty {
                                    Text(model)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if message.cached {
                                    Text("缓存")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.15), in: Capsule())
                                }
                                Spacer(minLength: 0)
                            }

                            if message.text.isEmpty && message.isStreaming {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("思考中…")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 4)
                            } else if !message.text.isEmpty {
                                LatexTextView(text: message.text, fontSize: 16)
                            }

                            if message.stopped {
                                Text("已停止生成")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.orange)
                            }

                            if let usage = message.usage {
                                Text(usageText(usage))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if !message.isStreaming && !message.text.isEmpty {
                                actionRow(for: message)
                                    .padding(.top, 2)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 44)
        }
    }

    private func errorCard(message: ChatMessage, errorText: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Text("生成失败")
                    .font(.subheadline.weight(.semibold))
            }
            Text(errorText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    showSettings = true
                } label: {
                    Text("去设置")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    regenerate(message.id)
                } label: {
                    Text("重试")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(AppTheme.accent(colorScheme), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 1)
        )
    }

    private func actionRow(for message: ChatMessage) -> some View {
        HStack(spacing: 14) {
            Button {
                copyText(message)
            } label: {
                Label(copiedId == message.id ? "已复制" : "复制",
                      systemImage: copiedId == message.id ? "checkmark" : "doc.on.doc")
            }
            Button {
                regenerate(message.id)
            } label: {
                Label("重新生成", systemImage: "arrow.clockwise")
            }
            Button {
                sendPreset("我没懂，请先检查我可能缺的前置知识，用更基础的讲法一步步讲。")
            } label: {
                Label("没懂", systemImage: "questionmark.circle")
            }
            Button {
                openSaveMistake(for: message)
            } label: {
                Label("存错题", systemImage: "tray.and.arrow.down")
            }
        }
        .font(.caption2)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .disabled(isGenerating)
    }

    private func usageText(_ usage: AIUsageInfo) -> String {
        let total = usage.promptTokens + usage.completionTokens
        var text = "tokens \(total)（输入 \(usage.promptTokens) / 输出 \(usage.completionTokens)）"
        if usage.estimated {
            text += " · 估算"
        }
        return text
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        VStack(spacing: 8) {
            if let data = pendingImageData, let image = UIImage(data: data) {
                HStack(spacing: 10) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onTapGesture {
                            previewItem = ImagePreviewItem(image: image)
                        }
                    Text("待发送图片")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button {
                        pendingImageData = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button {
                        showCamera = true
                    } label: {
                        Label("拍照", systemImage: "camera")
                    }
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("相册", systemImage: "photo")
                    }
                    Button {
                        showFiles = true
                    } label: {
                        Label("文件", systemImage: "folder")
                    }
                    Button {
                        showMaterialPicker = true
                    } label: {
                        Label("基于资料", systemImage: "doc.text")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(config.isConfigured ? AppTheme.accent(colorScheme) : Color.secondary.opacity(0.4))
                }
                .disabled(!config.isConfigured)

                TextField("输入你的问题…", text: $draftText, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.system(size: 16))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .disabled(!config.isConfigured)

                Button {
                    if isGenerating {
                        stopGeneration()
                    } else {
                        sendCurrentInput()
                    }
                } label: {
                    Image(systemName: isGenerating ? "stop.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(buttonTint)
                }
                .buttonStyle(.plain)
                .disabled(!isGenerating && !canSend)
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)
        }
    }

    private var buttonTint: Color {
        if isGenerating { return AppTheme.accent(colorScheme) }
        return canSend ? AppTheme.accent(colorScheme) : Color.secondary.opacity(0.35)
    }

    // MARK: - Actions

    private func sendCurrentInput() {
        guard !isGenerating else { return }
        guard config.isConfigured else {
            alertItem = AlertItem(text: "请先在设置中配置 AI 接口")
            return
        }
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || pendingImageData != nil else { return }

        let userMessage = ChatMessage(role: .user, text: text, imageData: pendingImageData)
        messages.append(userMessage)
        draftText = ""
        pendingImageData = nil
        beginStreaming(useCache: true)
    }

    private func sendPreset(_ text: String) {
        guard !isGenerating else { return }
        guard config.isConfigured else {
            alertItem = AlertItem(text: "请先在设置中配置 AI 接口")
            return
        }
        messages.append(ChatMessage(role: .user, text: text, imageData: nil))
        beginStreaming(useCache: true)
    }

    private func beginStreaming(useCache: Bool) {
        guard !isGenerating else { return }
        guard config.isConfigured else {
            alertItem = AlertItem(text: "请先在设置中配置 AI 接口")
            return
        }
        guard messages.last?.role == .user else { return }

        let history = messages
        let prompt = systemPromptText()
        let assistantId = UUID()
        let modelName = config.model
        let cfg = config
        let db = database
        let contextId = selectedMaterial?.id ?? "chat"

        var payload: [AIChatMessage] = []
        payload.append(AIChatMessage(role: .system, text: prompt, imageData: nil))
        for item in history {
            if item.role == .user {
                if item.text.isEmpty && item.imageData == nil { continue }
                payload.append(AIChatMessage(role: .user, text: item.text.isEmpty ? "请看这道题，帮我讲解。" : item.text, imageData: item.imageData))
            } else {
                if item.text.isEmpty { continue }
                payload.append(AIChatMessage(role: .assistant, text: item.text, imageData: nil))
            }
        }

        isGenerating = true
        activeAssistantId = assistantId
        messages.append(ChatMessage(id: assistantId,
                                    role: .assistant,
                                    text: "",
                                    modelName: modelName,
                                    isStreaming: true))

        streamTask = Task { @MainActor in
            var accumulated = ""
            do {
                let stream = AIService.streamChat(config: cfg,
                                                  messages: payload,
                                                  purpose: "ask",
                                                  contextId: contextId,
                                                  useCache: useCache,
                                                  database: db)
                for try await event in stream {
                    if Task.isCancelled { break }
                    switch event {
                    case .delta(let chunk):
                        accumulated += chunk
                        let snapshot = accumulated
                        updateMessage(assistantId) { msg in
                            msg.text = snapshot
                        }
                    case .finished(let usage, let cached):
                        let capturedUsage = usage
                        let capturedCached = cached
                        updateMessage(assistantId) { msg in
                            msg.usage = capturedUsage
                            msg.cached = capturedCached
                            msg.isStreaming = false
                        }
                    }
                }

                if Task.isCancelled {
                    updateMessage(assistantId) { msg in
                        msg.isStreaming = false
                        msg.stopped = true
                        if msg.text.isEmpty { msg.text = "（已停止）" }
                    }
                } else {
                    updateMessage(assistantId) { msg in
                        msg.isStreaming = false
                        if msg.text.isEmpty { msg.text = "（没有返回内容）" }
                    }
                }
            } catch {
                if Task.isCancelled {
                    updateMessage(assistantId) { msg in
                        msg.isStreaming = false
                        msg.stopped = true
                        if msg.text.isEmpty { msg.text = "（已停止）" }
                    }
                } else {
                    var description = error.localizedDescription
                    if let localized = error as? LocalizedError, let desc = localized.errorDescription {
                        description = desc
                    }
                    let captured = description
                    updateMessage(assistantId) { msg in
                        msg.isStreaming = false
                        msg.errorText = captured
                    }
                }
            }
            isGenerating = false
            if activeAssistantId == assistantId {
                activeAssistantId = nil
            }
            streamTask = nil
        }
    }

    private func stopGeneration() {
        streamTask?.cancel()
        if let id = activeAssistantId {
            updateMessage(id) { msg in
                msg.isStreaming = false
                msg.stopped = true
                if msg.text.isEmpty { msg.text = "（已停止）" }
            }
        }
    }

    private func regenerate(_ assistantId: UUID) {
        guard !isGenerating else { return }
        guard let index = messages.firstIndex(where: { $0.id == assistantId }) else { return }
        guard messages[..<index].contains(where: { $0.role == .user }) else { return }

        messages.removeSubrange(index...)
        while let last = messages.last, last.role == .assistant {
            messages.removeLast()
        }
        guard messages.last?.role == .user else { return }
        beginStreaming(useCache: false)
    }

    private func clearConversation() {
        streamTask?.cancel()
        streamTask = nil
        isGenerating = false
        activeAssistantId = nil
        messages.removeAll()
        draftText = ""
        pendingImageData = nil
    }

    private func updateMessage(_ id: UUID, _ mutate: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var message = messages[index]
        mutate(&message)
        messages[index] = message
    }

    private func copyText(_ message: ChatMessage) {
        UIPasteboard.general.string = message.text
        copiedId = message.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if copiedId == message.id {
                copiedId = nil
            }
        }
    }

    private func openSaveMistake(for message: ChatMessage) {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let previousUser = messages[..<index].last(where: { $0.role == .user })
        let question = previousUser?.text ?? ""
        let image = previousUser?.imageData.flatMap { UIImage(data: $0) }

        let subject: Subject
        if let selected = selectedSubject {
            subject = selected
        } else if let math = Subject.allCases.first(where: { $0.rawValue == "数学" }) {
            subject = math
        } else if let first = Subject.allCases.first {
            subject = first
        } else {
            return
        }

        mistakePayload = MistakePayload(subject: subject,
                                        question: question,
                                        explanation: message.text,
                                        image: image,
                                        materialId: selectedMaterial?.id)
    }

    // MARK: - System Prompt

    private func systemPromptText() -> String {
        var title: String?
        var context: String?

        if let material = selectedMaterial {
            title = material.title
            let pages = database.fetchPages(materialId: material.id)
            var buffer = ""
            for (offset, page) in pages.prefix(10).enumerated() {
                var pageText = ""
                if !page.latexText.isEmpty {
                    pageText = page.latexText
                } else if !page.correctedText.isEmpty {
                    pageText = page.correctedText
                } else if !page.ocrText.isEmpty {
                    pageText = page.ocrText
                }
                if pageText.isEmpty { continue }
                buffer += "\n【第\(offset + 1)页】" + pageText
                if buffer.count > 3000 { break }
            }
            if !buffer.isEmpty {
                context = String(buffer.prefix(3000))
            }
        }

        return AIService.systemPrompt(mode: mode,
                                      subject: selectedSubject,
                                      materialTitle: title,
                                      materialContext: context)
    }

    // MARK: - Attachments

    private func handlePickedPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task { @MainActor in
            do {
                if let data = try await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    attachImage(image)
                } else {
                    alertItem = AlertItem(text: "无法读取所选照片")
                }
            } catch {
                alertItem = AlertItem(text: "读取照片失败：\(error.localizedDescription)")
            }
            photoItem = nil
        }
    }

    private func attachImage(_ image: UIImage) {
        guard let data = compressImage(image) else {
            alertItem = AlertItem(text: "图片压缩失败，请换一张试试")
            return
        }
        pendingImageData = data
    }

    private func handleFileURLs(_ urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        let ext = url.pathExtension.lowercased()
        do {
            if ext == "pdf" {
                guard let document = PDFDocument(url: url), let page = document.page(at: 0) else {
                    throw NSError(domain: "AskAI", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "无法读取该 PDF 文件"])
                }
                guard let rendered = renderPDFPage(page) else {
                    throw NSError(domain: "AskAI", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "PDF 页面渲染失败"])
                }
                guard let data = compressImage(rendered) else {
                    throw NSError(domain: "AskAI", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "图片压缩失败"])
                }
                pendingImageData = data
            } else {
                let raw = try Data(contentsOf: url)
                guard let image = UIImage(data: raw) else {
                    throw NSError(domain: "AskAI", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "无法识别的图片文件"])
                }
                guard let data = compressImage(image) else {
                    throw NSError(domain: "AskAI", code: 5,
                                  userInfo: [NSLocalizedDescriptionKey: "图片压缩失败"])
                }
                pendingImageData = data
            }
        } catch {
            alertItem = AlertItem(text: "读取文件失败：\(error.localizedDescription)")
        }
    }

    private func compressImage(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 1600
        let size = image.size
        if size.width <= 0 || size.height <= 0 {
            return image.jpegData(compressionQuality: 0.8)
        }
        let longest = max(size.width, size.height)
        let scale = min(1, maxSide / longest)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: newSize))
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return resized.jpegData(compressionQuality: 0.8)
    }

    private func renderPDFPage(_ page: PDFPage) -> UIImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let maxSide: CGFloat = 1600
        let scale = min(3.0, maxSide / max(bounds.width, bounds.height))
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            cg.saveGState()
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
    }
}