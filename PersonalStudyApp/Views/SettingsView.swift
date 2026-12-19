import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(AISettingsKeys.monthlyBudgetCredits) private var monthlyBudgetCredits = 0
    @AppStorage(AISettingsKeys.voiceRate) private var voiceRate = 0.48
    @AppStorage(AISettingsKeys.voiceIdentifier) private var voiceIdentifier = ""
    @AppStorage(AISettingsKeys.voicePitch) private var voicePitch = 1.0
    @AppStorage(AISettingsKeys.voicePresetId) private var voicePresetId = ""
    @State private var previewSynthesizer = AVSpeechSynthesizer()
    @AppStorage(ReviewSettingsKeys.dailyLimit) private var dailyLimit = 10
    @AppStorage(ReviewSettingsKeys.dailyMinutes) private var dailyMinutes = 30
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

    @State private var tokenTotals: (prompt: Int, completion: Int, hasEstimated: Bool) = (0, 0, false)
    @State private var monthCost: (costCredits: Int, cachedTokens: Int) = (0, 0)

    @State private var showingExporter = false
    @State private var exportDocument: BackupDocument?
    @State private var showingImporter = false
    @State private var importerMode: ImporterMode = .restore
    @State private var backupStats = BackupStats()
    @AppStorage("backup.lastSummary") private var lastBackupSummary = ""

    enum ImporterMode { case restore, checkOnly }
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
                dataOverviewSection
                backupSection
                stabilitySection
                optionalSection
                aiSection
                voiceSection
                kokoroSection
                voicePresetsSection
                allVoicesSection
                agentSection
                dailyReviewSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardOnBlankTap()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent(colorScheme))
        .onAppear {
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
                lastBackupSummary = backupStats.summaryText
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
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    showAlert(title: "操作失败", message: "备份文件读取失败，当前数据未被覆盖。")
                    return
                }
                let integrity = BackupService.integritySummary(data)
                DiagnosticLog.record(database: database, stage: importerMode == .checkOnly ? "检查备份完整性" : "导入备份完整性校验",
                                     errorType: integrity.isValid ? "" : "integrityFailed",
                                     message: integrity.message)
                if importerMode == .checkOnly {
                    showAlert(title: integrity.isValid ? "备份完整性检查通过" : "备份完整性检查未通过",
                              message: integrity.message + (integrity.isValid ? "" : "该文件不能用于恢复，当前数据未被覆盖。"))
                    return
                }
                guard integrity.isValid else {
                    // 损坏备份不覆盖：校验未通过直接拦截，不进入覆盖确认
                    showAlert(title: "无法恢复", message: integrity.message + "当前数据未被覆盖。")
                    return
                }
                pendingImportURL = url
                importIntegrityText = integrity.message
                showingImportConfirmation = true
            case .failure(let error):
                showAlert(title: "操作失败", message: chineseErrorMessage(error))
            }
        }
        .confirmationDialog(
            importIntegrityText.isEmpty
                ? "恢复会覆盖当前全部数据，确定吗？"
                : "恢复会覆盖当前全部数据，确定吗？\n完整性校验：\(importIntegrityText)",
            isPresented: $showingImportConfirmation,
            titleVisibility: .visible
        ) {
            Button("恢复", role: .destructive) {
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

    @ViewBuilder
    private var dataOverviewSection: some View {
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
                                    .foregroundStyle(budgetWarning ? Color.orange : Color.primary)
                            } label: {
                                Text(budgetLabel)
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
    }

    @ViewBuilder
    private var backupSection: some View {
                Section("数据与备份") {
                    if BackupReminder.needsReminder(hasData: counts.materials + counts.mistakes + counts.cards > 0) {
                        Label(BackupReminder.reminderText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent("上次备份时间") {
                        Text(BackupReminder.lastBackupText)
                            .foregroundStyle(.secondary)
                    }
                    if !lastBackupSummary.isEmpty {
                        Text("上次备份内容：\(lastBackupSummary)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("当前数据：\(backupStats.summaryText)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        exportBackup()
                    } label: {
                        Label("立即备份", systemImage: "square.and.arrow.up")
                    }
                    .tint(.green)

                    Button {
                        importerMode = .restore
                        showingImporter = true
                    } label: {
                        Label("从文件恢复", systemImage: "square.and.arrow.down")
                    }
                    .tint(AppTheme.accent(colorScheme))

                    Button {
                        importerMode = .checkOnly
                        showingImporter = true
                    } label: {
                        Label("检查备份完整性", systemImage: "checkmark.shield")
                    }
                    .tint(.teal)

                    Text("备份包含全部学习数据：资料（含 PDF 逐页图片，原 PDF 文件 App 未保存）、错题原图与裁剪图、手写过程、复习历史、AI 解析、题库、知识库、你的手动修改，并带 SHA256 校验清单；不含 AI 密钥。文件请妥善保管，不要发给他人。覆盖安装或重签前先立即备份，装好后从文件恢复；损坏的备份会被拦截，不会覆盖当前数据；也兼容旧版备份。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    NavigationLink {
                        ReSignGuideView()
                    } label: {
                        Label("重签防丢指引（覆盖安装勿删 App）", systemImage: "shield.lefthalf.filled")
                    }
                }
    }

    @ViewBuilder
    private var stabilitySection: some View {
                Section("稳定性与诊断") {
                    NavigationLink {
                        DiagnosticLogView()
                    } label: {
                        Label("诊断（失败记录/一键导出报告）", systemImage: "stethoscope")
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
    }

    @ViewBuilder
    private var optionalSection: some View {
                Section("可选增强（阶段4）") {
                    NavigationLink {
                        ThirdPartySettingsView()
                    } label: {
                        Label("可选第三方服务（云TTS/向量，默认关）", systemImage: "cloud")
                    }
                    NavigationLink {
                        BlindTestView()
                    } label: {
                        Label("盲测工具（真实错题30→120道）", systemImage: "checklist.checked")
                    }
                    NavigationLink {
                        NotificationGuideView()
                    } label: {
                        Label("通知验证引导（三场景自测）", systemImage: "bell.badge")
                    }
                    NavigationLink {
                        BackgroundExplainView()
                    } label: {
                        Label("后台与补算说明", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Text("第三方接口默认关闭、全程离线，不填不影响任何功能；盲测数据只存本机可删；通知做不到的在引导页明说。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
    }

    @ViewBuilder
    private var aiSection: some View {
                Section("AI 接口") {
                    NavigationLink {
                        AISettingsView()
                    } label: {
                        Label("AI 接口（线路/模型/密钥/预算/花费）", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    Text(AIService.currentRouteLabel() + "。主+备用线路、模型拉取与收藏、预算路由都在子页里。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
    }

    @ViewBuilder
    private var voiceSection: some View {
                Section("语音讲题") {
                    NavigationLink {
                        VoiceTestView()
                    } label: {
                        Label("语音量化测试（首字/打断/误打断/音色）", systemImage: "waveform.badge.magnifyingglass")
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
                    Text("语音模型在「AI 接口」子页选。讲几步会停下来问你懂了没有，你随时开口或点「打断」就能打断。量化测试页自动记录首字延迟与打断响应，目标首字≤2.5秒、打断≤0.5秒。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
    }

    @ViewBuilder
    private var kokoroSection: some View {
                KokoroPackSettingsSections()
    }

    @ViewBuilder
    private var voicePresetsSection: some View {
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
    }

    @ViewBuilder
    private var allVoicesSection: some View {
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
    }

    @ViewBuilder
    private var agentSection: some View {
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
    }

    @ViewBuilder
    private var dailyReviewSection: some View {
                Section("每日复习") {
                    Stepper(value: $dailyLimit, in: 1...50) {
                        LabeledContent("每日复习数量") {
                            Text("\(dailyLimit) 道")
                                .monospacedDigit()
                        }
                    }

                    Stepper(value: $dailyMinutes, in: 5...180, step: 5) {
                        LabeledContent("每日复习时长上限") {
                            Text("约 \(dailyMinutes) 分钟")
                                .monospacedDigit()
                        }
                    }

                    Text("今日任务 = 到期错题 + 到期知识点卡，按科目均衡排；总量与时长任一到上限，剩下的顺延并在复习页说明，不堆积。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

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
    }

    @ViewBuilder
    private var aboutSection: some View {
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

    private var budgetWarning: Bool {
        monthlyBudgetCredits > 0 && monthCost.costCredits >= monthlyBudgetCredits * 4 / 5
    }

    private var budgetLabel: String {
        if monthCost.costCredits >= monthlyBudgetCredits { return "预算已用完" }
        if budgetWarning { return "预算快用完了" }
        return "本月预算剩余"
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
        backupStats = BackupService.currentStats(database: database)
        counts = database.counts()
        aiUsage = database.aiUsageThisMonth()
        tokenTotals = database.aiTokenTotalsThisMonth()
        monthCost = database.aiMonthCostAndCached()
    }

    private func exportBackup() {
        backupStats = BackupService.currentStats(database: database)
        do {
            let data = try BackupService.exportData(database: database)
            let integrity = BackupService.integritySummary(data)
            DiagnosticLog.record(database: database, stage: "导出备份完整性校验",
                                 errorType: integrity.isValid ? "" : "integrityFailed",
                                 message: integrity.message)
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
            let report = try BackupService.importData(data, database: database)
            DiagnosticLog.record(database: database, stage: "导入备份", message: report.message)
            refreshCounts()
            showAlert(title: "恢复成功", message: report.message)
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
