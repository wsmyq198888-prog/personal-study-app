import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme

    @Query private var materials: [StudyMaterial]
    @Query private var mistakes: [Mistake]
    @Query private var usageLogs: [AIUsageLog]

    @AppStorage(AISettingsKeys.baseURL) private var baseURL: String = ""
    @AppStorage(AISettingsKeys.modelName) private var modelName: String = ""

    @State private var apiKey: String = ""
    @State private var keySaved: Bool = false

    @State private var exportDocument: BackupDocument?
    @State private var isExporting: Bool = false
    @State private var isImporting: Bool = false

    @State private var pendingImportURL: URL?
    @State private var showImportConfirmation: Bool = false

    @State private var showResultAlert: Bool = false
    @State private var resultSuccess: Bool = true
    @State private var resultMessage: String = ""

    private var currentMonthAICount: Int {
        let interval = Calendar.current.dateInterval(of: .month, for: Date())
        return usageLogs.filter { log in
            interval?.contains(log.usedAt) ?? false
        }.count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                Form {
                    Section("数据概览") {
                        LabeledContent {
                            Text("\(materials.count)")
                                .monospacedDigit()
                        } label: {
                            settingsLabel("资料数", icon: "books.vertical.fill", color: AppTheme.accent(colorScheme))
                        }

                        LabeledContent {
                            Text("\(mistakes.count)")
                                .monospacedDigit()
                        } label: {
                            settingsLabel("错题数", icon: "checklist", color: .orange)
                        }

                        LabeledContent {
                            Text("\(currentMonthAICount)")
                                .monospacedDigit()
                        } label: {
                            settingsLabel("本月 AI 调用", icon: "sparkles", color: .purple)
                        }
                    }

                    Section("备份与恢复") {
                        Button {
                            exportBackup()
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("square.and.arrow.up", color: .green)
                                Text("导出备份")
                                Spacer()
                            }
                        }
                        .buttonStyle(PressableButtonStyle())

                        Button {
                            isImporting = true
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("square.and.arrow.down", color: AppTheme.accent(colorScheme))
                                Text("导入备份")
                                Spacer()
                            }
                        }
                        .buttonStyle(PressableButtonStyle())

                        Text("自签重装前先导出备份，装好后导入即可恢复。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Section("AI 设置") {
                        TextField("接口地址", text: $baseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)

                        TextField("模型名", text: $modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        SecureField("API 密钥", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button {
                            let success = KeychainHelper.save(apiKey, for: AISettingsKeys.apiKey)
                            keySaved = success
                            if !success {
                                showResult(success: false, message: "密钥保存失败。")
                            }
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("key.fill", color: .orange)
                                Text("保存密钥")
                                Spacer()
                                if keySaved {
                                    Text("已保存")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(PressableButtonStyle())

                        Text("密钥只存手机钥匙串。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Section("关于") {
                        HStack(spacing: 12) {
                            settingsIcon("info.circle.fill", color: .gray)
                            Text("版本")
                            Spacer()
                            Text("0.1.1")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.large)
                .tint(AppTheme.accent(colorScheme))
                .onAppear {
                    if let savedKey = KeychainHelper.read(for: AISettingsKeys.apiKey) {
                        apiKey = savedKey
                        keySaved = !savedKey.isEmpty
                    }
                }
                .fileExporter(
                    isPresented: $isExporting,
                    document: exportDocument,
                    contentType: .json,
                    defaultFilename: BackupService.suggestedFileName()
                ) { result in
                    handleExportResult(result)
                }
                .fileImporter(
                    isPresented: $isImporting,
                    allowedContentTypes: [.json]
                ) { result in
                    handleImportResult(result)
                }
                .confirmationDialog(
                    "导入会覆盖当前全部数据，确定吗？",
                    isPresented: $showImportConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("导入", role: .destructive) {
                        performImport()
                    }
                    Button("取消", role: .cancel) {
                        pendingImportURL = nil
                    }
                } message: {
                    Text("此操作不可撤销，建议先导出备份。")
                }
                .alert(
                    resultSuccess ? "操作成功" : "操作失败",
                    isPresented: $showResultAlert
                ) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(resultMessage)
                }
            }
        }
    }

    // MARK: - 视觉微调（系统设置风图标色块）
    private func settingsIcon(_ name: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(color.gradient)
            .frame(width: 29, height: 29)
            .overlay {
                Image(systemName: name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }

    private func settingsLabel(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            settingsIcon(icon, color: color)
            Text(title)
        }
    }

    private func exportBackup() {
        do {
            let data = try BackupService.exportData(context: context)
            exportDocument = BackupDocument(data: data)
            isExporting = true
        } catch {
            showResult(success: false, message: error.localizedDescription)
        }
    }

    private func handleExportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success:
            showResult(success: true, message: "备份已导出。")
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled {
                return
            }
            showResult(success: false, message: error.localizedDescription)
        }
    }

    private func handleImportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            pendingImportURL = url
            showImportConfirmation = true
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled {
                return
            }
            showResult(success: false, message: error.localizedDescription)
        }
    }

    private func performImport() {
        guard let url = pendingImportURL else { return }

        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: url)
            try BackupService.importData(data, context: context)
            pendingImportURL = nil
            showResult(success: true, message: "数据已成功导入。")
        } catch {
            pendingImportURL = nil
            showResult(success: false, message: error.localizedDescription)
        }
    }

    private func showResult(success: Bool, message: String) {
        resultSuccess = success
        resultMessage = message
        showResultAlert = true
    }
}
