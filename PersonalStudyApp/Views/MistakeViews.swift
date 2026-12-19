import SwiftUI
import PhotosUI
import VisionKit
import PDFKit
import UIKit

private enum MistakeEditorSheet: Identifiable {
    case scanner
    case filePicker
    case crop
    case camera

    var id: Int {
        switch self {
        case .scanner: return 0
        case .filePicker: return 1
        case .crop: return 2
        case .camera: return 3
        }
    }
}

private enum MistakeCropMath {
    static func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return .zero
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        let x = (container.width - width) / 2.0
        let y = (container.height - height) / 2.0
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

struct MistakeEditorView: View {

    private let existing: Mistake?
    private let onSaved: () -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var subject: Subject
    @State private var grade: String
    @State private var chapter: String
    @State private var tagsText: String
    @State private var questionText: String
    @State private var questionLatex: String
    @State private var myWrongAnswer: String
    @State private var correctAnswer: String
    @State private var explanationText: String
    @State private var errorReason: ErrorReason
    @State private var customErrorReason: String
    @State private var knowledgePointsText: String
    @State private var mastery: MasteryStatus
    @State private var reflection: String
    // 阶段2·内容可信：全字段可改（题型/难度/主次考点/易错点）
    @State private var questionType: String
    @State private var difficulty: Int
    @State private var primaryNodeId: String
    @State private var secondaryNodeIds: [String]
    @State private var pitfallsText: String
    @State private var showSecondaryPicker = false

    @State private var currentImage: UIImage?
    @State private var didLoadImage = false
    @State private var imageChanged = false
    @State private var imageRemoved = false
    @State private var oldImagePath: String
    @State private var cropSourceImage: UIImage?

    @State private var isOCRing = false
    @State private var lastOCRText: String?
    @State private var lastOCRResult: OCRResult?
    @State private var ocrEmptyHint = false
    @State private var photoItem: PhotosPickerItem?
    @State private var activeSheet: MistakeEditorSheet?

    @State private var isSaving = false
    // S02 幂等：草稿 id 在编辑器生命周期内固定，重复点保存/重试不生成新题
    @State private var draftMistakeId = UUID().uuidString
    @State private var hasSaved = false
    @State private var agentIntakeMistakeId: String?
    @State private var showAlert = false
    @State private var alertMessage = ""
    @State private var showDuplicateConfirm = false

    private let gradeOptions: [String] = ["", "高一上", "高一下", "高二上", "高二下", "高三上", "高三下"]

    init(existing: Mistake? = nil, defaultSubject: Subject? = nil, onSaved: @escaping () -> Void) {
        self.existing = existing
        self.onSaved = onSaved
        _subject = State(initialValue: existing?.subject ?? defaultSubject ?? .math)
        _grade = State(initialValue: existing?.grade ?? "")
        _chapter = State(initialValue: existing?.chapter ?? "")
        _tagsText = State(initialValue: (existing?.tags ?? []).joined(separator: "，"))
        _questionText = State(initialValue: existing?.questionText ?? "")
        _questionLatex = State(initialValue: existing?.questionLatex ?? "")
        _myWrongAnswer = State(initialValue: existing?.myWrongAnswer ?? "")
        _correctAnswer = State(initialValue: existing?.correctAnswer ?? "")
        _explanationText = State(initialValue: existing?.explanationText ?? "")
        _errorReason = State(initialValue: existing?.errorReason ?? .concept)
        _customErrorReason = State(initialValue: existing?.customErrorReason ?? "")
        _knowledgePointsText = State(initialValue: (existing?.knowledgePoints ?? []).joined(separator: "，"))
        _mastery = State(initialValue: existing?.mastery ?? .notMastered)
        _reflection = State(initialValue: existing?.reflection ?? "")
        _questionType = State(initialValue: existing?.questionType ?? "")
        _difficulty = State(initialValue: existing?.difficulty ?? 0)
        _primaryNodeId = State(initialValue: existing?.primaryNodeId ?? "")
        _secondaryNodeIds = State(initialValue: existing?.secondaryNodeIds ?? [])
        _pitfallsText = State(initialValue: existing?.pitfallsText ?? "")
        _oldImagePath = State(initialValue: existing?.imagePath ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                imageSection
                basicSection
                questionSection
                answerSection
                reasonSection
                classificationSection
                reflectionSection
            }
            .scrollContentBackground(.hidden)
            .background(AuroraBackground().ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle(existing == nil ? "录入错题" : "编辑错题")
            .navigationBarTitleDisplayMode(.inline)
            .tint(AppTheme.accent(scheme))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("保存") { save() }
                    }
                }
            }
            .sheet(item: $activeSheet) { sheet in
                sheetContent(sheet)
            }
            .sheet(isPresented: $showSecondaryPicker) {
                SecondaryNodePickerView(subject: subject, secondaryNodeIds: $secondaryNodeIds)
                    .environmentObject(database)
            }
            .sheet(item: Binding(
                get: { agentIntakeMistakeId.map { AgentIntakeItem(id: $0) } },
                set: { agentIntakeMistakeId = $0?.id }
            )) { item in
                AgentMistakeIntakeView(mistakeId: item.id) {
                    agentIntakeMistakeId = nil
                    dismiss()
                }
                .environmentObject(database)
            }
            .alert("提示", isPresented: $showAlert) {
                Button("好", role: .cancel) { }
            } message: {
                Text(alertMessage)
            }
            .confirmationDialog("疑似重复错题", isPresented: $showDuplicateConfirm,
                                titleVisibility: .visible) {
                Button("仍要保存") { save(allowDuplicate: true) }
                Button("取消", role: .cancel) {
                    DiagnosticLog.record(database: database, stage: "错题录入取消重复",
                                         message: "同科已有相同题干，用户取消")
                }
            } message: {
                Text("错题本里已经有一道同科、题干相同的题。重复保存会重复分析扣费，确定还要再存一份吗？")
            }
            .onAppear {
                loadStoredImageIfNeeded()
            }
            .onChange(of: photoItem) { _, newValue in
                handlePhotoItem(newValue)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var imageSection: some View {
        Section {
            if let img = currentImage {
                VStack(alignment: .leading, spacing: 10) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if isOCRing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在识别文字…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if ocrEmptyHint {
                        Text("没有识别出文字，原图已保留。可以手动输入题目，或用下方 AI 强化识别；公式和图表请以原图为准。")
                            .font(.footnote).foregroundStyle(.orange)
                    } else if let r = lastOCRResult {
                        Text(r.lowConfidenceLineCount > 0
                             ? "识别置信度约 \(Int(r.averageConfidence * 100))%，有 \(r.lowConfidenceLineCount) 行把握不大，请对照原图检查修正。"
                             : "识别置信度约 \(Int(r.averageConfidence * 100))%，可直接修改文字。")
                            .font(.footnote)
                            .foregroundStyle(r.lowConfidenceLineCount > 0 ? .orange : .secondary)
                    }
                    HStack(spacing: 10) {
                        Button("裁剪") {
                            cropSourceImage = img
                            activeSheet = .crop
                        }
                        Button("本地重新识别") {
                            runOCR(for: img, overwrite: true)
                        }
                        .disabled(isOCRing)
                        Button("移除", role: .destructive) {
                            removeImage()
                        }
                    }
                    .font(.footnote)
                    .buttonStyle(.bordered)
                    AITranscribeSection(
                        image: img,
                        // 框里还是未改动的本地识别原文时不算用户已改，可直接替换免确认
                        existingText: questionText == lastOCRText ? "" : questionText,
                        ocrText: lastOCRText,
                        onReplace: { questionText = $0 },
                        onAppend: { text in
                            questionText = questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? text
                                : questionText + "\n" + text
                        }
                    )
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 12) {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        imageEntryButton(title: "拍照", icon: "camera") {
                            activeSheet = .camera
                        }
                    }
                    if VNDocumentCameraViewController.isSupported {
                        imageEntryButton(title: "扫描", icon: "doc.viewfinder") {
                            activeSheet = .scanner
                        }
                    }
                    PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                        entryLabel(title: "相册", icon: "photo.on.rectangle")
                    }
                    .buttonStyle(.plain)
                    imageEntryButton(title: "文件", icon: "folder") {
                        activeSheet = .filePicker
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
        } header: {
            Text("题目图片")
        } footer: {
            Text("题目文字与图片至少填写一项。")
        }
    }

    @ViewBuilder
    private var basicSection: some View {
        Section("基本信息") {
            Picker("科目", selection: $subject) {
                ForEach(Subject.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            Picker("年级学期", selection: $grade) {
                ForEach(gradeOptions, id: \.self) { item in
                    Text(item.isEmpty ? "未选择" : item).tag(item)
                }
            }
            TextField("章节", text: $chapter)
            TextField("标签（逗号或空格分隔）", text: $tagsText)
        }
    }

    @ViewBuilder
    private var questionSection: some View {
        Section("题目内容") {
            TextEditor(text: $questionText)
                .frame(minHeight: 90)
            let trimmed = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                LatexTextView(text: questionText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }
        }
    }

    @ViewBuilder
    private var answerSection: some View {
        Section("答案与解析") {
            VStack(alignment: .leading, spacing: 4) {
                Text("我的答案").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $myWrongAnswer)
                    .frame(minHeight: 60)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("正确答案").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $correctAnswer)
                    .frame(minHeight: 60)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("解析").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $explanationText)
                    .frame(minHeight: 60)
            }
        }
    }

