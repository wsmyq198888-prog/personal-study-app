import SwiftUI
import UIKit

struct CameraPickerView: UIViewControllerRepresentable {
    var onPick: (UIImage) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.allowsEditing = false
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        var parent: CameraPickerView

        init(_ parent: CameraPickerView) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onPick(image)
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}

struct MaterialPickerSheet: View {
    var onPick: (Material) -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText = ""
    @State private var materials: [Material] = []
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } else if materials.isEmpty {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "tray")
                                .font(.system(size: 38, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("暂无资料")
                                .font(.headline)
                            Text("请先去资料页导入资料")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(materials, id: \.id) { material in
                        Button {
                            onPick(material)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(subjectColor(material.subject))
                                    .frame(width: 10, height: 10)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(material.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)

                                    let detail = detailText(for: material)
                                    if !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background {
                AuroraBackground()
                    .ignoresSafeArea()
            }
            .navigationTitle("选择资料")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索资料")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadMaterials()
            }
            .onChange(of: searchText) { _, _ in
                loadMaterials()
            }
        }
    }

    private func loadMaterials() {
        isLoading = true
        materials = database.fetchMaterials(subject: nil, searchText: searchText)
        isLoading = false
    }

    private func detailText(for material: Material) -> String {
        [material.grade, material.chapter]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func subjectColor(_ subject: Subject) -> Color {
        switch subject.rawValue {
        case "语文":
            return .red
        case "数学":
            return .blue
        case "英语":
            return .purple
        case "物理":
            return .orange
        case "化学":
            return .green
        case "生物":
            return .teal
        default:
            return AppTheme.accent(colorScheme)
        }
    }
}

struct SaveMistakeSheet: View {
    var subject: Subject
    var questionText: String
    var explanation: String
    var image: UIImage?
    var sourceMaterialId: String?
    var onSaved: () -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSubject: Subject
    @State private var selectedReason: ErrorReason = {
        ErrorReason.allCases.first(where: { $0.rawValue == "方法缺失" }) ?? ErrorReason.allCases[0]
    }()
    @State private var draftQuestionText: String
    @State private var draftExplanation: String
    @State private var correctAnswer = ""
    @State private var alertMessage = ""
    @State private var showingAlert = false

    init(
        subject: Subject,
        questionText: String,
        explanation: String,
        image: UIImage?,
        sourceMaterialId: String?,
        onSaved: @escaping () -> Void
    ) {
        self.subject = subject
        self.questionText = questionText
        self.explanation = explanation
        self.image = image
        self.sourceMaterialId = sourceMaterialId
        self.onSaved = onSaved

        _selectedSubject = State(initialValue: subject)
        _draftQuestionText = State(initialValue: questionText)
        _draftExplanation = State(initialValue: explanation)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    Picker("科目", selection: $selectedSubject) {
                        ForEach(Subject.allCases, id: \.rawValue) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }

                    Picker("错因", selection: $selectedReason) {
                        ForEach(ErrorReason.allCases, id: \.rawValue) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                }

                Section("题目文字") {
                    TextEditor(text: $draftQuestionText)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                }

                Section("AI 解析") {
                    TextEditor(text: $draftExplanation)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                }

                Section("正确答案") {
                    TextField("可选", text: $correctAnswer)
                }

                if let image = image {
                    Section("图片预览") {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background {
                AuroraBackground()
                    .ignoresSafeArea()
            }
            .navigationTitle("保存错题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .disabled(isSaveDisabled)
                }
            }
            .alert("提示", isPresented: $showingAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }

    private var isSaveDisabled: Bool {
        draftQuestionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && image == nil
    }

    private func save() {
        let trimmedQuestion = draftQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty || image != nil else {
            return
        }

        do {
            var mistake = Mistake()
            mistake.subjectRaw = selectedSubject.rawValue
            mistake.errorReasonRaw = selectedReason.rawValue
            mistake.questionText = trimmedQuestion
            mistake.explanationText = draftExplanation
            mistake.correctAnswer = correctAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            mistake.sourceMaterialId = sourceMaterialId
            mistake.intervalDays = 1
            mistake.nextReviewDate = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
            mistake.masteryRaw = "未掌握"
            // 阶段2：AI 解析存错题默认待核验，考点本地匹配
            mistake.verifyStatus = VerifyStatus.pending.rawValue
            let askMatch = KnowledgeTree.localMatch(
                database: database, subject: selectedSubject, text: trimmedQuestion)
            mistake.primaryNodeId = askMatch.primary
            mistake.secondaryNodeIds = askMatch.secondary
            mistake.classifyState = askMatch.primary.isEmpty ? "待归类" : "已归类"

            if let image = image {
                mistake.imagePath = try ImageStore.save(image: image)
            }

            try database.saveMistake(mistake)
            database.bumpDataVersion()
            onSaved()
            dismiss()
        } catch {
            alertMessage = "保存失败，请稍后重试。"
            showingAlert = true
        }
    }
}