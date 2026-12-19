import SwiftUI
import UIKit
import UserNotifications

// MARK: - 阶段4：可选第三方服务设置 / 通知验证引导 / 后台补算说明

struct ThirdPartySettingsView: View {
    var body: some View {
        Form {
            Section {
                Text("这里是预留接口，默认全部关闭、默认离线。不填、不开，任何功能都不受影响：朗读用 Kokoro 真人包/系统声音，检索用端侧语义。填了地址和密钥只代表配置保存好并能测连接，本版实际仍走端侧，正式启用云端会单独说明费用和隐私后再打开。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(OptionalServiceKind.allCases, id: \.rawValue) { kind in
                ThirdPartyKindSection(kind: kind)
            }
            Section("隐私说明") {
                Text("只有你主动打开并正式启用后，数据才会发往你填的地址：云 TTS 发要朗读的讲解文字，云向量发要检索的文字片段。密钥只存手机钥匙串，不进备份、不进诊断日志。地址强制 https。关掉开关即回到全程离线。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("可选第三方服务")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

struct ThirdPartyKindSection: View {
    let kind: OptionalServiceKind
    @State private var enabled = false
    @State private var baseURL = ""
    @State private var modelName = ""
    @State private var apiKey = ""
    @State private var statusText = ""
    @State private var testing = false
    @State private var savedNote = ""

    var body: some View {
        Section(kind.title) {
            Toggle("启用预留配置", isOn: $enabled)
            TextField("服务地址，如 https://example.com/v1", text: $baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField(kind == .cloudTTS ? "音色/模型名（可选）" : "嵌入模型名（可选）", text: $modelName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("密钥（只存钥匙串）", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 10) {
                Button("保存配置") { save() }
                    .buttonStyle(.borderedProminent)
                Button(testing ? "测试中…" : "测连接") {
                    save()
                    testing = true
                    Task {
                        let result = await OptionalThirdParty.testConnection(kind)
                        await MainActor.run {
                            statusText = result
                            testing = false
                        }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(testing)
            }
            if !savedNote.isEmpty {
                Text(savedNote).font(.footnote).foregroundStyle(.secondary)
            }
            Text(statusText.isEmpty ? OptionalThirdParty.statusText(kind) : statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("回退规则：未启用、配置不对或连接失败，都自动回退\(kind.onDeviceFallbackText)，并在这里明说原因，不会静默失败。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            let config = OptionalThirdParty.load(kind)
            enabled = config.enabled
            baseURL = config.baseURL
            modelName = config.modelName
            apiKey = OptionalThirdParty.apiKey(kind)
        }
    }

    private func save() {
        let config = OptionalServiceConfig(enabled: enabled, baseURL: baseURL, modelName: modelName)
        OptionalThirdParty.save(config, kind: kind)
        let keySaved = OptionalThirdParty.saveAPIKey(apiKey, kind: kind)
        if enabled, let error = OptionalThirdParty.validationError(config) {
            savedNote = "已保存，但配置还不能用：\(error)。当前回退\(kind.onDeviceFallbackText)。"
        } else {
            savedNote = keySaved ? "已保存。" : "配置已保存，但密钥写入钥匙串失败，请重试。"
        }
        statusText = OptionalThirdParty.statusText(kind)
    }
}

// MARK: - 通知验证引导（三场景自测）

enum NotificationTestStore {
    private static let key = "notification.test.results.v1"

    static func results() -> [String: Bool] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Bool]) ?? [:]
    }

    static func setResult(_ scenario: String, passed: Bool) {
        var dict = results()
        dict[scenario] = passed
        UserDefaults.standard.set(dict, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

struct NotificationGuideView: View {
    @State private var authText = "正在读取通知权限…"
    @State private var results: [String: Bool] = [:]
    @State private var note = ""

    private let scenarios: [(id: String, title: String, steps: String)] = [
        ("lock", "场景一：锁屏", "点「2分钟后发测试通知」，立刻锁屏放下手机。2 分钟后看锁屏有没有弹出 Sage 的测试通知。"),
        ("killed", "场景二：杀后台", "点「2分钟后发测试通知」，从后台把 Sage 划掉杀掉。2 分钟后看通知有没有弹出（不要提前打开 Sage）。"),
        ("restart", "场景三：重启手机", "点「2分钟后发测试通知」后立刻重启手机，重启后不要打开 Sage，等满 2 分钟看通知有没有弹出。")
    ]

    var body: some View {
        Form {
            Section("先确认权限") {
                LabeledContent("通知权限") {
                    Text(authText).foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        let granted = await ReminderService.requestAuthorization()
                        await refreshAuth()
                        note = granted ? "权限已开，可以开始三场景自测。" : "权限没开：去 iPhone 设置 → 通知 → Sage 打开「允许通知」。"
                    }
                } label: {
                    Label("请求通知权限", systemImage: "bell.badge")
                }
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("打开系统设置", systemImage: "gearshape")
                }
                if !note.isEmpty {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(scenarios, id: \.id) { scenario in
                Section(scenario.title) {
                    Text(scenario.steps)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        scheduleTest(scenario: scenario)
                    } label: {
                        Label("2分钟后发测试通知", systemImage: "timer")
                    }
                    HStack(spacing: 10) {
                        Button("弹出了（通过）") {
                            NotificationTestStore.setResult(scenario.id, passed: true)
                            results = NotificationTestStore.results()
                        }
                        .buttonStyle(.bordered)
                        Button("没弹出（未通过）") {
                            NotificationTestStore.setResult(scenario.id, passed: false)
                            results = NotificationTestStore.results()
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        if let passed = results[scenario.id] {
                            Text(passed ? "已通过" : "未通过")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(passed ? Color.green : Color.red)
                        } else {
                            Text("未测").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("做不到的，明说") {
                Text("自签 App 没有服务器推送：手机关机、系统清理、专注模式拦截时，本地通知可能延迟或不弹，这一点无法根治。通知只做提醒，不做唯一入口：打开 Sage 时会自动补算到期/逾期，简报和角标会明说欠了多少，不会因为通知没弹就漏复习。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    BackgroundExplainView()
                } label: {
                    Label("后台与补算说明", systemImage: "arrow.triangle.2.circlepath")
                }
                if !results.isEmpty {
                    Button(role: .destructive) {
                        NotificationTestStore.clear()
                        results = [:]
                    } label: {
                        Label("清空自测记录", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("通知验证引导")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            results = NotificationTestStore.results()
            Task { await refreshAuth() }
        }
    }

    private func refreshAuth() async {
        let status = await ReminderService.authorizationStatus()
        let text: String
        switch status {
        case .authorized, .provisional, .ephemeral: text = "已允许"
        case .denied: text = "已拒绝（去系统设置打开）"
        case .notDetermined: text = "还没问过"
        @unknown default: text = "未知状态"
        }
        await MainActor.run { authText = text }
    }

    private func scheduleTest(scenario: (id: String, title: String, steps: String)) {
        Task {
            let granted = await ReminderService.requestAuthorization()
            await refreshAuth()
            guard granted else {
                await MainActor.run {
                    note = "通知权限没开，先按上面打开权限再测。"
                }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Sage 通知自测"
            content.body = "\(scenario.title)：如果你看到这条，说明这个场景通知能弹。回 Sage 点「弹出了（通过）」。"
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 120, repeats: false)
            let request = UNNotificationRequest(identifier: "sage-notify-test-\(scenario.id)",
                                                content: content, trigger: trigger)
            do {
                try await UNUserNotificationCenter.current().add(request)
                await MainActor.run {
                    note = "\(scenario.title)测试通知已排好，2 分钟后发。按上面步骤操作，不要提前打开 Sage（场景一锁屏即可）。"
                }
            } catch {
                await MainActor.run {
                    note = "排测试通知失败：\(chineseErrorMessage(error))"
                }
            }
        }
    }
}

// MARK: - 后台与补算说明

struct BackgroundExplainView: View {
    var body: some View {
        Form {
            Section("明确做不到") {
                Text("自签 App 不能后台常驻思考、不能自己定时醒来干活、没有服务器推送。iOS 后台刷新由系统决定时机，自签下更不可靠，所以 Sage 不把后台当主路径，也不在界面上承诺后台能干完。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("实际怎么补算") {
                Label("打开 App 或回前台时增量补算：只算上次打开后新增/变更的资料和错题，进度可见、可取消，不卡首屏。", systemImage: "arrow.clockwise")
                    .font(.footnote)
                Label("任务持久化队列：每个任务有唯一 id、幂等键和状态（待跑/跑中/等你回答/完成/失败），杀进程后重启自动续跑，不重复入库、不重复扣费。", systemImage: "list.bullet.rectangle")
                    .font(.footnote)
                Label("本地通知把你叫回来，你点开即触发补算；今日简报如实说逾期多少、补算了什么。", systemImage: "bell")
                    .font(.footnote)
                Label("到期角标和简报是兜底：通知没弹也不会漏，打开就知道欠多少。", systemImage: "exclamationmark.circle")
                    .font(.footnote)
            }
            Section("你能做的") {
                Text("每天打开一次 Sage 停留几十秒，补算和提醒刷新就完成了。导入大批资料后别立刻杀 App，等进度走完；真杀了也不怕，下次打开自动续跑。通知是否靠谱，按「通知验证引导」三场景测一次就知道。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    NotificationGuideView()
                } label: {
                    Label("去做通知三场景自测", systemImage: "bell.badge")
                }
            }
        }
        .navigationTitle("后台与补算说明")
        .navigationBarTitleDisplayMode(.inline)
    }
}