    @ViewBuilder
    private var reasonSection: some View {
        Section("错因与掌握") {
            Picker("错因", selection: $errorReason) {
                ForEach(ErrorReason.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            if errorReason == .other {
                TextField("自定义错因（选其他时填）", text: $customErrorReason)
            }
            TextField("知识点（逗号分隔）", text: $knowledgePointsText)
            Picker("掌握状态", selection: $mastery) {
                ForEach(MasteryStatus.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
        }
    }

    @ViewBuilder
    private var classificationSection: some View {
        Section("分类与核验（校正后标已纠错并记纠偏）") {
            Picker("题型", selection: $questionType) {
                Text("未定").tag("")
                ForEach(QuestionTypeOptions.all, id: \.self) { item in
                    Text(item).tag(item)
                }
            }
            Picker("难度", selection: $difficulty) {
                Text("未定").tag(0)
                ForEach(1...5, id: \.self) { value in
                    Text("\(value) 星").tag(value)
                }
            }
            PrimaryNodePicker(subject: subject, primaryNodeId: $primaryNodeId)
            Button {
                showSecondaryPicker = true
            } label: {
                HStack {
                    Text("次考点（最多3个）")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(secondaryNodeIds.isEmpty ? "未选" : "已选 \(secondaryNodeIds.count) 个")
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("易错点提示").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $pitfallsText)
                    .frame(minHeight: 50)
            }
            if let existing {
                HStack {
                    Text("核验状态")
                    Spacer()
                    VerifyBadge(status: existing.verifyStatusEnum)
                }
            }
        }
    }

    @ViewBuilder
    private var reflectionSection: some View {
        Section("反思") {
            TextEditor(text: $reflection)
                .frame(minHeight: 50)
        }
    }

    // MARK: - Sheet content

    @ViewBuilder
    private func sheetContent(_ sheet: MistakeEditorSheet) -> some View {
        switch sheet {
        case .scanner:
            DocumentScannerView(onFinish: { images in
                activeSheet = nil
                if let first = images.first {
                    setImage(first)
                }
            }, onCancel: {
                activeSheet = nil
            })
        case .camera:
            CameraPickerView(onPick: { image in
                activeSheet = nil
                setImage(image)
            }, onCancel: {
                activeSheet = nil
            })
        case .filePicker:
            DocumentPickerView(onPick: { urls in
                activeSheet = nil
                handlePickedFiles(urls)
            }, onCancel: {
                activeSheet = nil
            })
        case .crop:
            if let source = cropSourceImage {
                ImageCropView(image: source, onCrop: { cropped in
                    activeSheet = nil
                    cropSourceImage = nil
                    setImage(cropped)
                }, onCancel: {
                    activeSheet = nil
                    cropSourceImage = nil
                })
            } else {
                Color.clear
            }
        }
    }

    // MARK: - Image helpers

    private func imageEntryButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            entryLabel(title: title, icon: icon)
        }
        .buttonStyle(.plain)
    }

    private func entryLabel(title: String, icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.footnote)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func loadStoredImageIfNeeded() {
        guard !didLoadImage else { return }
        didLoadImage = true
        guard currentImage == nil, !oldImagePath.isEmpty else { return }
        currentImage = ImageStore.loadImage(fileName: oldImagePath)
    }

    private func setImage(_ image: UIImage) {
        // S02：入选即修正方向，预览/裁剪/OCR/保存看到的都是正向图
        let normalized = image.normalizedOrientation()
        currentImage = normalized
        imageChanged = true
        imageRemoved = false
        runOCR(for: normalized, overwrite: false)
    }

    private func removeImage() {
        currentImage = nil
        imageChanged = true
        imageRemoved = true
        lastOCRResult = nil
        ocrEmptyHint = false
    }

    private func handlePhotoItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task { @MainActor in
            defer { photoItem = nil }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let picked = UIImage(data: data) else {
                // S00：相册图片读不出落失败记录，不再静默返回
                DiagnosticLog.record(database: database,
                                     taskId: DiagnosticLog.newTaskId(kind: "import"),
                                     stage: "错题导入失败：相册图片无法读取",
                                     errorType: "unreadableFile",
                                     message: "所选相册图片无法载入")
                return
            }
            setImage(picked)
        }
    }

    private func handlePickedFiles(_ urls: [URL]) {
        guard let url = urls.first else { return }
        var picked: UIImage?
        if url.pathExtension.lowercased() == "pdf" {
            if let document = PDFDocument(url: url), let page = document.page(at: 0) {
                let bounds = page.bounds(for: .mediaBox)
                let width = max(bounds.width * 2.0, 1400)
                let height = max(bounds.height * 2.0, 1400)
                picked = page.thumbnail(of: CGSize(width: width, height: height), for: .mediaBox)
            }
        } else {
            picked = UIImage(contentsOfFile: url.path)
        }
        if let image = picked {
            setImage(image)
        } else {
            // S00：不可读文件落失败记录
            DiagnosticLog.record(database: database,
                                 taskId: DiagnosticLog.newTaskId(kind: "import"),
                                 stage: "错题导入失败：文件无法读取",
                                 errorType: "unreadableFile",
                                 message: "文件《\(url.lastPathComponent)》无法读取为图片或 PDF 首页")
            alertMessage = "无法读取所选文件"
            showAlert = true
        }
    }

    private func runOCR(for image: UIImage, overwrite: Bool) {
        isOCRing = true
        let ocrStartedAt = Date()
        Task { @MainActor in
            let result = await OCRService.recognizeDetailed(image: image)
            isOCRing = false
            lastOCRResult = result.isEmpty ? nil : result
            ocrEmptyHint = result.isEmpty
            DiagnosticLog.record(database: database, stage: "错题OCR",
                                 startedAt: ocrStartedAt,
                                 message: result.isEmpty
                                    ? "未识别出文字（原图保留）"
                                    : "识别出 \(result.text.count) 字，置信度 \(Int(result.averageConfidence * 100))%，低置信 \(result.lowConfidenceLineCount)/\(result.lineCount) 行")
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            lastOCRText = text
            if overwrite {
                questionText = text
            } else if questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                questionText = text
            }
        }
    }

