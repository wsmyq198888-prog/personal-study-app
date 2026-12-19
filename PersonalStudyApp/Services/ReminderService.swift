// ReminderService.swift
import Foundation
import UserNotifications

enum ReviewSettingsKeys {
    static let dailyLimit = "review.dailyLimit"
    static let reminderEnabled = "review.reminderEnabled"
    static let reminderHour = "review.reminderHour"
    static let reminderMinute = "review.reminderMinute"
    static let fsrsRetention = "review.fsrsRetention"
    static let dailyMinutes = "review.dailyMinutes"
}

extension Notification.Name {
    static let openTodayTab = Notification.Name("openTodayTab")
}

/// S13 纯逻辑（deepseek-v4-pro 写核心，协调者改文案口径与等号边界）：
/// 未来 7 天逐日一次性计划，首条可带真实到期数，后续不带数量防过期谎报。
enum ReminderCore {
    struct Plan {
        let dayOffset: Int
        let hour: Int
        let minute: Int
        let body: String
        let badge: Int
    }

    static func plans(now: Date, hour: Int, minute: Int, dueToday: Int,
                      days: Int = 7, calendar: Calendar = .current) -> [Plan] {
        guard days > 0 else { return [] }
        let h = min(max(hour, 0), 23)
        let m = min(max(minute, 0), 59)
        let todayAt = calendar.date(bySettingHour: h, minute: m, second: 0, of: now) ?? now
        // 已到或已过今天的提醒时刻就从明天起，避免排一个过去的触发器
        let start = now >= todayAt ? 1 : 0
        return (0..<days).map { i in
            let body: String
            if i == 0 && start == 0 && dueToday > 0 {
                body = "有 \(dueToday) 项到期复习（错题+知识点），打开 Sage 开始今日复习。"
            } else if i == 0 {
                body = "打开 Sage，看看今天有没有到期复习。"
            } else {
                body = "打开 Sage，看看今天的到期复习。"
            }
            return Plan(dayOffset: start + i, hour: h, minute: m, body: body,
                        badge: (i == 0 && start == 0) ? max(dueToday, 0) : 0)
        }
    }
}

/// 前台也展示横幅；点击通知跳「今天」页（S13 唯一链路：收到通知→点击进入今天→开始复习）
final class SageNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SageNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let target = response.notification.request.content.userInfo["target"] as? String
        if target == "today" || response.notification.request.identifier.hasPrefix("daily-review-reminder") {
            await MainActor.run {
                NotificationCenter.default.post(name: .openTodayTab, object: nil)
            }
        }
    }
}

enum ReminderService {
    private static let identifierPrefix = "daily-review-reminder"

    static func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    static func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    static func schedule(hour: Int, minute: Int, dueCount: Int) {
        let center = UNUserNotificationCenter.current()
        cancel()
        let cal = Calendar.current
        for plan in ReminderCore.plans(now: Date(), hour: hour, minute: minute, dueToday: dueCount) {
            guard let day = cal.date(byAdding: .day, value: plan.dayOffset, to: Date()) else { continue }
            var comps = cal.dateComponents([.year, .month, .day], from: day)
            comps.hour = plan.hour
            comps.minute = plan.minute
            let content = UNMutableNotificationContent()
            content.title = "今日复习"
            content.body = plan.body
            content.sound = .default
            content.badge = NSNumber(value: plan.badge)
            content.userInfo = ["target": "today"]
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(
                identifier: "\(identifierPrefix)-\(plan.dayOffset)",
                content: content, trigger: trigger)
            center.add(request) { _ in }
        }
    }

    static func cancel() {
        let center = UNUserNotificationCenter.current()
        // 旧版单条重复提醒与新版逐日计划一并清掉，关通知即全关
        var ids = [identifierPrefix]
        ids += (0...8).map { "\(identifierPrefix)-\($0)" }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func refreshIfEnabled(dueCount: Int) {
        let defaults = UserDefaults.standard
        let enabled = defaults.bool(forKey: ReviewSettingsKeys.reminderEnabled)
        let hour = defaults.object(forKey: ReviewSettingsKeys.reminderHour) as? Int ?? 20
        let minute = defaults.object(forKey: ReviewSettingsKeys.reminderMinute) as? Int ?? 0
        if enabled {
            schedule(hour: hour, minute: minute, dueCount: dueCount)
        } else {
            cancel()
        }
    }
}
