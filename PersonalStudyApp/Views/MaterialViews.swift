import SwiftUI
import PhotosUI
import PDFKit
import UniformTypeIdentifiers
import VisionKit
import UIKit

enum MaterialImportSource: String, Identifiable, Equatable {
    case scan
    case photos
    case file
    case link

    var id: String { rawValue }
}

private struct PendingImportPage: Identifiable {
    let id = UUID()
    let image: UIImage
    let embeddedText: String
}

private enum MaterialImportAlert: Identifiable {
    case unsupportedScan
    case error(String)

    var id: String {
        switch self {
        case .unsupportedScan:
            return "unsupportedScan"
        case .error(let message):
            return "error-\(message)"
        }
    }
}

private extension MaterialImportSource {
    var defaultSourceType: String {
        switch self {
        case .scan, .photos:
            return "教辅"
        case .file:
            return "PDF"
        case .link:
            return "网课链接"
        }
    }

    var defaultTitleBase: String {
        switch self {
        case .scan:
            return "扫描资料"
        case .photos:
            return "相册资料"
        case .file:
            return "文件资料"
        case .link:
            return "链接资料"
        }
    }
}

struct MaterialImportView: View {
    private let source: MaterialImportSource
    private let presetFileURL: URL?
    private let onSaved: () -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var subject: Subject
    @State private var grade = ""
    @State private var chapter = ""
    @State private var tagsText = ""
    @State private var sourceType: String
    @State private var urlString = ""

    @State private var pages: [PendingImportPage] = []
    @State private var pdfTruncated = false
    @State private var importedFileName: String?

    @State private var isSaving = false
    @State private var isImporting = false
    @State private var progressText = ""

    private var isBusy: Bool { isSaving || isImporting }

    @State private var alert: MaterialImportAlert?
    @State private var duplicateTitle: String?
    @State private var pendingMaterial: Material?
    @State private var pendingPages: [MaterialPage] = []
    @State private var showScanner = false
    @State private var showPhotosPicker = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []

    private let gradeOptions = ["", "高一上", "高一下", "高二上", "高二下", "高三上", "高三下"]
    private let sourceTypes = ["教辅", "试卷", "笔记", "PDF", "网课链接", "其他"]

    init(source: MaterialImportSource, defaultSubject: Subject? = nil, presetFileURL: URL? = nil, onSaved: @escaping () -> Void) {
        self.source = source
        self.presetFileURL = presetFileURL
        self.onSaved = onSaved
        _subject = State(initialValue: defaultSubject ?? .chinese)
        _sourceType = State(initialValue: source.defaultSourceType)
    }