    // MARK: - Saving

    private func save(allowDuplicate: Bool = false) {
        // S02 防抖+幂等：保存中或已保存成功（Agent 页返回后）再点不重复入库
        guard !isSaving, !hasSaved else { return }

        let trimmedQuestion = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuestion.isEmpty && currentImage == nil {
            alertMessage = "请填写题目文字或添加题目图片"
            showAlert = true
            return
        }

        // 内容哈希去重：新建错题与已有同科同题干先提示，防重复入库与重复分析扣费
        if existing == nil && !allowDuplicate
            && ContentFingerprint.duplicateMistakeExists(
                database: database, subjectRaw: subject.rawValue, questionText: trimmedQuestion) {
            DiagnosticLog.record(database: database, stage: "错题录入疑似重复",
                                 message: "同科已有相同题干，等待用户确认")
            showDuplicateConfirm = true
            return
        }

        isSaving = true

        var newImagePath = existing?.imagePath ?? ""
        var newlyWrittenImagePath: String?
        if imageRemoved {
            newImagePath = ""
        } else if imageChanged, let image = currentImage {
            do {
                // S02 原图可靠落盘：方向修正+全分辨率 0.92+fsync+回读校验
                newImagePath = try ImageStore.saveDurable(image: image, quality: 0.92)
                newlyWrittenImagePath = newImagePath
            } catch {
                isSaving = false
                alertMessage = "图片保存失败：\(chineseErrorMessage(error))"
                showAlert = true
                return
            }
        }

        var mistake = existing ?? Mistake()
        mistake.subject = subject
        mistake.subjectRaw = subject.rawValue
        mistake.grade = grade
        mistake.chapter = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        mistake.questionText = questionText
        mistake.questionLatex = questionLatex
        mistake.myWrongAnswer = myWrongAnswer
        mistake.correctAnswer = correctAnswer
        mistake.explanationText = explanationText
        mistake.errorReason = errorReason
        mistake.errorReasonRaw = errorReason.rawValue
        mistake.customErrorReason = errorReason == .other
            ? customErrorReason.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        // S07：用户亲自保存即确认错因，之后 AI 重分析不覆盖
        mistake.errorReasonState = "已确认"
        mistake.knowledgePoints = parseList(knowledgePointsText)
        mistake.mastery = mastery
        mistake.masteryRaw = mastery.rawValue
        mistake.reflection = reflection
        mistake.tagsJSON = encodeJSON(parseList(tagsText))
        mistake.imagePath = newImagePath
        mistake.questionType = questionType
        mistake.difficulty = difficulty
        mistake.primaryNodeId = primaryNodeId
        mistake.secondaryNodeIds = secondaryNodeIds.filter { $0 != primaryNodeId }
        mistake.pitfallsText = pitfallsText
        // S06：用户亲自改主考点视为确定（置信度 1、已归类）；没改保留 AI 状态/置信度
        if primaryNodeId != (existing?.primaryNodeId ?? "") {
            mistake.classifyState = primaryNodeId.isEmpty ? "待归类" : "已归类"
            mistake.classifyConfidence = primaryNodeId.isEmpty ? 0 : 1
        }
        // 阶段2：用户校正已有题 → 记纠偏 + 标已纠错；手动新录入 → 已确认
        var correctionPairs: [(field: String, old: String, new: String)] = []
        if let existing {
            correctionPairs = [
                ("科目", existing.subjectRaw, mistake.subjectRaw),
                ("知识点", existing.knowledgePoints.joined(separator: "、"), mistake.knowledgePoints.joined(separator: "、")),
                ("错因", existing.errorReasonDisplay, mistake.errorReasonDisplay),
                ("题型", existing.questionType, mistake.questionType),
                ("难度", "\(existing.difficulty)", "\(mistake.difficulty)"),
                ("主考点", existing.primaryNodeId, mistake.primaryNodeId),
                ("题干", existing.questionText, mistake.questionText),
                ("答案", existing.correctAnswer, mistake.correctAnswer),
                ("解析", existing.explanationText, mistake.explanationText)
            ].filter { $0.old != $0.new }
            if !correctionPairs.isEmpty {
                mistake.verifyStatus = VerifyStatus.corrected.rawValue
            }
        } else {
            mistake.verifyStatus = VerifyStatus.confirmed.rawValue
        }

        var dbCommitted = false
        do {
            if existing == nil {
                let now = Date()
                // S02 固定草稿 id，配合 saveMistakeIdempotent 主键去重
                mistake.id = draftMistakeId
                mistake.createdAt = now
                mistake.updatedAt = now
                // S05 新错题今天入复习计划，今天页立即可见（数据库层 enrolledForToday 同口径兜底）
                mistake.nextReviewDate = Calendar.current.startOfDay(for: now)
                mistake.lastReviewDate = nil
                mistake.intervalDays = 1
                mistake.consecutiveCorrect = 0
                mistake.wrongCount = 1
                mistake.reviewCount = 0
                let inserted = try database.saveMistakeIdempotent(mistake)
                if !inserted, let newlyWrittenImagePath {
                    // 已入库过（重试）：删本次新写的图，库里仍指向首次原图
                    ImageStore.delete(fileName: newlyWrittenImagePath)
                }
            } else {
                mistake.updatedAt = Date()
                try database.updateMistake(mistake)
            }
            dbCommitted = true

            if !oldImagePath.isEmpty && oldImagePath != newImagePath {
                ImageStore.delete(fileName: oldImagePath)
            }

            for pair in correctionPairs {
                KnowledgeTree.recordCorrection(
                    database: database, entityKind: "mistake", entityId: mistake.id,
                    field: pair.field, oldValue: pair.old, newValue: pair.new,
                    questionSummary: mistake.questionText, subjectRaw: mistake.subjectRaw)
            }
            hasSaved = true
            database.bumpDataVersion()
            DiagnosticLog.record(database: database, taskId: "mistake-\(mistake.id)",
                                 stage: existing == nil ? "错题录入完成" : "错题编辑完成",
                                 message: "\(mistake.subjectRaw)错题已保存")
            onSaved()
            if existing == nil && UserDefaults.standard.agentEnabled {
                // Agent 主动询问：当时怎么想的/卡在哪，提取手写过程后自动分析
                AgentCenter.shared.markAsking(database: database, mistakeId: mistake.id)
                agentIntakeMistakeId = mistake.id
            } else {
                dismiss()
            }
        } catch {
            // S02 回滚：仅入库未提交时删刚写的原图；已提交绝不删记录引用的图
            if !dbCommitted, let newlyWrittenImagePath {
                ImageStore.delete(fileName: newlyWrittenImagePath)
            }
            isSaving = false
            alertMessage = "保存失败：\(chineseErrorMessage(error))"
            showAlert = true
        }
    }

