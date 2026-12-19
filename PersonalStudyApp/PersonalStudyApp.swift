import SwiftUI
import UserNotifications

extension Notification.Name {
    static let pendingImportFile = Notification.Name("pendingImportFile")
}

@main
struct PersonalStudyApp: App {
    @StateObject private var database = AppDatabase()

    init() {
        UNUserNotificationCenter.current().delegate = SageNotificationDelegate.shared
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(database)
                .task {
                    // 打开 App 补算：逾期/到期统计 + 提醒刷新（通知兜底，不依赖推送送达）
                    _ = CatchUpService.run(database: database)
                    // 续跑上次被杀进程/锁屏打断的整理/分析/建库任务（幂等，不重复入库扣费）
                    AgentCenter.shared.resumePendingTasks(database: database)
                    // 端侧语义索引增量对账（后台低优先级，只算新增/改动分块）
                    EmbeddingIndexer.shared.schedule(database: database, delaySeconds: 3)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        _ = CatchUpService.run(database: database)
                    }
                }
                .onChange(of: database.dataVersion) { _, _ in
                    // 新入库/编辑后防抖重算受影响分块，不卡 UI
                    EmbeddingIndexer.shared.schedule(database: database)
                }
                .onOpenURL { url in
                    // 系统分享/「用学习打开」导入：先拷进沙盒，再通知资料页打开导入表单
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    let fm = FileManager.default
                    guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
                    let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
                    try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
                    let dest = inbox.appendingPathComponent(url.lastPathComponent)
                    try? fm.removeItem(at: dest)
                    do {
                        try fm.copyItem(at: url, to: dest)
                        NotificationCenter.default.post(name: .pendingImportFile, object: dest)
                    } catch {
                        // 拷贝失败不崩溃，用户可改用资料页「从文件导入」；
                        // S00：落失败记录，事后可查是哪一步出的问题
                        DiagnosticLog.record(database: database,
                                             taskId: DiagnosticLog.newTaskId(kind: "import"),
                                             stage: "外部文件导入失败：拷贝到沙盒出错",
                                             error: error,
                                             message: "文件《\(url.lastPathComponent)》拷贝失败，可改用资料页「从文件导入」")
                    }
                }
        }
    }
}