    private var canSave: Bool {
        switch source {
        case .link:
            return !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return !pages.isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("标题", text: $title)

                    Picker("学科", selection: $subject) {
                        ForEach(Subject.allCases, id: \.rawValue) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }

                    Picker("年级学期", selection: $grade) {
                        ForEach(gradeOptions, id: \.self) { item in
                            Text(item.isEmpty ? "未选择" : item).tag(item)
                        }
                    }

                    TextField("章节（可选）", text: $chapter)
                    TextField("标签（逗号或空格分隔）", text: $tagsText)

                    Picker("来源类型", selection: $sourceType) {
                        ForEach(sourceTypes, id: \.self) { item in
                            Text(item).tag(item)
                        }
                    }

                    if source == .link {
                        TextField("链接", text: $urlString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                if source != .link {
                    contentSection
                }

                if isBusy {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(progressText.isEmpty ? (isImporting ? "正在导入…" : "正在保存…") : progressText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle("导入资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .disabled(isBusy)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(!canSave || isBusy)
                }
            }
        }
        .interactiveDismissDisabled(isBusy)
        .task {
            if let presetFileURL, pages.isEmpty {
                await importFiles([presetFileURL])
            }
        }
        .sheet(isPresented: $showScanner) {
            DocumentScannerView(
                onFinish: { images in
                    appendScannedImages(images)
                    showScanner = false
                },
                onCancel: {
                    showScanner = false
                }
            )
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $photoItems,
            maxSelectionCount: 20,
            matching: .images
        )
        .sheet(isPresented: $showFileImporter) {
            DocumentPickerView(
                onPick: { urls in
                    showFileImporter = false
                    Task { await importFiles(urls) }
                },
                onCancel: {
                    showFileImporter = false
                }
            )
        }
        .onChange(of: photoItems) { _, newItems in
            Task { await loadPhotoItems(newItems) }
        }
        .confirmationDialog(
            "疑似重复导入",
            isPresented: Binding(get: { duplicateTitle != nil },
                                 set: { if !$0 { duplicateTitle = nil } }),
            titleVisibility: .visible
        ) {
            Button("仍要导入") {
                if let material = pendingMaterial {
                    finishSave(material: material, pages: pendingPages)
                }
                duplicateTitle = nil
                pendingMaterial = nil
                pendingPages = []
            }
            Button("取消导入", role: .cancel) {
                for page in pendingPages where !page.imagePath.isEmpty {
                    ImageStore.delete(fileName: page.imagePath)
                }
                DiagnosticLog.record(database: database, stage: "资料导入取消重复",
                                     message: "与已有资料《\(duplicateTitle ?? "")》内容相同，用户取消")
                duplicateTitle = nil
                pendingMaterial = nil
                pendingPages = []
            }
        } message: {
            Text("这份资料和已有资料《\(duplicateTitle ?? "")》内容相同，重复导入会重复整理扣费。确定还要再导入一份吗？")
        }
        .alert(item: $alert) { item in
            switch item {
            case .unsupportedScan:
                return Alert(
                    title: Text("不支持扫描"),
                    message: Text("当前设备不支持扫描，请使用相册导入。"),
                    dismissButton: .default(Text("好"))
                )
            case .error(let message):
                return Alert(
                    title: Text("导入失败"),
                    message: Text(message),
                    dismissButton: .default(Text("好"))
                )
            }
        }
    }

    @ViewBuilder
    private var contentSection: some View {
        Section {
            if pages.isEmpty {
                contentPickerButton
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                            ZStack(alignment: .bottomTrailing) {
                                Image(uiImage: page.image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 96)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                Text("\(index + 1)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.6), in: Capsule())
                                    .padding(4)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Text("共 \(pages.count) 页")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全部移除", role: .destructive) {
                        pages.removeAll()
                        pdfTruncated = false
                    }
                }

                contentPickerButton

                if pdfTruncated {
                    Text("PDF 超过 60 页，仅导入前 60 页。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("内容")
        }
    }

    @ViewBuilder
    private var contentPickerButton: some View {
        switch source {
        case .scan:
            Button {
                if VNDocumentCameraViewController.isSupported {
                    showScanner = true
                } else {
                    alert = .unsupportedScan
                }
            } label: {
                Label("扫描文档", systemImage: "doc.viewfinder")
            }
        case .photos:
            Button {
                showPhotosPicker = true
            } label: {
                Label("从相册选择", systemImage: "photo.on.rectangle")
            }
        case .file:
            Button {
                showFileImporter = true
            } label: {
                Label("从文件选择（PDF/图片）", systemImage: "folder")
            }
        case .link:
            EmptyView()
        }
    }

    private func defaultTitle() -> String {
        let stamp = Date.now.formatted(date: .abbreviated, time: .shortened)
        switch source {
        case .scan: return "扫描资料 \(stamp)"
        case .photos: return "相册资料 \(stamp)"
        case .file: return importedFileName ?? "文件资料 \(stamp)"
        case .link: return URL(string: urlString)?.host ?? "网课链接 \(stamp)"
        }
    }

    @MainActor
    private func loadPhotoItems(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        isSaving = true
        defer { isSaving = false; progressText = "" }
        for item in items {
            if pages.count >= 60 { pdfTruncated = true; break }
            progressText = "正在读取照片…"
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else {
                    // S00：相册图片读不出落失败记录
                    DiagnosticLog.record(database: database,
                                         taskId: DiagnosticLog.newTaskId(kind: "import"),
                                         stage: "资料导入失败：相册图片无法读取",
                                         errorType: "unreadableFile",
                                         message: "所选相册图片无法载入，已跳过")
                    continue
                }
                pages.append(PendingImportPage(image: image, embeddedText: ""))
            } catch {
                DiagnosticLog.record(database: database,
                                     taskId: DiagnosticLog.newTaskId(kind: "import"),
                                     stage: "资料导入失败：相册读取出错", error: error)
                alert = .error(chineseErrorMessage(error))
            }
        }
        photoItems = []
    }

    @MainActor
    private func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty, !isImporting else { return }
        isImporting = true
        progressText = "正在导入…"
        defer { isImporting = false; progressText = "" }
        for url in urls {
            if pages.count >= 60 { pdfTruncated = true; break }
            if url.pathExtension.lowercased() == "pdf" {
                await loadPDF(url: url)
            } else {
                progressText = "正在导入图片…"
                let accessing = url.startAccessingSecurityScopedResource()
                let image = await Task.detached(priority: .userInitiated) {
                    UIImage(contentsOfFile: url.path)
                }.value
                if accessing { url.stopAccessingSecurityScopedResource() }
                guard let image else {
                    // S00：不可读图片落失败记录，不再静默跳过
                    DiagnosticLog.record(database: database,
                                         taskId: DiagnosticLog.newTaskId(kind: "import"),
                                         stage: "资料导入失败：图片无法读取",
                                         errorType: "unreadableFile",
                                         message: "文件《\(url.lastPathComponent)》无法读取为图片，已跳过")
                    continue
                }
                pages.append(PendingImportPage(image: image, embeddedText: ""))
            }
        }
    }

    @MainActor
    private func loadPDF(url: URL) async {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url) else {
            // S00：不可读文件落失败记录（具体步骤+文件名），不只弹框
            DiagnosticLog.record(database: database,
                                 taskId: DiagnosticLog.newTaskId(kind: "import"),
                                 stage: "资料导入失败：PDF无法打开",
                                 errorType: "unreadableFile",
                                 message: "文件《\(url.lastPathComponent)》无法打开，可能是文件损坏或格式不支持")
            alert = .error("无法打开这个 PDF 文件")
            return
        }
        if importedFileName == nil {
            importedFileName = url.deletingPathExtension().lastPathComponent
        }
        let total = document.pageCount
        for index in 0..<total {
            if pages.count >= 60 { pdfTruncated = true; break }
            guard let page = document.page(at: index) else { continue }
            progressText = "正在导入第 \(index + 1)/\(min(total, 60)) 页…"
            let bounds = page.bounds(for: .mediaBox)
            let size = CGSize(width: bounds.width * 2, height: bounds.height * 2)
            let embeddedText = page.string ?? ""
            // 逐页渲染放后台，避免大 PDF 长时间堵主线程导致界面无反应
            let image = await Task.detached(priority: .userInitiated) {
                page.thumbnail(of: size, for: .mediaBox)
            }.value
            pages.append(PendingImportPage(image: image, embeddedText: embeddedText))
        }
    }

    @MainActor
    private func save() async {
        guard canSave else { return }
        isSaving = true
        progressText = "正在保存…"
        let importStartedAt = Date()
        defer { isSaving = false; progressText = "" }
        do {
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = trimmedTitle.isEmpty ? defaultTitle() : trimmedTitle
            let tags = tagsText
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "、" })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let linkURL: String = {
                if case .link = source {
                    return urlString.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return ""
            }()
            let material = Material(
                title: finalTitle,
                subjectRaw: subject.rawValue,
                grade: grade,
                chapter: chapter,
                sourceType: sourceType,
                tagsJSON: encodeTags(tags),
                urlString: linkURL
            )
            var materialPages: [MaterialPage] = []
            for (index, page) in pages.enumerated() {
                progressText = "正在识别第 \(index + 1)/\(pages.count) 页…"
                let path = try ImageStore.save(image: page.image)
                let ocr = page.embeddedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? await OCRService.recognize(image: page.image)
                    : page.embeddedText
                materialPages.append(MaterialPage(
                    materialId: material.id,
                    pageIndex: index,
                    imagePath: path,
                    ocrText: ocr,
                    correctedText: ocr,
                    latexText: ""
                ))
            }
            DiagnosticLog.record(database: database, taskId: "material-\(material.id)",
                                 stage: "资料导入OCR完成", startedAt: importStartedAt,
                                 message: "共 \(materialPages.count) 页")
            // 内容哈希去重：与已有资料正文相同先提示，防重复入库与重复整理扣费
            if let dup = ContentFingerprint.duplicateMaterialTitle(
                database: database,
                pageTexts: materialPages.map { $0.correctedText.isEmpty ? $0.ocrText : $0.correctedText }) {
                pendingMaterial = material
                pendingPages = materialPages
                duplicateTitle = dup
                DiagnosticLog.record(database: database, taskId: "material-\(material.id)",
                                     stage: "资料导入疑似重复", startedAt: importStartedAt,
                                     message: "与已有资料《\(dup)》内容相同，等待用户确认")
                return
            }
            finishSave(material: material, pages: materialPages)
        } catch {
            DiagnosticLog.record(database: database, stage: "资料导入失败",
                                 startedAt: importStartedAt, error: error)
            alert = .error(chineseErrorMessage(error))
        }
    }

    @MainActor
    private func finishSave(material: Material, pages materialPages: [MaterialPage]) {
        do {
            try database.saveMaterial(material, pages: materialPages)
            database.bumpDataVersion()
            DiagnosticLog.record(database: database, taskId: "material-\(material.id)",
                                 stage: "资料导入完成",
                                 message: "《\(material.title)》共 \(materialPages.count) 页")
            // Agent 自动整理：分类/标签/摘要/知识卡草稿/逐页知识地图（后台，可取消）
            AgentCenter.shared.enqueueMaterial(database: database, materialId: material.id)
            onSaved()
            dismiss()
        } catch {
            DiagnosticLog.record(database: database, taskId: "material-\(material.id)",
                                 stage: "资料导入保存失败", error: error)
            alert = .error(chineseErrorMessage(error))
        }
    }

    private func appendScannedImages(_ images: [UIImage]) {
        for image in images {
            if pages.count >= 60 { pdfTruncated = true; break }
            pages.append(PendingImportPage(image: image, embeddedText: ""))
        }
    }
}

private extension MaterialImportView {
    func encodeTags(_ tags: [String]) -> String {
        var seen = Set<String>()
        let unique = tags.filter { seen.insert($0).inserted }
        guard let data = try? JSONEncoder().encode(unique),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }
}

/// 系统文件选择器。asCopy: true 让系统负责拷贝文件（含 iCloud 未下载文件的下载），
/// 避免 SwiftUI fileImporter 从 sheet 内呈现时不回调、以及安全作用域问题。
struct DocumentPickerView: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .image], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

struct MaterialDetailView: View {
    let materialId: String
    @EnvironmentObject private var db: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme

    @State private var material: Material
    @State private var pages: [MaterialPage] = []
    @State private var selectedPage = 0
    @State private var mode = 2
    @State private var proofreadPage: MaterialPage?
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var zoomImage: UIImage?
    @State private var errorMessage: String?

    init(materialId: String, initialMaterial: Material, initialPageIndex: Int = 0) {
        self.materialId = materialId
        _material = State(initialValue: initialMaterial)
        _selectedPage = State(initialValue: max(0, initialPageIndex))
        _mode = State(initialValue: 0)
    }

    private var currentPage: MaterialPage? {
        guard !pages.isEmpty else { return nil }
        return pages[min(max(selectedPage, 0), pages.count - 1)]
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }
    private var zoomBinding: Binding<Bool> {
        Binding(get: { zoomImage != nil }, set: { if !$0 { zoomImage = nil } })
    }
    private var proofreadBinding: Binding<Bool> {
        Binding(get: { proofreadPage != nil }, set: { if !$0 { proofreadPage = nil } })
    }

    var body: some View {
        ZStack {
            AuroraBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    NavigationLink {
                        PageMapView(materialId: materialId, materialTitle: material.title)
                    } label: {
                        Label("逐页知识地图", systemImage: "map")
                            .font(.subheadline.weight(.semibold))
                    }
                    linkCard
                    if pages.isEmpty {
                        GlassCard(radius: 18, padding: 16, level: .thin) {
                            Text("暂无页面记录").font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        if pages.count > 1 { pageSelector }
                        modePicker
                        pageContent
                    }
                }
                .padding()
            }
        }
        .navigationTitle(material.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("校对") { proofreadPage = currentPage }.disabled(currentPage == nil)
                Button("编辑") { showEdit = true }
                Button(role: .destructive) { showDeleteConfirm = true } label: { Image(systemName: "trash") }
            }
        }
        .onAppear(perform: reloadPages)
        .onChange(of: pages.count) { _, count in
            if selectedPage >= count { selectedPage = 0 }
        }
        .sheet(isPresented: proofreadBinding) {
            if let page = proofreadPage {
                PageProofreadView(page: page) { reloadPages() }
            }
        }
        .sheet(isPresented: $showEdit) {
            MaterialEditView(material: material) { material = $0 }
        }
        .fullScreenCover(isPresented: zoomBinding) {
            if let image = zoomImage { ZoomImageView(image: image) }
        }
        .confirmationDialog("删除该材料？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive, action: performDelete)
            Button("取消", role: .cancel) {}
        } message: {
            Text("将同时删除所有页面图片，操作不可恢复。")
        }
        .alert("操作失败", isPresented: alertBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var header: some View {
        GlassCard(radius: 22, padding: 18, level: .hero, glow: AppTheme.subjectColor(material.subject, scheme)) {
            VStack(alignment: .leading, spacing: 10) {
                Text(material.title).font(.title2.bold())
                HStack(spacing: 8) {
                    SubjectBadge(subject: material.subject)
                    if !material.grade.isEmpty { chip(material.grade) }
                    if !material.chapter.isEmpty { chip(material.chapter) }
                    if !material.sourceType.isEmpty { chip(material.sourceType) }
                }
                if !material.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(material.tags, id: \.self) { tag in chip("#" + tag) }
                        }
                    }
                }
                Text("共 \(pages.count) 页").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var linkCard: some View {
        if !material.urlString.isEmpty {
            GlassCard(radius: 18, padding: 14, level: .thin) {
                HStack(spacing: 12) {
                    Image(systemName: "link").foregroundStyle(AppTheme.accent(scheme))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("外部链接").font(.subheadline.weight(.semibold))
                        Text(material.urlString).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Text("不内置播放，将在浏览器打开").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开") { openLink() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }
    }

    private var pageSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, _ in
                    Button { selectedPage = index } label: {
                        Text("第\(index + 1)页")
                            .font(.subheadline)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(selectedPage == index ? AppTheme.accent(scheme).opacity(0.18) : Color.secondary.opacity(0.08), in: Capsule())
                            .overlay(Capsule().stroke(selectedPage == index ? AppTheme.accent(scheme) : Color.clear, lineWidth: 1))
                            .foregroundStyle(selectedPage == index ? AppTheme.accent(scheme) : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var modePicker: some View {
        Picker("显示模式", selection: $mode) {
            Text("原图").tag(0)
            Text("文字").tag(1)
            Text("对照").tag(2)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var pageContent: some View {
        if let page = currentPage {
            VStack(alignment: .leading, spacing: 14) {
                if mode != 1 { imageSection(page) }
                if mode != 0 { textSection(page) }
            }
        } else {
            Text("请选择页面").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func imageSection(_ page: MaterialPage) -> some View {
        if let image = ImageStore.loadImage(fileName: page.imagePath) {
            Image(uiImage: image)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.2)))
                .onTapGesture { zoomImage = image }
        } else {
            GlassCard(radius: 14, padding: 20, level: .thin) {
                Label("图片缺失", systemImage: "photo").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func textSection(_ page: MaterialPage) -> some View {
        let text = page.correctedText.isEmpty ? page.ocrText : page.correctedText
        GlassCard(radius: 14, padding: 16, level: .thin) {
            VStack(alignment: .leading, spacing: 8) {
                if !page.latexText.isEmpty {
                    LatexTextView(text: page.latexText)
                } else if !text.isEmpty {
                    Text(text).font(.body)
                } else {
                    Label("暂无识别文字，可点“校对”手动输入", systemImage: "text.badge.xmark")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.secondary.opacity(0.12), in: Capsule())
    }

    private func reloadPages() {
        pages = db.fetchPages(materialId: materialId)
        if selectedPage >= pages.count { selectedPage = 0 }
    }

    private func openLink() {
        guard let url = URL(string: material.urlString) else { errorMessage = "链接格式无效"; return }
        openURL(url)
    }

    private func performDelete() {
        do {
            let files = try db.deleteMaterial(id: materialId)
            for file in files { ImageStore.delete(fileName: file) }
            db.bumpDataVersion()
            dismiss()
        } catch {
            errorMessage = chineseErrorMessage(error)
        }
    }
}

struct ZoomImageView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    // S02 原图可放大：双指捏合缩放+拖动平移+双击复位，看清原图细节
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(lastScale * value, 1), 6)
                        }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1 { offset = .zero; lastOffset = .zero }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            guard scale > 1 else { return }
                            offset = CGSize(width: lastOffset.width + value.translation.width,
                                            height: lastOffset.height + value.translation.height)
                        }
                        .onEnded { _ in lastOffset = offset }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero
                    }
                }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } }
            }
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

struct PageProofreadView: View {
    let page: MaterialPage
    var onSaved: () -> Void
    @EnvironmentObject private var db: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @State private var corrected: String
    @State private var latex: String
    private let pageImage: UIImage?
    @State private var errorMessage: String?

    init(page: MaterialPage, onSaved: @escaping () -> Void) {
        self.page = page
        self.onSaved = onSaved
        _corrected = State(initialValue: page.correctedText)
        _latex = State(initialValue: page.latexText)
        pageImage = ImageStore.loadImage(fileName: page.imagePath)
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("AI 强化识别") {
                    AITranscribeSection(
                        image: pageImage,
                        // 还没改过本地识别原文时可直接替换免确认；改过才弹覆盖确认
                        existingText: (corrected == page.ocrText && latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            ? ""
                            : (corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? latex : corrected),
                        ocrText: page.ocrText,
                        onReplace: { text in
                            corrected = text
                            latex = text
                        },
                        onAppend: { text in
                            corrected = corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? text
                                : corrected + "\n" + text
                            latex = latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? text
                                : latex + "\n" + text
                        }
                    )
                }
                Section("识别文字") {
                    TextEditor(text: $corrected).frame(minHeight: 180)
                }
                Section {
                    TextEditor(text: $latex).frame(minHeight: 100).font(.system(.body, design: .monospaced))
                } header: {
                    Text("LaTeX 公式")
                } footer: {
                    Text("用 $...$ 包公式，例如 $x^2 + y^2 = r^2$")
                }
                if !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("预览") { LatexTextView(text: latex) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle("校对文字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) }
            }
            .alert("保存失败", isPresented: alertBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() {
        do {
            try db.updatePageText(pageId: page.id, corrected: corrected, latex: latex)
            db.bumpDataVersion()
            onSaved()
            dismiss()
        } catch {
            errorMessage = chineseErrorMessage(error)
        }
    }
}

struct MaterialEditView: View {
    let material: Material
    var onSaved: (Material) -> Void
    @EnvironmentObject private var db: AppDatabase
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var subject: Subject
    @State private var grade: String
    @State private var chapter: String
    @State private var tagsText: String
    @State private var sourceType: String
    @State private var urlString: String
    @State private var errorMessage: String?
    private let gradeOptions: [String]

    private static let sourceTypes = ["教辅", "试卷", "笔记", "PDF", "网课链接", "其他"]

    init(material: Material, onSaved: @escaping (Material) -> Void) {
        self.material = material
        self.onSaved = onSaved
        _title = State(initialValue: material.title)
        _subject = State(initialValue: material.subject)
        _grade = State(initialValue: material.grade)
        _chapter = State(initialValue: material.chapter)
        _tagsText = State(initialValue: material.tags.joined(separator: ", "))
        _sourceType = State(initialValue: material.sourceType)
        _urlString = State(initialValue: material.urlString)
        var options = ["", "高一上", "高一下", "高二上", "高二下", "高三上", "高三下"]
        if !options.contains(material.grade) { options.append(material.grade) }
        gradeOptions = options
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("标题", text: $title)
                    Picker("科目", selection: $subject) {
                        ForEach(Subject.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("年级", selection: $grade) {
                        ForEach(gradeOptions, id: \.self) { option in
                            Text(option.isEmpty ? "未设置" : option).tag(option)
                        }
                    }
                    TextField("章节", text: $chapter)
                }
                Section("分类") {
                    TextField("标签（逗号分隔）", text: $tagsText)
                    Picker("来源类型", selection: $sourceType) {
                        ForEach(Self.sourceTypes, id: \.self) { Text($0).tag($0) }
                    }
                    if sourceType == "网课链接" || !urlString.isEmpty {
                        TextField("链接 URL", text: $urlString)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle("编辑材料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("保存失败", isPresented: alertBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() {
        let tags = tagsText.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let tagsJSON: String
        if let data = try? JSONEncoder().encode(tags), let string = String(data: data, encoding: .utf8) {
            tagsJSON = string
        } else {
            tagsJSON = "[]"
        }
        let updated = Material(
            id: material.id,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            subjectRaw: subject.rawValue,
            grade: grade,
            chapter: chapter,
            sourceType: sourceType,
            tagsJSON: tagsJSON,
            urlString: urlString.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: material.createdAt,
            updatedAt: Date()
        )
        do {
            try db.updateMaterial(updated)
            db.bumpDataVersion()
            onSaved(updated)
            dismiss()
        } catch {
            errorMessage = chineseErrorMessage(error)
        }
    }
}