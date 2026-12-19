import SwiftUI

extension Notification.Name {
    static let pendingImportFile = Notification.Name("pendingImportFile")
}

@main
struct PersonalStudyApp: App {
    @StateObject private var database = AppDatabase()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(database)
                .task {
                    // 启动时按最新到期数量刷新每日复习提醒文案
                    ReminderService.refreshIfEnabled(dueCount: database.todayStats().dueCount)
                    // 端侧语义索引增量对账（后台低优先级，只算新增/改动分块）
                    EmbeddingIndexer.shared.schedule(database: database, delaySeconds: 3)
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
                        // 拷贝失败不崩溃，用户可改用资料页「从文件导入」
                    }
                }
        }
    }
}
