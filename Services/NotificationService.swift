import Foundation
import UserNotifications

/// 本地通知服务：封装权限申请与两类通知（批量命令完成 / 巡检异常）。
///
/// 安全红线：
/// - 通知内容只允许出现计数与时长，绝不包含命令输出、密码、私钥、passphrase 或主机地址；
/// - 服务器名也不进通知正文，避免锁屏预览泄露拓扑信息；
/// - 所有开关统一走 `AppDefaults.Keys`，不做散落字符串。
@MainActor
@Observable
final class NotificationService {
    static let shared = NotificationService()

    private let center = UNUserNotificationCenter.current()
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private init() {}

    // MARK: - 开关

    /// 未注册默认值时也按「开启」处理，与 `AppDefaults.register()` 保持一致。
    private func isEnabled(_ key: String) -> Bool {
        guard let master = UserDefaults.standard.object(forKey: AppDefaults.Keys.notificationsEnabled) as? Bool else {
            return true
        }
        guard master else { return false }
        guard let value = UserDefaults.standard.object(forKey: key) as? Bool else { return true }
        return value
    }

    // MARK: - 权限

    func refreshAuthorizationStatus() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    /// 首次使用时申请权限；已拒绝则直接返回 false，由设置页引导去系统设置。
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        await refreshAuthorizationStatus()
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        default:
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                await refreshAuthorizationStatus()
                return granted
            } catch {
                AppLogger.notification.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
                await refreshAuthorizationStatus()
                return false
            }
        }
    }

    // MARK: - 发送

    /// 批量命令完成摘要。`duration` 为整段耗时秒数。
    func notifyBatchCompletion(succeeded: Int, failed: Int, duration: TimeInterval) {
        guard isEnabled(AppDefaults.Keys.notifyBatchCompletion) else { return }
        let body = String(
            localized: "\(succeeded) succeeded · \(failed) failed · \(Int(duration))s",
            comment: "Batch completion notification body"
        )
        post(identifierPrefix: "batch",
             title: String(localized: "Batch command finished", comment: "Batch completion notification title"),
             body: body)
    }

    /// 巡检异常摘要。只在存在严重异常时调用。
    func notifyHealthAlert(failedCount: Int, checkedCount: Int) {
        guard isEnabled(AppDefaults.Keys.notifyHealthAlerts) else { return }
        let body = String(
            localized: "\(failedCount) of \(checkedCount) servers need attention",
            comment: "Health alert notification body"
        )
        post(identifierPrefix: "health",
             title: String(localized: "Health check found problems", comment: "Health alert notification title"),
             body: body)
    }

    private func post(identifierPrefix: String, title: String, body: String) {
        guard authorizationStatus == .authorized || authorizationStatus == .provisional || authorizationStatus == .ephemeral else {
            // 未获授权时不弹任何东西，也不重试，避免静默失败堆积
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // nil trigger = 立即投递；前台时由系统按 App 状态自行决定是否展示
        let request = UNNotificationRequest(
            identifier: "\(identifierPrefix)-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request) { error in
            if let error {
                AppLogger.notification.error("Local notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