    // MARK: - Parsing helpers

    private func parseList(_ text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；/|\n\t ")
        let parts = text.components(separatedBy: separators)
        var result: [String] = []
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result.append(trimmed)
            }
        }
        return result
    }

    private func encodeJSON(_ items: [String]) -> String {
        guard let data = try? JSONEncoder().encode(items),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return string
    }
}

struct ImageCropView: View {

    let image: UIImage
    let onCrop: (UIImage) -> Void
    let onCancel: () -> Void

    @State private var cropRect: CGRect = .zero
    @State private var imageRect: CGRect = .zero
    @State private var didInit = false
    @State private var lastContainerSize: CGSize = .zero
    @State private var moveActive = false
    @State private var moveStartRect: CGRect = .zero
    @State private var resizeActive = false
    @State private var resizeStartRect: CGRect = .zero

    private let minCropSize: CGFloat = 60

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ZStack {
                    Color.black

                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)

                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geo.size))
                        path.addRect(cropRect)
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)

                    Rectangle()
                        .stroke(Color.white, lineWidth: 1.5)
                        .frame(width: cropRect.width, height: cropRect.height)
                        .position(x: cropRect.midX, y: cropRect.midY)
                        .allowsHitTesting(false)

                    Rectangle()
                        .fill(Color.white.opacity(0.001))
                        .frame(width: cropRect.width, height: cropRect.height)
                        .position(x: cropRect.midX, y: cropRect.midY)
                        .gesture(moveGesture)

                    ZStack {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 18, height: 18)
                        Circle()
                            .stroke(Color.black.opacity(0.25), lineWidth: 1)
                            .frame(width: 18, height: 18)
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .position(x: cropRect.maxX, y: cropRect.maxY)
                    .gesture(resizeGesture)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .onAppear {
                    updateLayout(container: geo.size)
                }
                .onChange(of: geo.size) { _, newValue in
                    updateLayout(container: newValue)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("裁剪图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用") { performCrop() }
                }
            }
        }
    }

    // MARK: - Gestures

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !moveActive {
                    moveActive = true
                    moveStartRect = cropRect
                }
                let start = moveStartRect
                guard start.width > 0, start.height > 0 else { return }
                let minX = imageRect.minX
                let minY = imageRect.minY
                let maxX = max(minX, imageRect.maxX - start.width)
                let maxY = max(minY, imageRect.maxY - start.height)
                var x = start.minX + value.translation.width
                var y = start.minY + value.translation.height
                x = min(max(x, minX), maxX)
                y = min(max(y, minY), maxY)
                cropRect = CGRect(x: x, y: y, width: start.width, height: start.height)
            }
            .onEnded { _ in
                moveActive = false
                moveStartRect = .zero
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !resizeActive {
                    resizeActive = true
                    resizeStartRect = cropRect
                }
                let start = resizeStartRect
                guard start.width > 0, start.height > 0 else { return }
                let maxWidth = max(minCropSize, imageRect.maxX - start.minX)
                let maxHeight = max(minCropSize, imageRect.maxY - start.minY)
                var width = start.width + value.translation.width
                var height = start.height + value.translation.height
                width = min(max(width, minCropSize), maxWidth)
                height = min(max(height, minCropSize), maxHeight)
                cropRect = CGRect(x: start.minX, y: start.minY, width: width, height: height)
            }
            .onEnded { _ in
                resizeActive = false
                resizeStartRect = .zero
            }
    }

    // MARK: - Layout

    private func updateLayout(container: CGSize) {
        let rect = MistakeCropMath.aspectFitRect(imageSize: image.size, in: container)
        imageRect = rect
        guard rect.width > 1, rect.height > 1 else { return }
        if !didInit || lastContainerSize != container {
            didInit = true
            lastContainerSize = container
            cropRect = rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.1)
        }
    }

    // MARK: - Crop

    private func performCrop() {
        guard imageRect.width > 1, imageRect.height > 1,
              cropRect.width > 1, cropRect.height > 1 else {
            return
        }
        let scaleX = image.size.width / imageRect.width
        let scaleY = image.size.height / imageRect.height
        var rectInImage = CGRect(
            x: (cropRect.minX - imageRect.minX) * scaleX,
            y: (cropRect.minY - imageRect.minY) * scaleY,
            width: cropRect.width * scaleX,
            height: cropRect.height * scaleY
        )
        let bounds = CGRect(origin: .zero, size: image.size)
        rectInImage = rectInImage.intersection(bounds)
        guard rectInImage.width > 1, rectInImage.height > 1 else { return }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: rectInImage.size, format: format)
        let cropped = renderer.image { _ in
            image.draw(at: CGPoint(x: -rectInImage.minX, y: -rectInImage.minY))
        }
        onCrop(cropped)
    }
}
struct MistakeDetailView: View {
    private let mistakeId: String

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var mistake: Mistake
    @State private var logs: [ReviewLog] = []
    @State private var mode: Int
    @State private var showEdit = false
    @State private var showRedo = false
    @State private var showCardEditor = false
    @State private var showSimilar = false
    @State private var showVoiceTutor = false
    @State private var showDelete = false
    @State private var zoomImage: UIImage? = nil
    @State private var errorMessage: String? = nil
    @State private var isDeleted = false
    // S04 单题 AI 标准解析
    @State private var explanationGenerating = false
    @State private var explanationStreamingText = ""
    @State private var explanationError: String? = nil
    @State private var explanationCostText: String? = nil
    @State private var showRegenerateConfirm = false
    @State private var explanationTask: Task<Void, Never>? = nil
    @State private var explanationGenerationId: UUID? = nil

