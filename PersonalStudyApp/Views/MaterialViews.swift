import SwiftUI
import SwiftData
import PhotosUI
import UIKit

enum ImportMode {
    case camera, photos
}

private struct PickedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ImportMaterialView: View {
    private let initialMode: ImportMode

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var subject: Subject = .math
    @State private var grade = ""
    @State private var chapter = ""
    @State private var title = ""
    @State private var images: [PickedImage] = []
    @State private var showScanner = false
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var progressText = ""
    @State private var errorMessage: String?
    @State private var didAutoPresent = false

    init(initialMode: ImportMode) {
        self.initialMode = initialMode
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        GlassCard(radius: 22, padding: 16, level: .regular, glow: nil) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("学科")
                                    .font(.headline)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(Subject.allCases, id: \.self) { item in
                                            Button {
                                                withAnimation(AppTheme.standardSpring) {
                                                    subject = item
                                                }
                                            } label: {
                                                HStack(spacing: 6) {
                                                    Image(systemName: AppTheme.subjectIcon(item))
                                                    Text(item.rawValue)
                                                }
                                                .font(.subheadline)
                                                .fontWeight(subject == item ? .semibold : .regular)
                                                .foregroundStyle(.primary)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 9)
                                                .background {
                                                    if subject == item {
                                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                            .fill(AppTheme.subjectColor(item, colorScheme).opacity(0.16))
                                                    } else {
                                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                            .fill(.thinMaterial)
                                                    }
                                                }
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }

                        GlassCard(radius: 22, padding: 16, level: .regular, glow: nil) {
                            VStack(alignment: .leading, spacing: 14) {
                                labeledField("标题", "如：数学必修一", text: $title)
                                labeledField("年级/学期", "如：高一上", text: $grade)
                                labeledField("章节", "如：第一章 函数", text: $chapter)
                            }
                        }

                        GlassCard(radius: 22, padding: 16, level: .regular, glow: nil) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("图片")
                                    .font(.headline)

                                if images.isEmpty {
                                    Text("添加拍照扫描或相册图片，保存后将自动识别文字。")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                } else {
                                    LazyVGrid(
                                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                                        spacing: 10
                                    ) {
                                        ForEach(Array(images.enumerated()), id: \.element.id) { index, picked in
                                            Image(uiImage: picked.image)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 110)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                                .overlay(alignment: .topTrailing) {
                                                    Button {
                                                        images.remove(at: index)
                                                    } label: {
                                                        Image(systemName: "xmark.circle.fill")
                                                            .font(.title3)
                                                            .symbolRenderingMode(.palette)
                                                            .foregroundStyle(.white, .black.opacity(0.55))
                                                            .padding(6)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .disabled(isImporting)
                                                    .accessibilityLabel("删除")
                                                }
                                                .overlay(alignment: .bottomLeading) {
                                                    Text("\(index + 1)")
                                                        .font(.caption2.bold())
                                                        .padding(.horizontal, 7)
                                                        .padding(.vertical, 3)
                                                        .background(.ultraThinMaterial, in: Capsule())
                                                        .padding(6)
                                                }
                                        }
                                    }
                                }

                                HStack(spacing: 12) {
                                    Button {
                                        showScanner = true
                                    } label: {
                                        Label("拍照扫描", systemImage: "doc.viewfinder")
                                            .font(.subheadline.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 12)
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .disabled(isImporting)
                                    .opacity(isImporting ? 0.55 : 1)

                                    Button {
                                        showPhotos = true
                                    } label: {
                                        Label("相册多选", systemImage: "photo.on.rectangle")
                                            .font(.subheadline.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 12)
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .disabled(isImporting)
                                    .opacity(isImporting ? 0.55 : 1)
                                }

                                if isImporting {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                        Text(progressText.isEmpty ? "处理中…" : progressText)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("新增资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .disabled(isImporting)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .disabled(images.isEmpty || isImporting)
                }
            }
            .fullScreenCover(isPresented: $showScanner) {
                DocumentScannerView(
                    onFinish: { imgs in
                        images.append(contentsOf: imgs.map { PickedImage(image: $0) })
                        showScanner = false
                    },
                    onCancel: {
                        showScanner = false
                    }
                )
            }
            .photosPicker(
                isPresented: $showPhotos,
                selection: $photoItems,
                maxSelectionCount: 50,
                matching: .images
            )
            .onChange(of: photoItems) { _, items in
                loadPhotos(items)
            }
            .onAppear {
                guard images.isEmpty, !didAutoPresent else { return }
                didAutoPresent = true

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guard images.isEmpty else { return }

                    switch initialMode {
                    case .camera:
                        showScanner = true
                    case .photos:
                        showPhotos = true
                    }
                }
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { newValue in
                        if !newValue {
                            errorMessage = nil
                        }
                    }
                )
            ) {
                Button("好", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func labeledField(_ label: String, _ placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .padding(12)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }

        isImporting = true
        errorMessage = nil
        progressText = "正在导入图片…"

        Task { @MainActor in
            do {
                for item in items {
                    if let data = try await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        images.append(PickedImage(image: image))
                    }
                }

                photoItems = []
                isImporting = false
                progressText = ""
            } catch {
                errorMessage = "导入失败：\(error.localizedDescription)"
                photoItems = []
                isImporting = false
                progressText = ""
            }
        }
    }

    private func save() {
        isImporting = true
        errorMessage = nil
        progressText = "正在准备…"

        Task { @MainActor in
            var savedFileNames: [String] = []
            do {
                let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedChapter = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = trimmedTitle.isEmpty
                    ? (trimmedChapter.isEmpty ? "\(subject.rawValue)资料" : trimmedChapter)
                    : trimmedTitle

                let material = StudyMaterial(
                    title: finalTitle,
                    subjectRaw: subject.rawValue,
                    grade: grade,
                    chapter: chapter
                )
                modelContext.insert(material)

                for (index, picked) in images.enumerated() {
                    let image = picked.image
                    progressText = "正在识别第 \(index + 1)/\(images.count) 页"

                    let fileName = try ImageStore.save(image: image)
                    savedFileNames.append(fileName)
                    let text = await OCRService.recognize(image: image)

                    let page = MaterialPage(
                        pageIndex: index,
                        imageFileName: fileName,
                        ocrText: text,
                        correctedText: text,
                        latexText: "",
                        material: material
                    )

                    modelContext.insert(page)
                    // material 已通过 page.material 反向关系自动关联，不再手动 append 防重复
                }

                progressText = "正在保存…"
                try modelContext.save()
                dismiss()
            } catch {
                // 失败回滚：删已写图片文件 + 撤销已插入数据，防重试重复
                savedFileNames.forEach { ImageStore.delete(fileName: $0) }
                modelContext.rollback()
                errorMessage = "保存失败：\(error.localizedDescription)"
                isImporting = false
                progressText = ""
            }
        }
    }
}
// MARK: - 资料详情 / 图文对照 / 校对

func deleteMaterial(_ material: StudyMaterial, context: ModelContext) {
    for p in material.pages {
        ImageStore.delete(fileName: p.imageFileName)
    }
    context.delete(material)
    try? context.save()
}

struct MaterialThumbnail: View {
    var fileName: String
    var width: CGFloat = 56
    var height: CGFloat = 72

