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

enum ReminderService {
    private static let identifier = "daily-review-reminder"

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
        center.removePendingNotificationRequests(withIdentifiers: [identifier])

        var dateComponents = DateComponents()
        dateComponents.hour = hour
        dateComponents.minute = minute

        let content = UNMutableNotificationContent()
        content.title = "今日复习"
        if dueCount > 0 {
            content.body = "有 \(dueCount) 项到期复习（错题+知识点），打开 Sage 开始今日复习。"
        } else {
            content.body = "打开 Sage，看看今天有没有到期复习。"
        }
        content.sound = .default

        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        center.add(request) { _ in }
    }

    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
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
