import Foundation
import UserNotifications
import AppKit

/// 极简通知封装。第一次启动时申请权限,后续按需发送。
/// 对开发期 ad-hoc 签名的 app,如果系统不接受通知,会回退到一个简单的 NSAlert,确保用户看到。
@MainActor
final class NotificationService: NSObject, ObservableObject {
    static let shared = NotificationService()
    private let center = UNUserNotificationCenter.current()
    var privacyHidden = false
    private var requested = false
    /// @Published 之后 AlertsPane 用 @ObservedObject 订阅,系统设置里改完权限
    /// 切回 app 立刻看到 banner 消失。
    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private override init() {
        super.init()
        center.delegate = self
        refreshAuthorizationStatus()

        // 用户去系统设置开/关权限后切回来,自动重查一次
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private nonisolated func handleAppDidBecomeActive() {
        Task { @MainActor in self.refreshAuthorizationStatus() }
    }

    func requestAuthorizationIfNeeded() {
        guard !requested else { return }
        requested = true
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            if let error = error {
                Log.app.warning("notification auth error: \(String(describing: error), privacy: .private)")
            } else {
                Log.app.info("notification auth granted=\(granted, privacy: .public)")
            }
            Task { @MainActor in
                self?.refreshAuthorizationStatus()
            }
        }
    }

    func refreshAuthorizationStatus() {
        center.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.authorizationStatus = settings.authorizationStatus
            }
        }
    }

    /// 发送本地通知。`identifier` 相同会替换前一条。
    /// 如果权限被拒,会落回弹窗,确保用户能看到事件。
    func send(identifier: String, title: String, body: String, sound: Bool = true) {
        let title = privacyHidden ? "PanBar" : title
        let body = privacyHidden ? L("privacy.hidden") : body

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }

        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        center.add(request) { error in
            if error != nil { Log.app.error("notification delivery failed") }
        }

        // 同步检查权限,如果是 denied 就走弹窗 fallback
        center.getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .denied {
                Task { @MainActor in
                    self?.showFallbackAlert(title: title, body: body)
                }
            }
        }
    }

    private func showFallbackAlert(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = privacyHidden ? "PanBar" : "PanBar · \(title)"
        alert.informativeText = (privacyHidden ? L("privacy.hidden") : body) + "\n\n" + L("notification.fallbackHint", comment: "")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("action.ok", comment: ""))
        alert.addButton(withTitle: L("notification.openSettings", comment: ""))
        if alert.runModal() == .alertSecondButtonReturn {
            // 跳到系统通知设置
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// 手动测试用 — 立即发一条 "Hello" 通知。
    func sendTest() {
        send(
            identifier: "panbar.test.\(UUID().uuidString)",
            title: L("notification.test.title", comment: ""),
            body: L("notification.test.body", comment: "")
        )
    }

}

extension NotificationService: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.identifier
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier &&
            (id.hasPrefix(WatchReminder.prefix) || id.hasPrefix("panbar.monitor.") || id == "panbar.research") {
            Task { @MainActor in
                SettingsWindowController.shared.show(pane: .assistant)
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}
extension NotificationService: AlertNotifying {}
