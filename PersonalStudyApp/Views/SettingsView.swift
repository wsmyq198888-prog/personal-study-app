import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(AISettingsKeys.baseURL) private var baseURL = AIService.defaultBaseURL
    @AppStorage(AISettingsKeys.modelName) private var modelName = "gemini-3.5-flash"
    @AppStorage(AISettingsKeys.lightModelName) private var lightModelName = ""
    @AppStorage(AISettingsKeys.streaming) private var streamingEnabled = true
    @AppStorage(AISettingsKeys.autoRouting) private var autoRoutingEnabled = true
    @AppStorage(AISettingsKeys.monthlyBudgetCredits) private var monthlyBudgetCredits = 0
    @AppStorage(AISettingsKeys.voiceModelName) private var voiceModelName = ""
    @AppStorage(AISettingsKeys.voiceRate) private var voiceRate = 0.48
    @AppStorage(AISettingsKeys.voiceIdentifier) private var voiceIdentifier = ""
    @AppStorage(AISettingsKeys.voicePitch) private var voicePitch = 1.0
    @AppStorage(AISettingsKeys.voicePresetId) private var voicePresetId = ""
    @State private var previewSynthesizer = AVSpeechSynthesizer()
    @AppStorage(ReviewSettingsKeys.dailyLimit) private var dailyLimit = 10
    @AppStorage(AgentSettingsKeys.enabled) private var agentEnabled = true
    @AppStorage(AgentSettingsKeys.autoOrganize) private var agentAutoOrganize = true
    @AppStorage(AgentSettingsKeys.autoBank) private var agentAutoBank = true
    @AppStorage(AgentSettingsKeys.briefing) private var agentBriefing = true
    @AppStorage(AgentSettingsKeys.proactiveReminder) private var agentProactiveReminder = true
    @AppStorage(ReviewSettingsKeys.reminderEnabled) private var reminderEnabled = false
    @AppStorage(ReviewSettingsKeys.reminderHour) private var reminderHour = 20
    @AppStorage(ReviewSettingsKeys.reminderMinute) private var reminderMinute = 0
    @AppStorage(ReviewSettingsKeys.fsrsRetention) private var fsrsRetention = 0.90

    @State private var showingNotificationDenied = false

    @State private var counts: (materials: Int, mistakes: Int, pages: Int, cards: Int) = (0, 0, 0, 0)
    @State private var aiUsage: (total: Int, failures: Int, cacheHits: Int, byModel: [(model: String, count: Int)]) = (0, 0, 0, [])

    @State private var mainKey = ""
    @State private var lightKey = ""
    @State private var mainKeySaved = false
    @State private var isTestingConnection = false
    @State private var testResultText = ""
    @State private var testSucceeded = false
    @State private var tokenTotals: (prompt: Int, completion: Int, hasEstimated: Bool) = (0, 0, false)
    @State private var monthCost: (costCredits: Int, cachedTokens: Int) = (0, 0)
    @State private var lightKeySaved = false

    @State private var showingExporter = false
    @State private var exportDocument: BackupDocument?
    @State private var showingImporter = false
    @State private var pendingImportURL: URL?
    @State private var showingImportConfirmation = false

    @State private var importIntegrityText = ""
    @State private var exportIntegrityText = ""
    @State private var showingResultAlert = false
    @State private var resultAlertTitle = ""
    @State private var resultAlertMessage = ""

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()

            Form {
                Section("数据概览") {
                    overviewRow(title: "资料数", systemName: "books.vertical.fill", color: AppTheme.accent(colorScheme), value: counts.materials)
                    overviewRow(title: "资料页数", systemName: "doc.on.doc.fill", color: .teal, value: counts.pages)
                    overviewRow(title: "错题数", systemName: "checklist", color: .orange, value: counts.mistakes)
                    overviewRow(title: "知识卡", systemName: "rectangle.stack.fill", color: .indigo, value: counts.cards)
                    overviewRow(title: "本月 AI 调用", systemName: "sparkles", color: .purple, value: aiUsage.total)

                    if aiUsage.total > 0 {
                        LabeledContent {
                            Text("\(aiUsage.failures)")
                                .monospacedDigit()
                        } label: {
                            Text("失败次数")
                        }

                        LabeledContent {
                            Text("\(aiUsage.cacheHits)")
                                .monospacedDigit()
                        } label: {
                            Text("缓存命中")
                        }

                        LabeledContent {
                            Text("\(monthCost.cachedTokens)")
                                .monospacedDigit()
                        } label: {
                            Text("提示缓存命中 Token")
                        }

                        LabeledContent {
                            Text("约 \(monthCost.costCredits) 积分")
                                .monospacedDigit()
                        } label: {
                            Text("本月估算花费")
                        }

                        if monthlyBudgetCredits > 0 {
                            LabeledContent {
                                Text("\(max(0, monthlyBudgetCredits - monthCost.costCredits)) 积分")
                                    .monospacedDigit()
                                    .foregroundStyle(monthCost.costCredits >= monthlyBudgetCredits * 4 / 5 ? Color.orange : Color.primary)
                            } label: {
                                Text(monthCost.costCredits >= monthlyBudgetCredits ? "预算已用完" : (monthCost.costCredits >= monthlyBudgetCredits * 4 / 5 ? "预算快用完了" : "本月预算剩余"))
                            }
                        }

                        LabeledContent {
                            Text("\(tokenTotals.prompt + tokenTotals.completion)\(tokenTotals.hasEstimated ? "（含估算）" : "")")
                                .monospacedDigit()
                        } label: {
                            Text("本月 Token")
                        }

                        ForEach(Array(aiUsage.byModel.enumerated()), id: \.offset) { _, item in
                            LabeledContent {
                                Text("\(item.count)")
                                    .monospacedDigit()
                            } label: {
                                Text(item.model)
                            }
                        }
                    }
                }

                Section("备份与恢复") {
                    if BackupReminder.needsReminder(hasData: counts.materials + counts.mistakes + counts.cards > 0) {
                        Label(BackupReminder.reminderText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent("上次备份") {
                        Text(BackupReminder.lastBackupText)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        exportBackup()
                    } label: {
                        Label("导出备份", systemImage: "square.and.arrow.up")
                    }
                    .tint(.green)

                    Button {
                        showingImporter = true
                    } label: {
                        Label("导入备份", systemImage: "square.and.arrow.down")
                    }
                    .tint(AppTheme.accent(colorScheme))

                    Text("备份包含全部学习数据、图片和 AI 问答缓存，不含 AI 密钥；文件请妥善保管，不要发给他人。覆盖安装或重装前先导出，装好后导入恢复；也兼容旧版备份。导出和导入前都会做完整性校验并提示结果。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    NavigationLink {
                        ReSignGuideView()
                    } label: {
                        Label("重签防丢指引（覆盖安装勿删 App）", systemImage: "shield.lefthalf.filled")
                    }
                }

                Section("稳定性与诊断") {
                    NavigationLink {
                        DiagnosticLogView()
                    } label: {
                        Label("诊断日志（查看/导出/清空）", systemImage: "stethoscope")
                    }
                    NavigationLink {
                        FormulaTestView()
                    } label: {
                        Label("公式测试用例", systemImage: "function")
                    }
                    Text("任务中断后打开 App 会自动续跑；重复导入会提示；公式显示不了会降级为可读原文，不空白。出问题先导出诊断日志。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("AI 主模型（看图讲解）") {
                    TextField("接口地址", text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("模型名", text: $modelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("API 密钥", text: $mainKey)

                    HStack {
                        Button {
                            saveMainKey()
                        } label: {
                            Label("保存主模型密钥", systemImage: "key.fill")
                        }
                        .tint(.orange)

                        Spacer()

                        if mainKeySaved {
                            Text("已保存")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Menu {
                        ForEach(AIService.mainModelPresets) { preset in
                            Button {
                                modelName = preset.name
                            } label: {
                                Text(preset.name)
                                Text(preset.priceLabel)
                            }
                        }
                    } label: {
                        Label("常用主模型", systemImage: "list.bullet")
                    }

                    Text("价格为 B.AI 官方参考价（2026-12-19），单位美元/每百万 token，实际以账单为准。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Toggle("流式输出（逐字显示）", isOn: $streamingEnabled)

                    Toggle("自动模型路由（简单任务走便宜模型）", isOn: $autoRoutingEnabled)

                    Text("开着时：打标签、检索扩展、短问答等简单任务自动用轻量模型（没设轻量模型时用 claude-haiku-5.5），拍题讲解和难题用主模型；点「没懂」会自动升级主模型重讲。关掉则全部用主模型。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Stepper(value: $monthlyBudgetCredits, in: 0...10000000, step: 100000) {
                        LabeledContent("月预算") {
                            Text(monthlyBudgetCredits == 0 ? "不限" : "\(monthlyBudgetCredits) 积分")
                                .monospacedDigit()
                        }
                    }

                    Text("本月估算花费达到预算后 AI 会停下并提醒，防止额度不知不觉花完。花费按价格表估算，实际以 B.AI 账单为准。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button {
                        testConnection()
                    } label: {
                        if isTestingConnection {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在测试连接…")
                            }
                        } else {
                            Label("测试连接", systemImage: "bolt.horizontal.circle")
                        }
                    }
                    .disabled(isTestingConnection)

                    if !testResultText.isEmpty {
                        Text(testResultText)
                            .font(.footnote)
                            .foregroundStyle(testSucceeded ? Color.green : Color.red)
                    }

                    Text("密钥只存手机钥匙串，不进备份。接口地址默认 B.AI，主模型默认 gemini-3.5-flash（能看图），只需填密钥保存即可。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("AI 轻量模型（打标签）") {
                    TextField("模型名", text: $lightModelName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("API 密钥", text: $lightKey)

                    HStack {
                        Button {
                            saveLightKey()
                        } label: {
                            Label("保存轻量模型密钥", systemImage: "key.fill")
                        }
                        .tint(AppTheme.accent(colorScheme))

                        Spacer()

                        if lightKeySaved {
                            Text("已保存")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Menu {
                        ForEach(AIService.lightModelPresets) { preset in
                            Button {
                                lightModelName = preset.name
                            } label: {
                                Text(preset.name)
                                Text(preset.priceLabel)
                            }
                        }
                    } label: {
                        Label("常用轻量模型", systemImage: "list.bullet")
                    }

                    Text("与主模型共用接口地址；留空则全部用主模型。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("语音讲题") {
                    Menu {
                        Button("自动（轻量模型优先）") { voiceModelName = "" }
                        Divider()
                        ForEach(AIService.lightModelPresets) { preset in
                            Button("\(preset.name) · \(preset.priceLabel)") {
                                voiceModelName = preset.name
                            }
                        }
                        Divider()
                        ForEach(AIService.mainModelPresets) { preset in
                            Button("\(preset.name) · \(preset.priceLabel)") {
                                voiceModelName = preset.name
                            }
                        }
                    } label: {
                        LabeledContent("语音模型") {
                            Text(voiceModelName.isEmpty ? "自动（快速）" : voiceModelName)
                                .foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("朗读语速") {
                            Text(voiceRate < 0.46 ? "慢" : (voiceRate > 0.54 ? "快" : "适中"))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $voiceRate, in: 0.38...0.62, step: 0.01)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("朗读音调") {
                            Text(voicePitch < 0.95 ? "低沉" : (voicePitch > 1.05 ? "明亮" : "适中"))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $voicePitch, in: 0.6...1.3, step: 0.01)
                    }
                    Text("语音讲题默认用快速模型保证反应，带图的第一轮用主模型看图。讲几步会停下来问你懂了没有，你随时开口或点「打断」就能打断。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                KokoroPackSettingsSections()

                Section("系统声音（十款预设，温柔为主）") {
                    ForEach(SageVoice.presets) { preset in
                        VoicePresetRow(preset: preset, isSelected: voicePresetId == preset.id) {
                            KokoroPack.deselect()
                            SageVoice.apply(preset)
                            voicePresetId = preset.id
                            voiceIdentifier = UserDefaults.standard.string(forKey: AISettingsKeys.voiceIdentifier) ?? ""
                            voicePitch = preset.pitch
                            voiceRate = preset.rate
                        }
                    }
                    Text("十款预设是手机已装中文声音加上音调、语速调出来的，每款标注了所用系统声音；下载高级声音后十款都会更好听。通话界面上方也能随时换声音。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("手机里的全部中文声音") {
                    let voices = SageVoice.chineseVoices
                    if voices.isEmpty {
                        Text("手机里还没有中文声音。按下面引导下载高级声音后回来选。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(voices, id: \.identifier) { voice in
                            HStack(spacing: 10) {
                                Button {
                                    KokoroPack.deselect()
                                    voiceIdentifier = voice.identifier
                                    voicePresetId = ""
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isCurrentVoice(voice) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isCurrentVoice(voice) ? Color.accentColor : Color.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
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
                                            }
                                            Text(voice.language)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Button("试听") { previewVoice(voice) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                        if !voiceIdentifier.isEmpty {
                            Button("恢复自动（最好的高级中文声）") { voiceIdentifier = ""; voicePresetId = "" }
                        }
                    }
                    Text("想要更好听的声音：iPhone 设置 → 辅助功能 → 朗读内容 → 声音 → 中文，下载高级声音后回来这里选。高级声音明显比默认声音自然。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("打开系统设置下载声音", systemImage: "gearshape")
                    }
                }

                Section("学习助手 Agent") {
                    Toggle("启用学习助手", isOn: $agentEnabled)
                    Toggle("导入后自动整理", isOn: $agentAutoOrganize)
                        .disabled(!agentEnabled)
                    Toggle("整理后自动进题库+知识库", isOn: $agentAutoBank)
                        .disabled(!agentEnabled || !agentAutoOrganize)
                    Toggle("今日简报", isOn: $agentBriefing)
                        .disabled(!agentEnabled)
                    Toggle("主动提醒（助手口吻）", isOn: $agentProactiveReminder)
                        .disabled(!agentEnabled)
                    Text("提醒是本地通知：到期复习、薄弱点久未练、考前倒计时，最多三条，可关。自签安装下 APP 不能后台常驻思考，打开 APP 时会自动补算刷新提醒。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("资料导入后自动分类、打标签、写摘要、生成知识卡草稿并建逐页知识地图；错题录入后主动问你当时怎么想的，提取手写过程，分析错因，给多解法，定位到你资料对应的那一页，并排进复习。自动结果都可改可删，不覆盖你已改的内容。整理和分析会调用 AI（资料走轻量模型省钱，错题走主模型看图）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("每日复习") {
                    Stepper(value: $dailyLimit, in: 1...50) {
                        LabeledContent("每日复习数量") {
                            Text("\(dailyLimit) 道")
                                .monospacedDigit()
                        }
                    }

                    Picker("复习强度（目标保持率）", selection: $fsrsRetention) {
                        Text("85% 减负").tag(0.85)
                        Text("90% 平衡").tag(0.90)
                        Text("95% 考前加密").tag(0.95)
                    }
                    .pickerStyle(.segmented)

                    Text("智能复习（FSRS）按每道题的难度排期：难题排得密、易题间隔拉长。保持率越高记得越牢、复习越频繁；考前可调 95% 加密，平时 85% 减负。只影响之后的新排期，已排好的不变。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Toggle("每日复习提醒", isOn: $reminderEnabled)
                        .onChange(of: reminderEnabled) { _, enabled in
                            handleReminderToggle(enabled)
                        }

                    if reminderEnabled {
                        DatePicker(
                            "提醒时间",
                            selection: reminderTimeBinding,
                            displayedComponents: .hourAndMinute
                        )
                    }

                    Text("到点会推送一条本地通知提醒复习，文案带当前到期数量（打开 APP 后刷新）。自签安装下通知是否正常待真机验证。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("关于") {
                    LabeledContent("版本") {
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.6.0")
                            .monospaced()
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("数据库") {
                        Text("SQLite（GRDB）")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardOnBlankTap()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent(colorScheme))
        .onAppear {
            loadKeys()
            refreshCounts()
        }
        .onChange(of: database.dataVersion) { _, _ in
            refreshCounts()
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: BackupService.suggestedFileName()
        ) { result in
            exportDocument = nil

            switch result {
            case .success:
                BackupReminder.markBackedUp()
                DiagnosticLog.record(database: database, stage: "导出备份",
                                     message: "备份已保存")
                refreshCounts()
                if !exportIntegrityText.isEmpty {
                    showAlert(title: "备份完整性提示", message: exportIntegrityText)
                    exportIntegrityText = ""
                }
            case .failure(let error):
                if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
                    return
                }
                showAlert(title: "操作失败", message: chineseErrorMessage(error))
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.json]
        ) { result in
            switch result {
            case .success(let url):
                pendingImportURL = url
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let integrity = BackupService.integritySummary(data)
                    importIntegrityText = integrity.message
                    DiagnosticLog.record(database: database, stage: "导入备份完整性校验",
                                         message: integrity.message,
                                         errorType: integrity.isValid ? "" : "integrityFailed")
                } else {
                    importIntegrityText = "备份文件读取失败，导入可能不成功。"
                }
                showingImportConfirmation = true
            case .failure(let error):
                showAlert(title: "操作失败", message: chineseErrorMessage(error))
            }
        }
        .confirmationDialog(
            importIntegrityText.isEmpty
                ? "导入会覆盖当前全部数据，确定吗？"
                : "导入会覆盖当前全部数据，确定吗？\n完整性校验：\(importIntegrityText)",
            isPresented: $showingImportConfirmation,
            titleVisibility: .visible
        ) {
            Button("导入", role: .destructive) {
                performImport()
            }
            Button("取消", role: .cancel) {
                pendingImportURL = nil
            }
        }
        .alert(resultAlertTitle, isPresented: $showingResultAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text(resultAlertMessage)
        }
        .alert("通知权限未开启", isPresented: $showingNotificationDenied) {
            Button("去系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("复习提醒需要通知权限。请在系统设置里允许「Sage」发送通知，再回来打开提醒。")
        }
    }

    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: reminderHour, minute: reminderMinute, second: 0, of: Date()) ?? Date()
            },
            set: { newValue in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                reminderHour = components.hour ?? 20
                reminderMinute = components.minute ?? 0
                if reminderEnabled {
                    ReminderService.schedule(hour: reminderHour, minute: reminderMinute,
                                             dueCount: database.todayStats().dueCount)
                }
            }
        )
    }

    private func isCurrentVoice(_ voice: AVSpeechSynthesisVoice) -> Bool {
        if !voiceIdentifier.isEmpty { return voiceIdentifier == voice.identifier }
        // 自动模式：当前生效的最好声音打勾
        return SageVoice.selectedVoice()?.identifier == voice.identifier
    }

    private func previewVoice(_ voice: AVSpeechSynthesisVoice) {
        previewSynthesizer.stopSpeaking(at: .immediate)
        // 试听用当前语速/音调滑杆值，所听即所得
        UserDefaults.standard.set(voiceRate, forKey: AISettingsKeys.voiceRate)
        UserDefaults.standard.set(voicePitch, forKey: AISettingsKeys.voicePitch)
        previewSynthesizer.speak(SageVoice.makeUtterance("你好，我是 Sage。我们一起把这道题讲清楚，懂了没有？", voice: voice))
    }

    private func handleReminderToggle(_ enabled: Bool) {
        if enabled {
            Task { @MainActor in
                let granted = await ReminderService.requestAuthorization()
                if granted {
                    ReminderService.schedule(hour: reminderHour, minute: reminderMinute,
                                             dueCount: database.todayStats().dueCount)
                } else {
                    reminderEnabled = false
                    showingNotificationDenied = true
                }
            }
        } else {
            ReminderService.cancel()
        }
    }

    private func refreshCounts() {
        counts = database.counts()
        aiUsage = database.aiUsageThisMonth()
        tokenTotals = database.aiTokenTotalsThisMonth()
        monthCost = database.aiMonthCostAndCached()
    }

    private func testConnection() {
        // 先保存当前输入的密钥，测通即可直接去问 AI
        if !mainKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = KeychainHelper.save(mainKey, for: AISettingsKeys.apiKey)
            mainKeySaved = true
        }
        let config = AIConfig(
            baseURL: baseURL,
            apiKey: mainKey,
            model: modelName,
            lightModel: lightModelName,
            lightAPIKey: lightKey,
            streaming: streamingEnabled
        )
        isTestingConnection = true
        testResultText = ""
        Task { @MainActor in
            do {
                let reply = try await AIService.testConnection(config: config)
                testSucceeded = true
                testResultText = "连接成功，模型回复：\(reply)"
            } catch {
                testSucceeded = false
                testResultText = "连接失败：\(chineseErrorMessage(error))"
            }
            isTestingConnection = false
        }
    }

    private func loadKeys() {
        if let key = KeychainHelper.read(for: AISettingsKeys.apiKey) {
            mainKey = key
            mainKeySaved = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            mainKey = ""
            mainKeySaved = false
        }

        if let key = KeychainHelper.read(for: AISettingsKeys.lightAPIKey) {
            lightKey = key
            lightKeySaved = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            lightKey = ""
            lightKeySaved = false
        }
    }

    private func saveMainKey() {
        let saved = KeychainHelper.save(mainKey, for: AISettingsKeys.apiKey)

        if saved {
            mainKeySaved = !mainKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            showAlert(title: "操作成功", message: "主模型密钥已保存。")
        } else {
            showAlert(title: "操作失败", message: "无法保存主模型密钥。")
        }
    }

    private func saveLightKey() {
        let saved = KeychainHelper.save(lightKey, for: AISettingsKeys.lightAPIKey)

        if saved {
            lightKeySaved = !lightKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            showAlert(title: "操作成功", message: "轻量模型密钥已保存。")
        } else {
            showAlert(title: "操作失败", message: "无法保存轻量模型密钥。")
        }
    }

    private func exportBackup() {
        do {
            let data = try BackupService.exportData(database: database)
            let integrity = BackupService.integritySummary(data)
            DiagnosticLog.record(database: database, stage: "导出备份完整性校验",
                                 message: integrity.message,
                                 errorType: integrity.isValid ? "" : "integrityFailed")
            exportIntegrityText = (!integrity.isValid || integrity.missingImageCount > 0)
                ? integrity.message + "缺失图片多为原图已被删，文字数据不受影响。"
                : ""
            exportDocument = BackupDocument(data: data)
            showingExporter = true
        } catch {
            DiagnosticLog.record(database: database, stage: "导出备份失败", error: error)
            showAlert(title: "操作失败", message: chineseErrorMessage(error))
        }
    }

    private func performImport() {
        guard let url = pendingImportURL else { return }

        let didAccess = url.startAccessingSecurityScopedResource()

        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
            pendingImportURL = nil
        }

        do {
            let data = try Data(contentsOf: url)
            try BackupService.importData(data, database: database)
            BackupReminder.markBackedUp()
            DiagnosticLog.record(database: database, stage: "导入备份", message: "备份已导入")
            refreshCounts()
            showAlert(title: "操作成功", message: "备份已导入。检查资料与错题数量无误后，再继续使用。")
        } catch {
            DiagnosticLog.record(database: database, stage: "导入备份失败", error: error)
            showAlert(title: "操作失败", message: chineseErrorMessage(error))
        }
    }

    private func showAlert(title: String, message: String) {
        resultAlertTitle = title
        resultAlertMessage = message
        showingResultAlert = true
    }

    private func overviewRow(title: String, systemName: String, color: Color, value: Int) -> some View {
        LabeledContent {
            Text("\(value)")
                .monospacedDigit()
        } label: {
            HStack(spacing: 10) {
                settingsIcon(systemName, color: color)
                Text(title)
            }
        }
    }

    private func settingsIcon(_ systemName: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [color, color.opacity(0.65)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: 29, height: 29)
            .overlay {
                Image(systemName: systemName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}
