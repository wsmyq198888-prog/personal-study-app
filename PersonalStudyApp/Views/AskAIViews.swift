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

private struct CardPayload: Identifiable {
    let id = UUID()
    let card: KnowledgeCard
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
    var citations: [RetrievedChunk] = []
    var retrievalNote: String?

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
    @State private var showVoiceTutor: Bool = false
    @State private var showConfigAlert: Bool = false
    @FocusState private var inputFocused: Bool
    @State private var alertItem: AlertItem?
    @State private var previewItem: ImagePreviewItem?
    @State private var mistakePayload: MistakePayload?
    @State private var copiedId: UUID?
    @State private var useMaterialSearch: Bool = false
    @State private var pendingChunks: [RetrievedChunk] = []
    @State private var showNoResultDialog: Bool = false
    @State private var cardPayload: CardPayload?
    @State private var citationPreview: RetrievedChunk?
    @State private var pendingSendText: String = ""
    @State private var pendingSendImage: Data?

    private var canSend: Bool {
        if !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if pendingImageData != nil { return true }
        return false
    }

    private var scopeText: String {
        if let material = selectedMaterial {
            return material.title
        }
        if let subject = selectedSubject {
            return subject.rawValue + "资料"
        }
        return "全部资料"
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
        .dismissKeyboardOnBlankTap()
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
        .fullScreenCover(isPresented: $showVoiceTutor) {
            VoiceTutorView(
                questionText: draftText,
                imageData: pendingImageData,
                subject: selectedSubject,
                sourceMistakeId: nil,
                database: database
            )
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            config = AIConfig.load()
        }) {
            NavigationStack {
                AISettingsView()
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
                useMaterialSearch = true
                showMaterialPicker = false
            })
        }
        .sheet(item: $cardPayload) { payload in
            KnowledgeCardEditorView(prefill: payload.card) {
                cardPayload = nil
            }
        }
        .sheet(item: $citationPreview) { chunk in
            CitationPageSheet(chunk: chunk)
        }
        .confirmationDialog("资料中没有找到相关内容", isPresented: $showNoResultDialog, titleVisibility: .visible) {
            Button("纯 AI 回答") {
                pendingChunks = []
                appendAndStream()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("你的资料里没检索到相关片段。可以改个问法，或直接让 AI 回答（不带出处）。")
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
        .alert("先配置 AI 接口", isPresented: $showConfigAlert) {
            Button("去设置配置") {
                showSettings = true
            }
            Button("稍后再说", role: .cancel) {}
        } message: {
            Text("问 AI 需要先在「AI 接口」里填写密钥（接口地址和模型已预填）。配置好就能拍题、打字和基于资料提问。")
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
                    if config.isConfigured {
                        showVoiceTutor = true
                    } else {
                        showConfigAlert = true
                    }
                } label: {
                    Image(systemName: "phone.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(AppTheme.accent(colorScheme), in: Circle())
                }
                .accessibilityLabel("语音讲题")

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
                    useMaterialSearch.toggle()
                    if useMaterialSearch {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: useMaterialSearch ? "checkmark.circle.fill" : "circle")
                        Text("基于我的资料")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(useMaterialSearch ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(useMaterialSearch ? AnyShapeStyle(AppTheme.accent(colorScheme)) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())

                if useMaterialSearch {
                    Button {
                        showMaterialPicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text.magnifyingglass")
                            Text(scopeText)
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.accent(colorScheme))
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
                hintRow(icon: "camera.viewfinder", text: "拍一张题目照片，我来帮你拆解") {
                    if config.isConfigured {
                        showCamera = true
                    } else {
                        showConfigAlert = true
                    }
                }
                hintRow(icon: "keyboard", text: "直接打字描述你的疑问") {
                    if config.isConfigured {
                        inputFocused = true
                    } else {
                        showConfigAlert = true
                    }
                }
                hintRow(icon: "doc.text", text: "基于某份资料提问，答案更贴合") {
                    if config.isConfigured {
                        useMaterialSearch = true
                        showMaterialPicker = true
                    } else {
                        showConfigAlert = true
                    }
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 30)
    }

    private func hintRow(icon: String, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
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
        }
        .buttonStyle(PressableButtonStyle())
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

                            if !message.citations.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("出处（点按看原页）")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    ForEach(message.citations) { chunk in
                                        Button {
                                            citationPreview = chunk
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: "doc.text")
                                                    .font(.caption2)
                                                Text("[\(chunk.id)]《\(chunk.materialTitle)》第\(chunk.pageNumber)页")
                                                    .font(.caption.weight(.medium))
                                                    .lineLimit(1)
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 9, weight: .semibold))
                                            }
                                            .foregroundStyle(AppTheme.accent(colorScheme))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(AppTheme.accent(colorScheme).opacity(0.10), in: Capsule())
                                        }
                                        .buttonStyle(PressableButtonStyle())
                                    }
                                }
                            }

                            if let note = message.retrievalNote, !note.isEmpty {
                                Text(note)
                                    .font(.caption2)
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
                sendPreset("我没懂，请先检查我可能缺的前置知识，用更基础的讲法一步步讲。", forceStrongModel: true)
            } label: {
                Label("没懂", systemImage: "questionmark.circle")
            }
            Button {
                openSaveMistake(for: message)
            } label: {
                Label("存错题", systemImage: "tray.and.arrow.down")
            }
            Button {
                openSaveCard(for: message)
            } label: {
                Label("存知识卡", systemImage: "rectangle.stack.badge.plus")
            }
        }
        .font(.caption2)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.62)
        .disabled(isGenerating)
    }

    private func usageText(_ usage: AIUsageInfo) -> String {
        let total = usage.promptTokens + usage.completionTokens
        var text = "tokens \(total)（输入 \(usage.promptTokens) / 输出 \(usage.completionTokens)）"
        if usage.cachedTokens > 0 {
            text += " · 缓存命中 \(usage.cachedTokens)"
        }
        if let cost = AIService.estimatedCostCredits(model: usage.modelName, usage: usage) {
            text += " · 约 \(cost) 积分"
        }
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
                if !config.isConfigured {
                    Button {
                        showConfigAlert = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title2)
                            .foregroundStyle(AppTheme.accent(colorScheme))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加照片或资料")
                } else {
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
                }

                TextField("输入你的问题…", text: $draftText, axis: .vertical)
                    .focused($inputFocused)
                    .lineLimit(1...5)
                    .font(.system(size: 16))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = true }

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
            showConfigAlert = true
            return
        }
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || pendingImageData != nil else { return }

        pendingSendText = text
        pendingSendImage = pendingImageData

        if useMaterialSearch && !text.isEmpty {
            let chunks = database.retrieveMaterialChunks(
                query: text,
                subject: selectedMaterial == nil ? selectedSubject : nil,
                materialId: selectedMaterial?.id,
                limit: 6
            )
            if chunks.isEmpty {
                showNoResultDialog = true
                return
            }
            pendingChunks = chunks
        } else {
            pendingChunks = []
        }
        appendAndStream()
    }

    private func appendAndStream() {
        let userMessage = ChatMessage(role: .user, text: pendingSendText, imageData: pendingSendImage)
        messages.append(userMessage)
        draftText = ""
        pendingImageData = nil
        pendingSendText = ""
        pendingSendImage = nil
        beginStreaming(useCache: true)
    }

    private func sendPreset(_ text: String, forceStrongModel: Bool = false) {
        guard !isGenerating else { return }
        guard config.isConfigured else {
            showConfigAlert = true
            return
        }
        if useMaterialSearch {
            let lastQuestion = messages.last(where: { $0.role == .user })?.text ?? ""
            if !lastQuestion.isEmpty {
                pendingChunks = database.retrieveMaterialChunks(
                    query: lastQuestion,
                    subject: selectedMaterial == nil ? selectedSubject : nil,
                    materialId: selectedMaterial?.id,
                    limit: 6
                )
            } else {
                pendingChunks = []
            }
        } else {
            pendingChunks = []
        }
        messages.append(ChatMessage(role: .user, text: text, imageData: nil))
        beginStreaming(useCache: true, forceStrongModel: forceStrongModel)
    }

    private func beginStreaming(useCache: Bool, forceStrongModel: Bool = false) {
        guard !isGenerating else { return }
        guard config.isConfigured else {
            showConfigAlert = true
            return
        }
        guard messages.last?.role == .user else { return }

        let history = messages
        let chunks = pendingChunks
        pendingChunks = []
        let prompt = systemPromptText(chunks: chunks)
        let assistantId = UUID()
        let modelName = config.model
        let cfg = config
        let db = database
        let contextId: String
        if !chunks.isEmpty {
            contextId = "mat:" + chunks.map { $0.pageId }.joined(separator: ",")
        } else {
            contextId = selectedMaterial?.id ?? "chat"
        }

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
                                                  purpose: chunks.isEmpty ? "ask" : "ask-material",
                                                  contextId: contextId,
                                                  useCache: useCache,
                                                  database: db,
                                                  forceStrongModel: forceStrongModel)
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
                        let validated = Self.validateCitations(text: accumulated, chunks: chunks)
                        updateMessage(assistantId) { msg in
                            msg.text = validated.text
                            msg.citations = validated.citations
                            msg.retrievalNote = validated.note
                            msg.usage = capturedUsage
                            if let actualModel = capturedUsage?.modelName, !actualModel.isEmpty {
                                msg.modelName = actualModel
                            }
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
                    var description = chineseErrorMessage(error)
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
        if useMaterialSearch, let question = messages.last?.text, !question.isEmpty {
            pendingChunks = database.retrieveMaterialChunks(
                query: question,
                subject: selectedMaterial == nil ? selectedSubject : nil,
                materialId: selectedMaterial?.id,
                limit: 6
            )
        } else {
            pendingChunks = []
        }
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

    private func systemPromptText(chunks: [RetrievedChunk]) -> String {
        if !chunks.isEmpty {
            var prompt = AIService.systemPrompt(mode: mode,
                                                subject: selectedSubject,
                                                materialTitle: nil,
                                                materialContext: nil)
            prompt += "\n\n下面是从学生资料中检索到的片段，每段有唯一编号："
            for chunk in chunks {
                prompt += "\n[\(chunk.id)]《\(chunk.materialTitle)》第\(chunk.pageNumber)页：\(chunk.text)"
            }
            prompt += "\n\n引用规则（必须严格遵守）："
            prompt += "\n1. 凡依据上面片段得出的内容，在句末标注对应编号，如 [S1]；只能引用上面出现过的编号，禁止编造编号、资料名和页码。"
            prompt += "\n2. 片段里没有的内容，先明说「资料中没有找到」，再补充讲解并标注「AI 补充」。"
            prompt += "\n3. 不要复述片段原文大段内容，用自己的话讲清。"
            prompt += "\n\n" + AgentCenter.shared.profileContext(database: database)
            return prompt
        }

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
            + "\n\n" + AgentCenter.shared.profileContext(database: database)
    }

    // MARK: - Citations & Cards

    /// 出处校验：只保留真实存在的片段编号，编造的编号标记一律剔除、不显示出处
    private static func validateCitations(text: String, chunks: [RetrievedChunk]) -> (text: String, citations: [RetrievedChunk], note: String?) {
        guard !chunks.isEmpty else { return (text, [], nil) }
        let validIds = Set(chunks.map { $0.id })
        var citedIds: [String] = []
        var cleaned = text
        if let regex = try? NSRegularExpression(pattern: "\\[(S\\d+)\\]") {
            let nsText = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            for match in matches where match.numberOfRanges > 1 {
                let cid = nsText.substring(with: match.range(at: 1))
                if validIds.contains(cid), !citedIds.contains(cid) {
                    citedIds.append(cid)
                }
            }
            // 剔除不存在的编号标记
            var result = ""
            var lastEnd = 0
            for match in matches where match.numberOfRanges > 1 {
                let cid = nsText.substring(with: match.range(at: 1))
                if !validIds.contains(cid) {
                    result += nsText.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
                    lastEnd = match.range.location + match.range.length
                }
            }
            result += nsText.substring(from: lastEnd)
            cleaned = result
        }
        let citations = citedIds.compactMap { cid in chunks.first(where: { $0.id == cid }) }
        let note: String? = citations.isEmpty ? "本次回答未引用资料出处，请注意核对。" : nil
        return (cleaned, citations, note)
    }

    private func openSaveCard(for message: ChatMessage) {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let previousUser = messages[..<index].last(where: { $0.role == .user })
        let question = previousUser?.text ?? ""
        let subject = selectedSubject ?? Subject.math
        let titleSource = question.isEmpty ? "知识卡" : question
        var card = KnowledgeCard(
            subjectRaw: subject.rawValue,
            title: String(titleSource.prefix(30)),
            front: question,
            back: message.text
        )
        if let first = message.citations.first {
            card.sourceMaterialId = first.materialId
            card.sourcePageId = first.pageId
        } else if let material = selectedMaterial {
            card.sourceMaterialId = material.id
        }
        cardPayload = CardPayload(card: card)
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
                alertItem = AlertItem(text: "读取照片失败：\(chineseErrorMessage(error))")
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
            alertItem = AlertItem(text: "读取文件失败：\(chineseErrorMessage(error))")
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
// MARK: - 出处原页

struct CitationPageSheet: View {
    let chunk: RetrievedChunk

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var zoomImage: UIImage?

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground().ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        GlassCard(radius: 20, padding: 16, level: .hero,
                                  glow: AppTheme.subjectColor(Subject(rawValue: chunk.subjectRaw) ?? .chinese, colorScheme)) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("[\(chunk.id)]《\(chunk.materialTitle)》")
                                    .font(.headline)
                                Text("第 \(chunk.pageNumber) 页 · \(chunk.subjectRaw)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if !chunk.imagePath.isEmpty, let image = ImageStore.loadImage(fileName: chunk.imagePath) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                )
                                .onTapGesture { zoomImage = image }
                            Text("点按图片放大")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        GlassCard(radius: 18, padding: 16, level: .regular) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("引用片段")
                                    .font(.subheadline.weight(.semibold))
                                LatexTextView(text: chunk.text, fontSize: 15)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("出处原页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: Binding(get: { zoomImage != nil },
                                                  set: { if !$0 { zoomImage = nil } })) {
                if let image = zoomImage {
                    ZoomImageView(image: image)
                }
            }
        }
    }
}
