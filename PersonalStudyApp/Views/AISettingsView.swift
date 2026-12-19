import SwiftUI

// MARK: - 阶段3：AI 接口子页
// 接口地址列表（主+备用）/ 模型（拉取+预设+收藏+手动）/ 密钥 /
// 预算 / 路由 / 花费集中一页。今天页齿轮直达，问 AI 未配置直达，
// 原设置页保留入口。密钥只存钥匙串，按线路分别存。

struct AISettingsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(AISettingsKeys.modelName) private var modelName = "gemini-3.5-flash"
    @AppStorage(AISettingsKeys.lightModelName) private var lightModelName = ""
    @AppStorage(AISettingsKeys.voiceModelName) private var voiceModelName = ""
    @AppStorage(AISettingsKeys.streaming) private var streamingEnabled = true
    @AppStorage(AISettingsKeys.autoRouting) private var autoRoutingEnabled = true
    @AppStorage(AISettingsKeys.monthlyBudgetCredits) private var monthlyBudgetCredits = 0
    @AppStorage(AISettingsKeys.visionModelName) private var visionModelName = ""
    @AppStorage(AISettingsKeys.preferredEndpointId) private var preferredEndpointId = ""
    @AppStorage(AISettingsKeys.perRequestBudgetCredits) private var perRequestBudgetCredits = 0
    @AppStorage(AISettingsKeys.dailyBudgetCredits) private var dailyBudgetCredits = 0
    @AppStorage(AISettingsKeys.bookBudgetCredits) private var bookBudgetCredits = 0
    @AppStorage(AISettingsKeys.balanceRecordCredits) private var balanceRecordCredits = 0
    @AppStorage(AISettingsKeys.balanceRecordAt) private var balanceRecordAt = 0.0
    @State private var ledgerLogs: [AIUsageLog] = []
    @State private var faultMessage = ""

    @State private var endpoints: [AIEndpoint] = []
    @State private var endpointKeys: [String: String] = [:]
    @State private var lightKey = ""
    @State private var lightKeySaved = false
    @State private var fetchedModels: [String] = []
    @State private var isFetchingModels = false
    @State private var fetchMessage = ""
    @State private var fetchSucceeded = false
    @State private var testingEndpointId: String?
    @State private var testMessages: [String: String] = [:]
    @State private var testSucceeded: [String: Bool] = [:]
    @State private var saveMessage = ""
    @State private var routeLabel = ""
    @State private var monthCost: (costCredits: Int, cachedTokens: Int) = (0, 0)
    @State private var aiUsage: (total: Int, failures: Int, cacheHits: Int, byModel: [(model: String, count: Int)]) = (0, 0, 0, [])
    @State private var tokenTotals: (prompt: Int, completion: Int, hasEstimated: Bool) = (0, 0, false)

    private var activeEndpoint: AIEndpoint? {
        endpoints.first(where: {
            AIService.isEndpointHealthy(id: $0.id) &&
            !(endpointKeys[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) ?? endpoints.first(where: {
            !(endpointKeys[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) ?? endpoints.first
    }

    var body: some View {
        Form {
            Section("当前线路") {
                Label(routeLabel.isEmpty ? AIService.currentRouteLabel() : routeLabel,
                      systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.subheadline.weight(.semibold))
                Picker("手动指定线路", selection: $preferredEndpointId) {
                    Text("自动（按顺序）").tag("")
                    ForEach(endpoints) { endpoint in
                        Text(endpoint.displayLabel).tag(endpoint.id)
                    }
                }
                .onChange(of: preferredEndpointId) { _, _ in
                    routeLabel = AIService.currentRouteLabel()
                }
                Text("按下面顺序优先使用：主线路连续失败 3 次会熔断 60 秒并自动切备用线路，恢复后自动切回。手动指定后优先用那条，熔断时仍自动切备用。不同线路的模型和价格可能不同，切换时以这里显示为准。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    SettingsView()
                } label: {
                    Label("全部设置（备份、语音、复习等）", systemImage: "gearshape")
                }
            }

            Section("接口地址（主 + 备用，可增删排序）") {
                ForEach(Array(endpoints.enumerated()), id: \.element.id) { index, endpoint in
                    endpointEditor(index: index, endpoint: endpoint)
                }
                Button {
                    let n = endpoints.count + 1
                    let endpoint = AIEndpoint(id: UUID().uuidString,
                                              name: "备用线路\(n - 1)",
                                              baseURL: AIService.defaultBaseURL)
                    endpoints.append(endpoint)
                    endpointKeys[endpoint.id] = ""
                    saveEndpoints(showMessage: false)
                } label: {
                    Label("添加备用线路", systemImage: "plus.circle.fill")
                }
                Button {
                    saveAll()
                } label: {
                    Label("保存全部线路与密钥", systemImage: "checkmark.circle.fill")
                }
                .tint(.orange)
                if !saveMessage.isEmpty {
                    Text(saveMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("地址必须以 https:// 开头（本机调试地址除外），防止密钥明文泄露。每条线路的密钥单独存手机钥匙串，不进备份。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("模型列表") {
                Button {
                    refreshModels()
                } label: {
                    if isFetchingModels {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在拉取模型列表…")
                        }
                    } else {
                        Label("刷新模型列表（拉账号可用模型）", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isFetchingModels || activeEndpoint == nil)
                if !fetchMessage.isEmpty {
                    Text(fetchMessage)
                        .font(.footnote)
                        .foregroundStyle(fetchSucceeded ? Color.green : Color.orange)
                }
                Text("从当前线路拉取，本地缓存；拉不到时用缓存或内置预设兜底，不影响已选模型。价格为 B.AI 官方参考价（2026-12-19），美元/每百万 token；价格表里没有的模型不标价。点星标可收藏常用模型置顶。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("主模型（看图讲解）") {
                TextField("模型名（可手动输入）", text: $modelName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                NavigationLink {
                    AIModelListView(title: "选主模型",
                                    presets: AIService.mainModelPresets,
                                    fetched: fetchedModels,
                                    selection: $modelName)
                } label: {
                    LabeledContent("从列表选") {
                        Text(modelName.isEmpty ? "未选" : modelName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let preset = AIService.preset(forModel: modelName) {
                    Text(preset.priceLabel)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            visionSection

            Section("轻量模型（打标签等简单任务）") {
                TextField("模型名（留空自动用 claude-haiku-5.5）", text: $lightModelName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                NavigationLink {
                    AIModelListView(title: "选轻量模型",
                                    presets: AIService.lightModelPresets,
                                    fetched: fetchedModels,
                                    selection: $lightModelName)
                } label: {
                    LabeledContent("从列表选") {
                        Text(lightModelName.isEmpty ? "自动" : lightModelName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                SecureField("轻量模型专用密钥（可留空，共用线路密钥）", text: $lightKey)
                HStack {
                    Button {
                        let saved = KeychainHelper.save(lightKey, for: AISettingsKeys.lightAPIKey)
                        lightKeySaved = saved && !lightKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        saveMessage = saved ? "轻量模型密钥已保存。" : "轻量模型密钥保存失败。"
                    } label: {
                        Label("保存轻量密钥", systemImage: "key.fill")
                    }
                    Spacer()
                    if lightKeySaved {
                        Text("已保存").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            Section("语音模型") {
                TextField("模型名（留空自动，轻量优先）", text: $voiceModelName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                NavigationLink {
                    AIModelListView(title: "选语音模型",
                                    presets: AIService.lightModelPresets + AIService.mainModelPresets,
                                    fetched: fetchedModels,
                                    selection: $voiceModelName,
                                    allowAuto: true)
                } label: {
                    LabeledContent("从列表选") {
                        Text(voiceModelName.isEmpty ? "自动（快速）" : voiceModelName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text("带图的第一轮仍用主模型看图，之后用语音模型保证反应快。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("路由与预算") {
                Toggle("流式输出（逐字显示）", isOn: $streamingEnabled)
                Toggle("自动模型路由（简单任务走便宜模型）", isOn: $autoRoutingEnabled)
                Text("开着时：打标签、检索扩展、短问答等简单任务自动用轻量模型，拍题讲解和难题用主模型；点「没懂」会自动升级主模型重讲。关掉则全部用主模型。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Stepper(value: $monthlyBudgetCredits, in: 0...10000000, step: 100000) {
                    LabeledContent("月预算") {
                        Text(monthlyBudgetCredits == 0 ? "不限" : "\(monthlyBudgetCredits) 积分")
                            .monospacedDigit()
                    }
                }
                Text("本月估算花费达到预算后 AI 会停下并提醒。花费按价格表估算，实际以服务商账单为准。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                budgetSteppers
            }

            Section("本月花费") {
                LabeledContent("AI 调用") { Text("\(aiUsage.total)").monospacedDigit() }
                LabeledContent("失败次数") { Text("\(aiUsage.failures)").monospacedDigit() }
                LabeledContent("缓存命中") { Text("\(aiUsage.cacheHits)").monospacedDigit() }
                LabeledContent("提示缓存命中 Token") { Text("\(monthCost.cachedTokens)").monospacedDigit() }
                LabeledContent("本月估算花费") { Text("约 \(monthCost.costCredits) 积分").monospacedDigit() }
                if monthlyBudgetCredits > 0 {
                    LabeledContent(monthCost.costCredits >= monthlyBudgetCredits ? "预算已用完"
                                   : (monthCost.costCredits >= monthlyBudgetCredits * 4 / 5 ? "预算快用完了" : "本月预算剩余")) {
                        Text("\(max(0, monthlyBudgetCredits - monthCost.costCredits)) 积分")
                            .monospacedDigit()
                            .foregroundStyle(monthCost.costCredits >= monthlyBudgetCredits * 4 / 5 ? Color.orange : Color.primary)
                    }
                }
                LabeledContent("本月 Token") {
                    Text("\(tokenTotals.prompt + tokenTotals.completion)\(tokenTotals.hasEstimated ? "（含估算）" : "")")
                        .monospacedDigit()
                }
                ForEach(Array(aiUsage.byModel.enumerated()), id: \.offset) { _, item in
                    LabeledContent(item.model) { Text("\(item.count)").monospacedDigit() }
                }
            }

            ledgerSection
        }
        .navigationTitle("AI 接口")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent(colorScheme))
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardOnBlankTap()
        .onAppear { loadAll() }
        .onChange(of: database.dataVersion) { _, _ in refreshCost() }
    }

    @ViewBuilder
    private var visionSection: some View {
        Section("视觉模型（看图专用，可留空）") {
            TextField("模型名（留空用主模型看图）", text: $visionModelName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            NavigationLink {
                AIModelListView(title: "选视觉模型",
                                presets: AIService.mainModelPresets,
                                fetched: fetchedModels,
                                selection: $visionModelName,
                                allowAuto: true)
            } label: {
                LabeledContent("从列表选") {
                    Text(visionModelName.isEmpty ? "用主模型" : visionModelName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            let effective = visionModelName.isEmpty ? modelName : visionModelName
            Text("当前看图模型 \(effective)：\(AIModelCapability.capabilityLabel(forModel: effective))。已知纯文本模型不会收到图片任务，会被拦下并中文提醒。")
                .font(.footnote)
                .foregroundStyle(AIModelCapability.canReceiveImage(model: effective) ? Color.secondary : Color.orange)
        }
    }

    @ViewBuilder
    private var budgetSteppers: some View {
        Stepper(value: $perRequestBudgetCredits, in: 0...1000000, step: 10000) {
            LabeledContent("单次上限") {
                Text(perRequestBudgetCredits == 0 ? "不限" : "\(perRequestBudgetCredits) 积分").monospacedDigit()
            }
        }
        Stepper(value: $dailyBudgetCredits, in: 0...10000000, step: 50000) {
            LabeledContent("每日上限") {
                Text(dailyBudgetCredits == 0 ? "不限" : "\(dailyBudgetCredits) 积分").monospacedDigit()
            }
        }
        Stepper(value: $bookBudgetCredits, in: 0...10000000, step: 50000) {
            LabeledContent("整本书上限") {
                Text(bookBudgetCredits == 0 ? "不限" : "\(bookBudgetCredits) 积分").monospacedDigit()
            }
        }
        Text("发起前先预估费用：单次预估超上限、或今日/本月/本书累计将超上限，都会拦下不发请求。整本书按同一份资料的累计花费算。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        Stepper(value: $balanceRecordCredits, in: 0...100000000, step: 100000) {
            LabeledContent("记录的剩余额度") {
                Text(balanceRecordCredits == 0 ? "未记录" : "\(balanceRecordCredits) 积分").monospacedDigit()
            }
        }
        Button {
            balanceRecordAt = Date().timeIntervalSince1970
        } label: {
            Label("把上面额度记为现在余额", systemImage: "wallet.pass")
        }
        if balanceRecordAt > 0 {
            Text("余额记录于 \(Date(timeIntervalSince1970: balanceRecordAt).formatted(date: .abbreviated, time: .shortened))，之后花费以账本估算扣减，实际以服务商为准。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var ledgerEntries: [AILedgerEntry] {
            return ledgerLogs.map { log in
                AILedgerEntry(
                    modelName: log.modelName, purpose: log.purpose,
                    success: log.success, cacheHit: log.cacheHit,
                    promptTokens: log.promptTokens ?? 0,
                    completionTokens: log.completionTokens ?? 0,
                    cachedTokens: log.cachedTokens, cachedKnown: log.cachedKnown,
                    costCredits: log.cacheHit ? 0 : AIService.estimatedCostCredits(
                        model: log.modelName,
                        usage: AIUsageInfo(promptTokens: log.promptTokens ?? 0,
                                           completionTokens: log.completionTokens ?? 0,
                                           estimated: log.tokenEstimated,
                                           cachedTokens: log.cachedTokens)),
                    costState: log.costState)
            }
    }

    private var ledgerSummary: AILedgerSummary {
        AILedgerEntry.summarize(ledgerEntries)
    }

    @ViewBuilder
    private var ledgerSection: some View {
        Section("费用账本（最近 30 条）") {
            let summary = ledgerSummary
            LabeledContent("本地缓存命中率") {
                Text(summary.total == 0 ? "暂无" : "\(Int((summary.cacheHitRate * 100).rounded()))%（\(summary.cacheHitCount)/\(summary.total)）")
                    .monospacedDigit()
            }
            LabeledContent("费用待核实") { Text("\(summary.unknownCostCount) 条").monospacedDigit() }
            LabeledContent("提示缓存无法确认") { Text("\(summary.cachedUnknownCount) 条").monospacedDigit() }
            Button {
                faultMessage = "模拟自检（不收费）："
                    + AIFaultOutcome.faultSummary(AIFaultOutcome.simulateFaults())
                    + "。真机断网/限流等场景仍待集中验收。"
            } label: {
                Label("接口故障模拟自检（60 场景）", systemImage: "stethoscope")
            }
            if !faultMessage.isEmpty {
                Text(faultMessage).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(ledgerLogs) { log in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(log.modelName.isEmpty ? "未知模型" : log.modelName)
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(log.costState.isEmpty ? (log.cacheHit ? "缓存命中" : (log.success ? "已确认" : "失败")) : log.costState)
                            .font(.caption)
                            .foregroundStyle(log.costState == "待核实" ? Color.orange : Color.secondary)
                    }
                    Text("\(log.usedAt.formatted(date: .abbreviated, time: .shortened)) · \(log.purpose)\(log.endpointName.isEmpty ? "" : " · \(log.endpointName)")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("输入 \(log.promptTokens ?? 0) · 输出 \(log.completionTokens ?? 0)\(log.tokenEstimated ? "（估算）" : "") · \(AILedgerEntry.cachedLabel(AILedgerEntry(modelName: log.modelName, purpose: log.purpose, success: log.success, cacheHit: log.cacheHit, promptTokens: log.promptTokens ?? 0, completionTokens: log.completionTokens ?? 0, cachedTokens: log.cachedTokens, cachedKnown: log.cachedKnown, costCredits: nil, costState: log.costState)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            if ledgerLogs.isEmpty {
                Text("还没有 AI 调用记录。用一次问 AI 后这里会出现明细。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func endpointEditor(index: Int, endpoint: AIEndpoint) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(index == 0 ? "第 1 优先（主线路）" : "第 \(index + 1) 优先（备用）")
                    .font(.subheadline.weight(.semibold))
                if activeEndpoint?.id == endpoint.id {
                    Text("当前使用")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.green.opacity(0.2)))
                        .foregroundStyle(.green)
                }
                Spacer()
                Text(AIService.endpointStatusText(id: endpoint.id))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("线路名称", text: binding(for: endpoint.id, \.name))
            TextField("接口地址 https://…", text: binding(for: endpoint.id, \.baseURL))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("这条线路的 API 密钥", text: keyBinding(for: endpoint.id))
            HStack(spacing: 12) {
                Button {
                    testEndpoint(endpoint)
                } label: {
                    if testingEndpointId == endpoint.id {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("测试中…")
                        }
                    } else {
                        Label("测连接", systemImage: "bolt.horizontal.circle")
                    }
                }
                .disabled(testingEndpointId != nil)
                Button {
                    moveEndpoint(from: index, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(index == 0)
                .accessibilityLabel("上移提高优先级")
                Button {
                    moveEndpoint(from: index, by: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .disabled(index >= endpoints.count - 1)
                .accessibilityLabel("下移降低优先级")
                Spacer()
                if endpoints.count > 1 {
                    Button(role: .destructive) {
                        deleteEndpoint(endpoint)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            .buttonStyle(.borderless)
            if let message = testMessages[endpoint.id], !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(testSucceeded[endpoint.id] == true ? Color.green : Color.red)
            }
        }
        .padding(.vertical, 4)
    }

    private func binding(for id: String, _ keyPath: WritableKeyPath<AIEndpoint, String>) -> Binding<String> {
        Binding(
            get: { endpoints.first(where: { $0.id == id })?[keyPath: keyPath] ?? "" },
            set: { newValue in
                if let idx = endpoints.firstIndex(where: { $0.id == id }) {
                    endpoints[idx][keyPath: keyPath] = newValue
                }
            }
        )
    }

    private func keyBinding(for id: String) -> Binding<String> {
        Binding(
            get: { endpointKeys[id] ?? "" },
            set: { endpointKeys[id] = $0 }
        )
    }

    private func loadAll() {
        endpoints = AIEndpointStore.loadEndpoints()
        var keys: [String: String] = [:]
        for endpoint in endpoints {
            keys[endpoint.id] = AIEndpointStore.key(for: endpoint)
        }
        endpointKeys = keys
        lightKey = KeychainHelper.read(for: AISettingsKeys.lightAPIKey) ?? ""
        lightKeySaved = !lightKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let active = activeEndpoint {
            fetchedModels = AIModelCatalog.cachedModels(forBase: active.baseURL)
            if !fetchedModels.isEmpty, let at = AIModelCatalog.cachedAt(forBase: active.baseURL) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = "M月d日 HH:mm"
                fetchMessage = "已缓存 \(fetchedModels.count) 个模型（\(formatter.string(from: at))拉取），点刷新可更新。"
                fetchSucceeded = true
            }
        }
        routeLabel = AIService.currentRouteLabel()
        refreshCost()
    }

    private func refreshCost() {
        ledgerLogs = database.aiLedgerLogs(limit: 30)
        monthCost = database.aiMonthCostAndCached()
        aiUsage = database.aiUsageThisMonth()
        tokenTotals = database.aiTokenTotalsThisMonth()
    }

    @discardableResult
    private func saveEndpoints(showMessage: Bool) -> Bool {
        for endpoint in endpoints {
            let base = endpoint.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty && !AIEndpointStore.isValidBaseURL(base) {
                if showMessage {
                    saveMessage = "「\(endpoint.name)」地址不对：必须以 https:// 开头，请改好再保存。"
                }
                return false
            }
        }
        let cleaned = endpoints.map { endpoint -> AIEndpoint in
            var e = endpoint
            e.name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if e.name.isEmpty { e.name = "线路" }
            e.baseURL = AIEndpointStore.normalizedBase(e.baseURL)
            if e.baseURL.isEmpty { e.baseURL = AIService.defaultBaseURL }
            return e
        }
        endpoints = cleaned
        AIEndpointStore.saveEndpoints(cleaned)
        routeLabel = AIService.currentRouteLabel()
        return true
    }

    private func saveAll() {
        guard saveEndpoints(showMessage: true) else { return }
        var allSaved = true
        for endpoint in endpoints {
            if !AIEndpointStore.saveKey(endpointKeys[endpoint.id] ?? "", for: endpoint) {
                allSaved = false
            }
        }
        // 旧单密钥同步主线路，保持旧版本语义
        if let first = endpoints.first {
            _ = KeychainHelper.save(endpointKeys[first.id] ?? "", for: AISettingsKeys.apiKey)
        }
        saveMessage = allSaved ? "线路与密钥已保存。" : "有密钥没保存成功，请重试。"
        routeLabel = AIService.currentRouteLabel()
    }

    private func moveEndpoint(from index: Int, by offset: Int) {
        let target = index + offset
        guard endpoints.indices.contains(index), endpoints.indices.contains(target) else { return }
        endpoints.swapAt(index, target)
        saveEndpoints(showMessage: false)
        saveMessage = "顺序已调整，越靠前越优先。"
    }

    private func deleteEndpoint(_ endpoint: AIEndpoint) {
        AIEndpointStore.deleteKey(for: endpoint)
        endpoints.removeAll(where: { $0.id == endpoint.id })
        endpointKeys.removeValue(forKey: endpoint.id)
        saveEndpoints(showMessage: false)
        saveMessage = "已删除「\(endpoint.name)」。"
    }

    private func config(for endpoint: AIEndpoint) -> AIConfig {
        AIConfig(baseURL: endpoint.baseURL,
                 apiKey: endpointKeys[endpoint.id] ?? "",
                 model: modelName,
                 lightModel: lightModelName,
                 lightAPIKey: lightKey,
                 streaming: streamingEnabled,
                 autoRouting: autoRoutingEnabled,
                 monthlyBudgetCredits: monthlyBudgetCredits,
                 endpointId: endpoint.id,
                 endpointName: endpoint.name)
    }

    private func testEndpoint(_ endpoint: AIEndpoint) {
        guard saveEndpoints(showMessage: true) else { return }
        _ = AIEndpointStore.saveKey(endpointKeys[endpoint.id] ?? "", for: endpoint)
        guard let fresh = endpoints.first(where: { $0.id == endpoint.id }) else { return }
        testingEndpointId = endpoint.id
        testMessages[endpoint.id] = ""
        Task { @MainActor in
            do {
                let reply = try await AIService.testConnection(config: config(for: fresh))
                testSucceeded[endpoint.id] = true
                testMessages[endpoint.id] = "连接成功，模型回复：\(reply)"
            } catch {
                testSucceeded[endpoint.id] = false
                testMessages[endpoint.id] = "连接失败：\(chineseErrorMessage(error))"
            }
            testingEndpointId = nil
            routeLabel = AIService.currentRouteLabel()
        }
    }

    private func refreshModels() {
        guard saveEndpoints(showMessage: true) else { return }
        guard let active = activeEndpoint,
              let fresh = endpoints.first(where: { $0.id == active.id }) else {
            fetchSucceeded = false
            fetchMessage = "还没有可用线路，先填地址和密钥。"
            return
        }
        _ = AIEndpointStore.saveKey(endpointKeys[fresh.id] ?? "", for: fresh)
        isFetchingModels = true
        fetchMessage = ""
        Task { @MainActor in
            do {
                let models = try await AIService.fetchModels(config: config(for: fresh))
                fetchedModels = models
                fetchSucceeded = true
                fetchMessage = "拉取成功：这条线路可用 \(models.count) 个模型，已缓存。主/轻量/语音列表里都能选。"
            } catch {
                // 失败兜底：缓存优先，其次内置预设，界面明说
                let cached = AIModelCatalog.cachedModels(forBase: fresh.baseURL)
                fetchedModels = cached
                fetchSucceeded = false
                fetchMessage = cached.isEmpty
                    ? "拉取失败（\(chineseErrorMessage(error))），已用内置预设列表兜底。"
                    : "拉取失败（\(chineseErrorMessage(error))），已用上次缓存的 \(cached.count) 个模型兜底。"
            }
            isFetchingModels = false
            routeLabel = AIService.currentRouteLabel()
        }
    }
}

/// 模型选择列表：收藏置顶 + 内置预设 + 拉取列表合并去重，
/// 价格只标价格表里有的，未知模型明说无参考价。
struct AIModelListView: View {
    let title: String
    let presets: [AIModelPreset]
    let fetched: [String]
    @Binding var selection: String
    var allowAuto: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var favoritesVersion = 0

    private var options: [AIModelOption] {
        _ = favoritesVersion
        return AIModelCatalog.options(presets: presets, fetched: fetched)
    }

    var body: some View {
        List {
            if allowAuto {
                Button {
                    selection = ""
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动（快速）").foregroundStyle(.primary)
                            Text("轻量模型优先").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selection.isEmpty {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            ForEach(options) { option in
                HStack(spacing: 10) {
                    Button {
                        selection = option.name
                        dismiss()
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.name)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Text((option.priceLabel ?? "无参考价（价格表里没有，不瞎标）") + " · " + AIModelCapability.capabilityLabel(forModel: option.name))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if option.isFetched {
                                    Text("账号可用").font(.caption2).foregroundStyle(.green)
                                }
                            }
                            Spacer()
                            if selection == option.name {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Button {
                        AIModelCatalog.toggleFavorite(option.name)
                        favoritesVersion += 1
                    } label: {
                        Image(systemName: option.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(option.isFavorite ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(option.isFavorite ? "取消收藏" : "收藏置顶")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