    init(mistakeId: String, initialMistake: Mistake) {
        self.mistakeId = mistakeId
        _mistake = State(initialValue: initialMistake)
        _mode = State(initialValue: initialMistake.imagePath.isEmpty ? 1 : 0)
    }

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                LazyVStack(spacing: 14) {
                    if isDeleted {
                        GlassCard {
                            Text("这道错题已删除")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 24)
                        }
                    } else {
                        mistakeHeaderCard
                        mistakeQuestionCard
                        mistakeAgentCards
                        mistakeAnswerCards
                        mistakeExplanationCard
                        mistakeRedoButton
                        mistakeCardButton
                        mistakeSimilarButton
                        mistakeVoiceButton
                        mistakeLogsCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("错题详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showEdit = true
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .disabled(isDeleted)

                Menu {
                    Button(role: .destructive) {
                        showDelete = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(isDeleted)
            }
        }
        .sheet(isPresented: $showEdit) {
            MistakeEditorView(existing: mistake) {
                refresh()
            }
        }
        .sheet(isPresented: $showRedo) {
            MistakeRedoView(mistake: mistake) {
                refresh()
            }
        }
        .sheet(isPresented: $showSimilar) {
            SimilarQuestionsView(mistake: mistake)
        }
        .fullScreenCover(isPresented: $showVoiceTutor) {
            VoiceTutorView(
                questionText: mistake.questionText,
                imageData: mistake.imagePath.isEmpty ? nil : ImageStore.loadData(fileName: mistake.imagePath),
                subject: Subject(rawValue: mistake.subjectRaw),
                sourceMistakeId: mistake.id,
                database: database
            )
        }
        .sheet(isPresented: $showCardEditor) {
            KnowledgeCardEditorView(prefill: cardDraft) {
                showCardEditor = false
            }
        }
        .sheet(isPresented: Binding(get: { zoomImage != nil },
                                    set: { newValue in if !newValue { zoomImage = nil } })) {
            if let image = zoomImage {
                ZoomImageView(image: image)
            }
        }
        .confirmationDialog("确定删除这道错题吗？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                deleteCurrentMistake()
            }
            Button("取消", role: .cancel) { }
        }
        .confirmationDialog("已经有解析了，重新生成会覆盖现在的解析（包括你手动改过的内容），确定吗？",
                            isPresented: $showRegenerateConfirm, titleVisibility: .visible) {
            Button("覆盖并重新生成", role: .destructive) {
                startExplanationGeneration(useCache: false)
            }
            Button("取消", role: .cancel) { }
        }
        .alert("出错了", isPresented: Binding(get: { errorMessage != nil },
                                             set: { newValue in if !newValue { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            refresh()
        }
        .onChange(of: database.dataVersion) { _, _ in
            refresh()
        }
        .onDisappear {
            explanationTask?.cancel()
        }
    }

    // MARK: - Cards

    private var mistakeHeaderCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SubjectBadge(subject: mistake.subject)
                    MasteryBadge(status: mistake.mastery, subject: mistake.subject)
                    VerifyBadge(status: mistake.verifyStatusEnum)
                    Spacer()
                }
                HStack(spacing: 6) {
                    Text(mistake.errorReasonDisplay)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if mistake.errorReasonState == "待确认" {
                        Text("错因待确认")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                            .foregroundStyle(.orange)
                    }
                    if mistake.variantState == "未验证" {
                        Text("变式未验证·待审核")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange.opacity(0.16)))
                            .foregroundStyle(.orange)
                    }
                }
                // 阶段2：题型/难度/考点路径/来源/日期齐全
                Text(mistakeClassifyLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(KnowledgeTree.pathText(database: database, nodeId: mistake.primaryNodeId))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !mistake.secondaryNodeIds.isEmpty {
                    Text("次考点：" + mistake.secondaryNodeIds.map {
                        KnowledgeTree.node(database: database, id: $0)?.name ?? $0
                    }.joined(separator: "、"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(mistakeSourceLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !mistake.parentMistakeId.isEmpty {
                    Text(parentLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !correctionHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("修改历史（纠正会反哺下次分类）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(correctionHistory.prefix(5)) { record in
                            Text("\(record.field)：「\(record.oldValue)」→「\(record.newValue)」")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                if !mistake.pitfallsText.isEmpty {
                    Text("易错点：\(mistake.pitfallsText)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    if mistake.verifyStatusEnum == .pending {
                        Button {
                            ContentTrustActions.confirmMistake(database: database, mistakeId: mistake.id)
                            refresh()
                        } label: {
                            Label("确认解析无误", systemImage: "checkmark.seal")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button {
                        showEdit = true
                    } label: {
                        Label("一键校正", systemImage: "pencil.and.list.clipboard")
                    }
                    .buttonStyle(.bordered)
                }
                .font(.caption)
                if !mistake.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(mistake.tags, id: \.self) { tag in
                                Text(tag)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            }
                        }
                    }
                }
                Text(mistakeNextReviewText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(mistakeStatsText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mistakeQuestionCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                if !mistake.imagePath.isEmpty {
                    Picker("", selection: $mode) {
                        Text("原图").tag(0)
                        Text("干净版").tag(1)
                    }
                    .pickerStyle(.segmented)
                }

                if mode == 0, let image = ImageStore.loadImage(fileName: mistake.imagePath) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onTapGesture {
                            zoomImage = image
                        }
                } else {
                    if mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("暂无题目内容")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        LatexTextView(text: mistake.questionText)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var mistakeAnswerCards: some View {
        if !mistake.correctAnswer.isEmpty {
            mistakeInfoCard(title: "正确答案") {
                LatexTextView(text: mistake.correctAnswer)
            }
        }
        if !mistake.myWrongAnswer.isEmpty {
            mistakeInfoCard(title: "我的答案") {
                Text(mistake.myWrongAnswer)
                    .font(.body)
            }
        }
        if !mistake.explanationText.isEmpty {
            mistakeInfoCard(title: "解析") {
                LatexTextView(text: mistake.explanationText)
            }
        }
        if !mistake.reflection.isEmpty {
            mistakeInfoCard(title: "反思") {
                Text(mistake.reflection)
                    .font(.body)
            }
        }
    }

    private func mistakeInfoCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var cardDraft: KnowledgeCard {
        var backParts: [String] = []
        if !mistake.correctAnswer.isEmpty {
            backParts.append("正确答案：\(mistake.correctAnswer)")
        }
        if !mistake.explanationText.isEmpty {
            backParts.append(mistake.explanationText)
        }
        if !mistake.reflection.isEmpty {
            backParts.append("反思：\(mistake.reflection)")
        }
        let title = mistake.knowledgePoints.first
            ?? (mistake.chapter.isEmpty ? String(mistake.questionText.prefix(30)) : mistake.chapter)
        var card = KnowledgeCard(
            subjectRaw: mistake.subjectRaw,
            title: title.isEmpty ? "知识卡" : title,
            front: mistake.questionText,
            back: backParts.joined(separator: "\n\n")
        )
        card.knowledgePoints = mistake.knowledgePoints
        card.sourceMaterialId = mistake.sourceMaterialId
        card.sourcePageId = mistake.sourcePageId
        card.sourceMistakeId = mistake.id
        return card
    }

    private var mistakeCardButton: some View {
        Button {
            showCardEditor = true
        } label: {
            Label("生成知识卡", systemImage: "rectangle.stack.badge.plus")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent(colorScheme))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme).opacity(0.12))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var mistakeSimilarButton: some View {
        Button {
            showSimilar = true
        } label: {
            Label("举一反三 · 生成同类题", systemImage: "wand.and.stars")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent(colorScheme))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme).opacity(0.12))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var mistakeVoiceButton: some View {
        Button {
            showVoiceTutor = true
        } label: {
            Label("语音讲题 · 像打电话一样讲", systemImage: "phone.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var mistakeRedoButton: some View {
        Button {
            showRedo = true
        } label: {
            Text("开始重做")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    @ViewBuilder
    private var mistakeLogsCard: some View {
        if !logs.isEmpty {
            GlassCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("复习记录")
                        .font(.subheadline.weight(.semibold))
                    ForEach(logs) { log in
                        HStack(spacing: 8) {
                            Text(mistakeFormatDateTime(log.reviewedAt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(log.result.rawValue)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(mistakeResultColor(log.result))
                            Spacer()
                            Text("\(log.timeSeconds)秒")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Helpers

    private var mistakeNextReviewText: String {
        if mistake.mastery == MasteryStatus.mastered {
            return "已掌握 · \(mistakeFormatMonthDay(mistake.nextReviewDate))巩固"
        }
        return "下次复习 \(mistakeFormatMonthDay(mistake.nextReviewDate))"
    }

    private var mistakeClassifyLine: String {
        var parts: [String] = []
        if !mistake.questionType.isEmpty { parts.append(mistake.questionType) }
        if mistake.difficulty > 0 { parts.append("难度 \(mistake.difficulty) 星") }
        if !mistake.chapter.isEmpty { parts.append(mistake.chapter) }
        if !mistake.knowledgePoints.isEmpty {
            parts.append(mistake.knowledgePoints.joined(separator: "、"))
        }
        // S06 分类状态与置信度可见，未确定提示用户校正
        if mistake.classifyState == "未确定" {
            parts.append("分类未确定")
        } else if mistake.classifyState == "待归类" {
            parts.append("待归类")
        }
        if mistake.classifyConfidence > 0 {
            parts.append("分类把握 \(Int((mistake.classifyConfidence * 100).rounded()))%")
        }
        return parts.isEmpty ? "题型/难度未定" : parts.joined(separator: " · ")
    }

    private var parentLine: String {
        if let parent = database.fetchMistake(id: mistake.parentMistakeId) {
            let summary = parent.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
            return "变式题 · 母题：" + (summary.isEmpty ? "（原题为图片）" : String(summary.prefix(40)))
        }
        return "变式题 · 母题已关联（母题可能已删除）"
    }

    private var correctionHistory: [CorrectionRecord] {
        KnowledgeTree.corrections(database: database, entityKind: "mistake", entityId: mistake.id)
    }

    private var mistakeSourceLine: String {
        var source = "来源：手动录入"
        if mistake.sourceMaterialId != nil {
            source = "来源：资料/试卷"
        } else if mistake.tags.contains("试卷切题") {
            source = "来源：试卷切题"
        }
        var line = source + " · 录入 " + mistakeFormatDateTime(mistake.createdAt)
        if let analyzed = mistake.agentAnalyzedAt {
            line += " · AI 分析 " + mistakeFormatDateTime(analyzed)
        }
        if let last = mistake.lastReviewDate {
            line += " · 上次复习 " + mistakeFormatDateTime(last)
        }
        return line
    }

    private var mistakeStatsText: String {
        "错\(mistake.wrongCount)次·复习\(mistake.reviewCount)次·连续做对\(mistake.consecutiveCorrect)次"
    }

    private func mistakeResultColor(_ result: ReviewResult) -> Color {
        switch result {
        case .independent:
            return .green
        case .hinted:
            return .orange
        case .wrong:
            return .red
        }
    }

    private func mistakeFormatMonthDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private func mistakeFormatDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private func refresh() {
        guard let updated = database.fetchMistake(id: mistakeId) else {
            isDeleted = true
            logs = []
            return
        }
        isDeleted = false
        mistake = updated
        logs = database.fetchReviewLogs(mistakeId: mistakeId)
        if updated.imagePath.isEmpty {
            mode = 1
        }
    }

    private func deleteCurrentMistake() {
        do {
            let files = try database.deleteMistake(id: mistakeId)
            for file in files where !file.isEmpty {
                ImageStore.delete(fileName: file)
            }
            if !mistake.imagePath.isEmpty {
                ImageStore.delete(fileName: mistake.imagePath)
            }
            if !mistake.cleanImagePath.isEmpty {
                ImageStore.delete(fileName: mistake.cleanImagePath)
            }
            database.bumpDataVersion()
            dismiss()
        } catch {
            errorMessage = chineseErrorMessage(error)
        }
    }
}

struct MistakeRedoView: View {
    private let mistake: Mistake
    private let embedded: Bool
    private let finishTitle: String
    private let onAssessed: ((ReviewResult, Mistake) -> Void)?
    private let onFinished: () -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var revealed = false
    @State private var submitted = false
    @State private var resultMistake: Mistake? = nil
    @State private var startDate = Date()
    @State private var elapsed = 0
    @State private var submitting = false
    @State private var mode: Int
    @State private var errorMessage: String? = nil
    @State private var showError = false
    // S05 本次评分幂等 token：连点/重试只落库一次（数据库层按 token 去重）
    @State private var reviewToken = UUID().uuidString

    init(mistake: Mistake,
         embedded: Bool = false,
         finishTitle: String = "完成",
         onAssessed: ((ReviewResult, Mistake) -> Void)? = nil,
         onFinished: @escaping () -> Void) {
        self.mistake = mistake
        self.embedded = embedded
        self.finishTitle = finishTitle
        self.onAssessed = onAssessed
        self.onFinished = onFinished
        _mode = State(initialValue: mistake.imagePath.isEmpty ? 1 : 0)
    }

    var body: some View {
        if embedded {
            redoContent
                .alert("出错了", isPresented: $showError) {
                    Button("好", role: .cancel) { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? "")
                }
        } else {
            NavigationStack {
                redoContent
                    .navigationTitle("重做")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            if !submitted {
                                Button("取消") {
                                    dismiss()
                                }
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            TimelineView(.periodic(from: Date(), by: 1)) { context in
                                Text("\(mistakeDisplaySeconds(at: context.date))秒")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .alert("出错了", isPresented: $showError) {
                        Button("好", role: .cancel) { errorMessage = nil }
                    } message: {
                        Text(errorMessage ?? "")
                    }
            }
        }
    }

    private var redoContent: some View {
            ScrollView {
                VStack(spacing: 16) {
                    if embedded {
                        HStack {
                            Spacer()
                            TimelineView(.periodic(from: Date(), by: 1)) { context in
                                Label("\(mistakeDisplaySeconds(at: context.date))秒", systemImage: "timer")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    mistakeRedoQuestionCard

                    if !revealed {
                        mistakeRevealButton
                    } else {
                        mistakeRedoAnswerCard
                        if !submitted {
                            mistakeAssessmentRow
                        }
                    }

                    if submitted {
                        mistakeFeedbackCard
                        mistakeFinishButton
                    }
                }
                .padding(16)
            }
            .background(AuroraBackground())
    }

    // MARK: - Cards

    private var mistakeRedoQuestionCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                if !mistake.imagePath.isEmpty {
                    Picker("", selection: $mode) {
                        Text("原图").tag(0)
                        Text("干净版").tag(1)
                    }
                    .pickerStyle(.segmented)
                }

                if mode == 0, let image = ImageStore.loadImage(fileName: mistake.imagePath) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    if mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("暂无题目内容")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        LatexTextView(text: mistake.questionText)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mistakeRevealButton: some View {
        Button {
            revealed = true
        } label: {
            Text("看答案")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var mistakeRedoAnswerCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("正确答案")
                    .font(.subheadline.weight(.semibold))
                if mistake.correctAnswer.isEmpty {
                    Text("未填写")
                        .font(.body)
                        .foregroundStyle(.secondary)
                } else {
                    LatexTextView(text: mistake.correctAnswer)
                }

                Text("解析")
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 4)
                if mistake.explanationText.isEmpty {
                    Text("未填写")
                        .font(.body)
                        .foregroundStyle(.secondary)
                } else {
                    LatexTextView(text: mistake.explanationText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mistakeAssessmentRow: some View {
        let previews = FSRSScheduler.previewLabels(for: mistake.fsrsState)
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                mistakeAssessmentButton("会", preview: previews[.independent], color: .green) {
                    submitReview(.independent)
                }
                mistakeAssessmentButton("模糊", preview: previews[.hinted], color: .orange) {
                    submitReview(.hinted)
                }
                mistakeAssessmentButton("不会", preview: previews[.wrong], color: .red) {
                    submitReview(.wrong)
                }
            }
            Text("会 = 独立做对，模糊 = 提示后做对，不会 = 做错。按钮下方是下次复习时间，难题排得密、易题拉得长。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func mistakeAssessmentButton(_ title: String, preview: String?, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let preview {
                    Text(preview)
                        .font(.caption2)
                        .opacity(0.85)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(color)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(submitting || submitted)
    }

    private var mistakeFeedbackCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(mistakeFeedbackTitle)
                    .font(.headline)
                if let updated = resultMistake {
                    Text("下次复习 \(mistakeFormatMonthDay(updated.nextReviewDate))（\(FSRSScheduler.intervalLabel(days: updated.intervalDays))）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let hint = FSRSScheduler.difficultyHint(difficulty: updated.fsrsDifficulty) {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mistakeFeedbackTitle: String {
        guard let updated = resultMistake else { return "已完成" }
        if updated.mastery == MasteryStatus.mastered {
            return "已掌握，间隔会拉长巩固"
        }
        return "已排好下次复习"
    }

    private var mistakeFinishButton: some View {
        Button {
            if !embedded {
                dismiss()
            }
            onFinished()
        } label: {
            Text(finishTitle)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: - Helpers

    private func mistakeDisplaySeconds(at date: Date) -> Int {
        if submitted {
            return elapsed
        }
        let seconds = Int(date.timeIntervalSince(startDate))
        return max(0, seconds)
    }

    private func mistakeFormatMonthDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private func submitReview(_ result: ReviewResult) {
        guard !submitted, !submitting else { return }
        let seconds = max(0, Int(Date().timeIntervalSince(startDate)))
        elapsed = seconds
        submitting = true
        do {
            let updated = try database.applyReview(mistakeId: mistake.id, result: result, timeSeconds: seconds, reviewToken: reviewToken)
            resultMistake = updated
            submitted = true
            database.bumpDataVersion()
            onAssessed?(result, updated)
        } catch {
            errorMessage = chineseErrorMessage(error)
            showError = true
        }
        submitting = false
    }
}
private struct AgentIntakeItem: Identifiable { let id: String }

extension MistakeDetailView {
    @ViewBuilder
    var mistakeAgentCards: some View {
        if !mistake.myProcessText.isEmpty {
            mistakeInfoCard(title: "我当时的过程（Agent 提取）") {
                Text(mistake.myProcessText).font(.body)
            }
        }
        if !mistake.solutionMethodsText.isEmpty {
            mistakeInfoCard(title: "多解法") {
                LatexTextView(text: mistake.solutionMethodsText)
            }
        }
        if !mistake.agentSourceRefs.isEmpty {
            mistakeInfoCard(title: "去你的资料里看这一页") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(mistake.agentSourceRefs) { ref in
                        NavigationLink {
                            MaterialDetailView(
                                materialId: ref.materialId,
                                initialMaterial: Material(id: ref.materialId, title: ref.materialTitle),
                                initialPageIndex: ref.pageIndex
                            )
                        } label: {
                            HStack {
                                Image(systemName: "book.pages")
                                Text("《\(ref.materialTitle)》第 \(ref.pageIndex + 1) 页\(ref.knowledgePoint.isEmpty ? "" : " · \(ref.knowledgePoint)")")
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Text("Agent 已结合这一页给你讲，点开看原页对照。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if mistake.agentAnalyzedAt == nil && UserDefaults.standard.agentEnabled {
            Button {
                AgentCenter.shared.markAsking(database: database, mistakeId: mistake.id)
                AgentCenter.shared.enqueueMistakeAnalysis(database: database, mistakeId: mistake.id, userNote: "")
            } label: {
                Label("让 Agent 分析这道题（错因+多解法+定位资料页）", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PressableButtonStyle())
        }
    }
}

// MARK: - S04 单题 AI 标准解析（批次3）
// 详情页直接生成【标准答案】【解题步骤】【易错点】三段解析：
// 流式展示、可取消、完成后持久化并标待核验、失败保留旧解析可重试、显示本次费用。
// 已有解析时重新生成必须先确认覆盖，手动编辑过的内容不被静默覆盖。
extension MistakeDetailView {
    private var hasExplanation: Bool {
        !mistake.explanationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    var mistakeExplanationCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("AI 标准解析", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if hasExplanation && mistake.verifyStatusEnum == .pending {
                        Text("AI生成 · 待核验")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                }

                if explanationGenerating {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在生成解析…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !explanationStreamingText.isEmpty {
                        LatexTextView(text: explanationStreamingText)
                    }
                    Button(role: .destructive) {
                        explanationTask?.cancel()
                    } label: {
                        Label("取消生成", systemImage: "xmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                } else {
                    if let explanationError {
                        Text(explanationError)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Button {
                            startExplanationGeneration(useCache: false)
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let explanationCostText {
                        Text(explanationCostText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        if hasExplanation {
                            showRegenerateConfirm = true
                        } else {
                            startExplanationGeneration(useCache: true)
                        }
                    } label: {
                        Label(hasExplanation ? "重新生成解析" : "AI 生成标准解析",
                              systemImage: "wand.and.stars")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent(colorScheme))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(AppTheme.accent(colorScheme).opacity(0.12))
                            )
                    }
                    .buttonStyle(PressableButtonStyle())
                    Text(hasExplanation
                         ? "解析已保存在这道题里，重新打开不用再生成。"
                         : "生成后会保存到这道题，重新打开不用再花钱生成。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func startExplanationGeneration(useCache: Bool) {
        guard !explanationGenerating else { return }
        let config = AIConfig.load()
        let questionText: String
        let imageData: Data?
        switch StandardExplanationService.preflight(mistake: mistake, config: config) {
        case .noContent:
            explanationError = "这道题还没有题目文字也没有原图，先点右上角编辑补上题目，再生成解析"
            explanationCostText = nil
            return
        case .notConfigured:
            explanationError = "还没填 AI 密钥，先去设置里填好 API Key 再生成解析"
            explanationCostText = nil
            return
        case .ready(let text, let data):
            questionText = text
            imageData = data
        }

        explanationGenerating = true
        explanationStreamingText = ""
        explanationError = nil
        explanationCostText = nil

        let generationId = UUID()
        explanationGenerationId = generationId
        let expectedExplanation = mistake.explanationText
        let taskId = "mistake-\(mistakeId)"
        let startedAt = Date()
        let db = database
        let mid = mistakeId
        let subjectRaw = mistake.subjectRaw
        DiagnosticLog.record(database: db, taskId: taskId,
                             stage: "开始生成标准解析",
                             model: config.model,
                             message: "单题标准解析开始（科目 \(subjectRaw)，\(imageData == nil ? "纯文本" : "带原图")）")

        explanationTask = Task { @MainActor in
            var accumulated = ""
            var finalUsage: AIUsageInfo? = nil
            var finalCached = false
            var finished = false
            do {
                let payload = StandardExplanationService.attachImage(
                    StandardExplanationService.messages(subjectRaw: subjectRaw,
                                                        questionText: questionText,
                                                        hasImage: imageData != nil),
                    imageData: imageData)
                let stream = AIService.streamChat(
                    config: config,
                    messages: payload,
                    purpose: StandardExplanationService.purpose,
                    contextId: "mistake:\(mid)",
                    useCache: useCache,
                    database: db,
                    maxTokens: 4000)
                for try await event in stream {
                    if Task.isCancelled { break }
                    switch event {
                    case .delta(let chunk):
                        accumulated += chunk
                        explanationStreamingText = accumulated
                    case .finished(let usage, let cached):
                        finalUsage = usage
                        finalCached = cached
                        finished = true
                    }
                }

                if Task.isCancelled {
                    explanationStreamingText = ""
                    explanationError = "已取消生成，原题和旧解析都没动"
                    DiagnosticLog.record(database: db, taskId: taskId,
                                         stage: "标准解析已取消",
                                         startedAt: startedAt,
                                         model: config.model)
                } else if !finished
                            || accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // 流断了或空响应：按空响应失败处理，旧解析保留，可重试
                    throw AIError.emptyResponse
                } else {
                    let result = try StandardExplanationService.persist(
                        database: db, mistakeId: mid, generatedText: accumulated,
                        expectedExplanation: expectedExplanation)
                    explanationStreamingText = ""
                    switch result {
                    case .deleted:
                        explanationError = "这道题已经被删了，解析没保存"
                    case .conflict:
                        explanationError = "生成期间解析被改过，这次没有覆盖你的修改。确认要用 AI 解析的话，点重新生成再来一次"
                    case .saved:
                        explanationCostText = StandardExplanationService.costText(
                            usage: finalUsage, cached: finalCached,
                            fallbackModel: config.model)
                        refresh()
                    }
                    DiagnosticLog.record(database: db, taskId: taskId,
                                         stage: "标准解析完成",
                                         startedAt: startedAt,
                                         model: finalUsage?.modelName ?? config.model,
                                         message: explanationCostText ?? "解析已保存")
                }
            } catch {
                explanationStreamingText = ""
                if Task.isCancelled || error is CancellationError {
                    explanationError = "已取消生成，原题和旧解析都没动"
                    DiagnosticLog.record(database: db, taskId: taskId,
                                         stage: "标准解析已取消",
                                         startedAt: startedAt,
                                         model: config.model)
                } else {
                    explanationError = StandardExplanationService.chineseFailureMessage(error)
                    DiagnosticLog.record(database: db, taskId: taskId,
                                         stage: "标准解析失败",
                                         startedAt: startedAt,
                                         model: config.model,
                                         error: error,
                                         message: explanationError ?? "")
                }
            }
            // 只清自己的状态，防旧任务尾部覆盖新一轮生成
            if explanationGenerationId == generationId {
                explanationGenerating = false
                explanationTask = nil
                explanationGenerationId = nil
            }
        }
    }
}
