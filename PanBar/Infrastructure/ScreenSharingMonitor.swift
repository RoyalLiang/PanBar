import AppKit
import Foundation
import CoreGraphics

/// Best effort. Never persist window titles.
@MainActor
final class ScreenSharingMonitor {
    /// 在共享时常见的窗口名关键字(多语言)。
    private static let sharingKeywords: [String] = [
        "Sharing", "Share Screen", "Screen Share",
        "共享", "分享", "屏幕共享", "正在共享",
        "Stop Sharing", "停止共享"
    ]

    private(set) var isSharing: Bool = false
    var onChange: ((Bool) -> Void)?

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        }
        timer?.tolerance = 0.5
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        })
        evaluate()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
    }

    private func evaluate() {
        let sharing = sharingWindow() != nil
        guard sharing != isSharing else { return }
        isSharing = sharing
        onChange?(sharing)
    }

    /// 扫描屏幕上的窗口,看有没有匹配"分享时才会出现的"窗口。
    /// 返回 (owner, name)。
    private func sharingWindow() -> (String, String?)? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let knownOwners: Set<String> = [
            "zoom.us", "zoom", "Microsoft Teams", "Microsoft Teams (work or school)",
            "腾讯会议", "WeMeet", "钉钉", "DingTalk", "飞书", "Lark",
            "Slack", "Webex", "Discord", "Google Meet", "QuickTime Player",
            "Screenshot", "screencapture", "screencaptureui"
        ]
        for info in infos {
            guard let owner = info[kCGWindowOwnerName as String] as? String else { continue }
            // 1) owner 是已知共享 app
            guard knownOwners.contains(owner) else { continue }
            let name = info[kCGWindowName as String] as? String
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            // 2a) 窗口名包含分享关键字
            if let n = name, !n.isEmpty {
                for kw in Self.sharingKeywords where n.localizedCaseInsensitiveContains(kw) {
                    return (owner, n)
                }
            }
            // 2b) 该 app 有窗口处于浮动层(layer > 0,通常是共享 floating bar)
            //     普通应用窗口 layer 是 0
            if layer > 0 {
                return (owner, name)
            }
        }
        return nil
    }
}
