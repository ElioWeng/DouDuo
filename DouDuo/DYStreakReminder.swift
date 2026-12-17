import Foundation
import UserNotifications

/// 续火花提醒：每天到点发一条本地通知，提醒自己去续火花。
/// 只提醒，不自动发送任何消息；点通知打开 App 并切到消息页，由用户自己发。
enum DYStreakReminder {
    static let enabledKey = "douduo_streak_reminder_enabled_v1"
    static let hourKey = "douduo_streak_reminder_hour_v1"
    static let minuteKey = "douduo_streak_reminder_minute_v1"
    static let defaultHour = 20
    static let defaultMinute = 0

    private static let requestID = "douduo.streak.reminder.daily"
    static let openMessagesNotification = Notification.Name("douduo.streak.reminder.openMessages")

    /// 冷启动点通知时消息页还没挂上，先记下，等首页出现时消费
    private(set) static var pendingOpenMessages = false

    private static let delegate = DYStreakReminderDelegate()

    /// App 启动时调用：挂通知代理；提醒开着就按存的时间重排一次（覆盖重装 / 时区变化）
    static func install() {
        UNUserNotificationCenter.current().delegate = delegate
        if UserDefaults.standard.bool(forKey: enabledKey) {
            schedule()
        }
    }

    static var storedHour: Int {
        let d = UserDefaults.standard
        return d.object(forKey: hourKey) == nil ? defaultHour : d.integer(forKey: hourKey)
    }

    static var storedMinute: Int {
        let d = UserDefaults.standard
        return d.object(forKey: minuteKey) == nil ? defaultMinute : d.integer(forKey: minuteKey)
    }

    /// 请求通知权限；返回是否拿到（已授权 / 临时授权都算）
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        @unknown default:
            return false
        }
    }

    /// 按存的开关和时间排 / 取消每日提醒
    static func schedule() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [requestID])
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return }

        let content = UNMutableNotificationContent()
        content.title = "续火花提醒"
        content.body = "到时间了，打开消息页发一条，续上今天的火花。"
        content.sound = .default

        var components = DateComponents()
        components.hour = storedHour
        components.minute = storedMinute
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        center.add(UNNotificationRequest(identifier: requestID, content: content, trigger: trigger))
    }

    static func cancel() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [requestID])
    }

    static func markPendingOpenMessages() {
        pendingOpenMessages = true
        NotificationCenter.default.post(name: openMessagesNotification, object: nil)
    }

    @discardableResult
    static func consumePendingOpenMessages() -> Bool {
        defer { pendingOpenMessages = false }
        return pendingOpenMessages
    }
}

private final class DYStreakReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    /// App 在前台时也把提醒弹出来
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// 点通知：切到消息页
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        await MainActor.run { DYStreakReminder.markPendingOpenMessages() }
    }
}