    var body: some View {
        Group {
            if let img = ImageStore.loadImage(fileName: fileName) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(width: width, height: height)
                    .overlay {
                        Image(systemName: "doc.text")
                            .foregroundStyle(.secondary)
                    }
            }
        }
    }
}

struct MaterialDetailView: View {
    @Bindable var material: StudyMaterial
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var showEdit = false
    @State private var showDeleteConfirm = false

    private var sortedPages: [MaterialPage] {
        material.pages.sorted { $0.pageIndex < $1.pageIndex }
    }

    var body: some View {
        ZStack {
            AuroraBackground()
                .ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 12) {
                    GlassCard(radius: 20, padding: 16, level: .regular, glow: AppTheme.subjectColor(material.subject, colorScheme)) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                SubjectBadge(subject: material.subject)
                                Spacer()
                                Text("\(sortedPages.count)页")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            Text(material.title.isEmpty ? "未命名资料" : material.title)
                                .font(.title3.bold())

                            let meta = [material.grade, material.chapter]
                                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                                .joined(separator: " · ")
                            if !meta.isEmpty {
                                Text(meta)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if sortedPages.isEmpty {
                        EmptyStateView(icon: "doc.text.magnifyingglass", title: "暂无页面", message: "这份资料还没有页面")
                    } else {
                        ForEach(Array(sortedPages.enumerated()), id: \.element.id) { i, page in
                            NavigationLink {
                                PageCompareView(material: material, initialIndex: i)
                            } label: {
                                GlassCard(radius: 14, padding: 10, level: .thin, glow: AppTheme.subjectColor(material.subject, colorScheme)) {
                                    HStack(spacing: 12) {
                                        MaterialThumbnail(fileName: page.imageFileName)

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("第\(page.pageIndex + 1)页")
                                                .font(.headline)

                                            Text(summary(for: page))
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }

                                        Spacer()

                                        Image(systemName: "chevron.right")
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(material.title.isEmpty ? "未命名资料" : material.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showEdit = true
                    } label: {
                        Label("编辑资料", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除资料", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showEdit) {
            EditMaterialView(material: material)
        }
        .confirmationDialog("删除这份资料？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                // 先退出页面再删，防 SwiftUI 重渲染已删除的 SwiftData 对象
                dismiss()
                let target = material
                let context = modelContext
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    deleteMaterial(target, context: context)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("页和图片一并删除")
        }
    }

    private func summary(for page: MaterialPage) -> String {
        let text = page.correctedText.isEmpty ? page.ocrText : page.correctedText
        return text.isEmpty ? "未识别到文字" : text
    }
}

struct PageCompareView: View {
    var material: StudyMaterial
    @State private var index: Int

    init(material: StudyMaterial, initialIndex: Int) {
        self.material = material
        _index = State(initialValue: max(0, initialIndex))
    }

    @State private var showEdit = false
    @State private var isReOCRing = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme

    private var pages: [MaterialPage] {
        material.pages.sorted { $0.pageIndex < $1.pageIndex }
    }

    private var currentPage: MaterialPage? {
        guard !pages.isEmpty else { return nil }
        let safe = min(max(index, 0), pages.count - 1)
        return pages[safe]
    }

    private var displayIndex: Int {
        min(max(index, 0), max(pages.count - 1, 0))
    }

    var body: some View {
        Group {
            if pages.isEmpty {
                EmptyStateView(icon: "doc.text.magnifyingglass", title: "暂无页面", message: "请先添加页面")
                    .background(AuroraBackground().ignoresSafeArea())
            } else {
                GeometryReader { geo in
                    let isLandscape = geo.size.width > geo.size.height

                    Group {
                        if isLandscape {
                            HStack(spacing: 12) {
                                imagePane
                                textPane
                            }
                        } else {
                            VStack(spacing: 12) {
                                imagePane
                                textPane
                            }
                        }
                    }
                    .padding(12)
                }
                .background(AuroraBackground().ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    bottomBar
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showEdit = true
                        } label: {
                            Label("校对", systemImage: "pencil.line")
                        }
                        .disabled(currentPage == nil)
                    }
                }
                .navigationTitle("第\(displayIndex + 1)页")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showEdit) {
                    if let page = currentPage {
                        EditPageView(page: page)
                    }
                }
            }
        }
        .onChange(of: index) { _, _ in
            scale = 1
            lastScale = 1
        }
        .sensoryFeedback(.selection, trigger: index)
    }

    private var imagePane: some View {
        GlassCard(radius: 18, padding: 8) {
            if let page = currentPage, let img = ImageStore.loadImage(fileName: page.imageFileName) {
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: max(geo.size.width, 1) * scale)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(lastScale * value, 1), 4)
                        }
                        .onEnded { _ in
                            lastScale = scale
                        }
                )
                .onTapGesture(count: 2) {
                    scale = 1
                    lastScale = 1
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("暂无图片")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var textPane: some View {
        GlassCard(radius: 18, padding: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("第\(displayIndex + 1)/共\(pages.count)页")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button {
                            reOCR()
                        } label: {
                            if isReOCRing {
                                ProgressView()
                            } else {
                                Label("重新OCR", systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(isReOCRing)
                    }

                    if let page = currentPage {
                        let text = page.correctedText.isEmpty ? page.ocrText : page.correctedText

                        LatexTextView(text: text, fontSize: 17)

                        if !page.latexText.isEmpty {
                            Divider()
                            Text("公式")
                                .font(.headline)
                            LatexTextView(text: page.latexText, fontSize: 17)
                        }

                        if page.correctedText.isEmpty && page.ocrText.isEmpty && page.latexText.isEmpty {
                            Text("未识别到文字，点校对手动输入")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                index = max(0, displayIndex - 1)
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 36)
            }
            .disabled(displayIndex == 0)

            Spacer()

            Menu {
                ForEach(Array(pages.enumerated()), id: \.element.id) { i, _ in
                    Button("第\(i + 1)页") {
                        index = i
                    }
                }
            } label: {
                Text("第\(displayIndex + 1)/\(pages.count)页")
                    .font(.subheadline.weight(.medium))
            }

            Spacer()

            Button {
                index = min(pages.count - 1, displayIndex + 1)
            } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 44, height: 36)
            }
            .disabled(displayIndex >= pages.count - 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
        .buttonStyle(.plain)
    }

    private func reOCR() {
        guard let page = currentPage,
              let image = ImageStore.loadImage(fileName: page.imageFileName) else {
            return
        }

        Task { @MainActor in
            isReOCRing = true
            let text = await OCRService.recognize(image: image)
            page.ocrText = text
            page.correctedText = text
            try? modelContext.save()
            isReOCRing = false
        }
    }
}

struct EditPageView: View {
    let page: MaterialPage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var corrected: String
    @State private var latex: String
    @State private var isReOCRing = false

    init(page: MaterialPage) {
        self.page = page
        _corrected = State(initialValue: page.correctedText)
        _latex = State(initialValue: page.latexText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("校对文字") {
                    TextEditor(text: $corrected)
                        .frame(minHeight: 220)
                }

                Section {
                    TextEditor(text: $latex)
                        .frame(minHeight: 90)
                        .font(.system(.body, design: .monospaced))
                } header: {
                    Text("LaTeX公式")
                } footer: {
                    Text("可写 $x^2$ 或整段公式，如 \\frac{a}{b}、\\sqrt{x}；校对文字里也能用 $...$ 混排公式")
                }

                Section {
                    Button {
                        reOCR()
                    } label: {
                        if isReOCRing {
                            ProgressView()
                        } else {
                            Label("重新OCR", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isReOCRing)

                    Button("恢复为OCR原文") {
                        corrected = page.ocrText
                    }
                }
            }
            .navigationTitle("校对第\(page.pageIndex + 1)页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        page.correctedText = corrected
                        page.latexText = latex
                        try? modelContext.save()
                        dismiss()
                    }
                }
            }
        }
    }

    private func reOCR() {
        guard let image = ImageStore.loadImage(fileName: page.imageFileName) else { return }
        Task { @MainActor in
            isReOCRing = true
            let text = await OCRService.recognize(image: image)
            page.ocrText = text
            corrected = text
            try? modelContext.save()
            isReOCRing = false
        }
    }
}

struct EditMaterialView: View {
    let material: StudyMaterial
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var title: String
    @State private var grade: String
    @State private var chapter: String
    @State private var subject: Subject

    init(material: StudyMaterial) {
        self.material = material
        _title = State(initialValue: material.title)
        _grade = State(initialValue: material.grade)
        _chapter = State(initialValue: material.chapter)
        _subject = State(initialValue: material.subject)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("标题", text: $title)
                Picker("学科", selection: $subject) {
                    ForEach(Subject.allCases, id: \.self) { subject in
                        Text(subject.rawValue).tag(subject)
                    }
                }
                TextField("年级/学期", text: $grade)
                TextField("章节", text: $chapter)
            }
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        material.title = title
                        material.grade = grade
                        material.chapter = chapter
                        material.subjectRaw = subject.rawValue
                        material.updatedAt = Date()
                        try? modelContext.save()
                        dismiss()
                    }
                }
            }
        }
    }
}
