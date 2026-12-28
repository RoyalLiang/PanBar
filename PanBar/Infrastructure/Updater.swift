import Foundation
import AppKit

/// Compare the installed version with the latest release. Downloads open in the browser.
@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    /// 给 UI 用:正在请求 GitHub API 期间为 true,可以显示 spinner / 禁用按钮。
    @Published private(set) var isChecking: Bool = false

    private override init() {
        super.init()
    }

    /// 用户点「检查更新」时调。带 UI:成功显示「有更新可用」或「已是最新」,
    /// 失败显示错误。
    func checkForUpdates() {
        checkForUpdates(silent: false)
    }

    /// app 启动后台静默检查。有更新才弹窗,没更新或失败都安静。
    /// Debug 构建跳过 —— 本地版本常常落后于 release tag,每次 make run 都弹很烦。
    func checkInBackground() {
        #if DEBUG
        return
        #else
        checkForUpdates(silent: true)
        #endif
    }

    private func checkForUpdates(silent: Bool) {
        guard !isChecking else { return }   // 防止快速重复点击
        isChecking = true
        Task { [weak self] in
            guard let self = self else { return }
            defer {
                Task { @MainActor [weak self] in self?.isChecking = false }
            }
            do {
                if let release = try await self.fetchLatestRelease() {
                    self.handleResult(release: release, silent: silent)
                } else if !silent {
                    self.showAlreadyLatest()
                }
            } catch {
                Log.app.warning("update check failed: \(String(describing: error), privacy: .private)")
                if !silent {
                    self.showError(error)
                }
            }
        }
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let htmlUrl: String
        let body: String?
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlUrl = "html_url"
            case body
        }
    }

    private func fetchLatestRelease() async throws -> GitHubRelease? {
        let url = URL(string: "https://api.github.com/repos/\(AppVersion.repository)/releases/latest")!
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // 加 timeout,避免用户网络挂时一直转圈
        req.timeoutInterval = 10
        let (data, response) = try await NetworkConfig.sharedSession.data(for: req)
        // GitHub has no /latest entry until the first non-prerelease is published.
        if (response as? HTTPURLResponse)?.statusCode == 404, AppVersion.releaseTag != AppVersion.short {
            return nil
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "Updater", code: code, userInfo: [
                NSLocalizedDescriptionKey: "GitHub API returned \(code)"
            ])
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    @MainActor
    private func handleResult(release: GitHubRelease, silent: Bool) {
        let latest = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = AppVersion.short
        let comparison = compareSemver(current, latest)
        if comparison > 0 || (comparison == 0 && AppVersion.releaseTag == current) {
            // 已是最新或更新(开发版可能比 release 高),静默检查不打扰
            if !silent {
                showAlreadyLatest()
            }
            return
        }
        showUpdateAvailable(current: AppVersion.releaseTag, latest: latest, release: release)
    }

    @MainActor
    private func showUpdateAvailable(current: String, latest: String, release: GitHubRelease) {
        let alert = NSAlert()
        alert.messageText = String(format: L("update.available.title", comment: ""), latest)
        var body = String(format: L("update.available.body", comment: ""), current, latest)
        if let notes = release.body, !notes.isEmpty {
            // 取前几行作为预览,完整 release notes 在网页
            let lines = notes.split(separator: "\n").prefix(8).joined(separator: "\n")
            body += "\n\n" + lines
        }
        alert.informativeText = body
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("update.action.download", comment: ""))
        alert.addButton(withTitle: L("update.action.later", comment: ""))
        if alert.runModal() == .alertFirstButtonReturn {
            if release.htmlUrl.hasPrefix(AppVersion.homepage.absoluteString + "/releases/"),
               let url = URL(string: release.htmlUrl) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @MainActor
    private func showAlreadyLatest() {
        let alert = NSAlert()
        alert.messageText = L("update.uptodate.title", comment: "")
        alert.informativeText = String(format: L("update.uptodate.body", comment: ""), AppVersion.releaseTag)
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("action.ok", comment: ""))
        alert.runModal()
    }

    @MainActor
    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L("update.error.title", comment: "")
        alert.informativeText = L("update.error.body", comment: "") + "\n\n" + error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("action.ok", comment: ""))
        alert.runModal()
    }

    /// 比较 semver 风格的版本号。返回 -1 / 0 / 1。
    /// 非数字部分(如 "0.2.1-beta")按字符串排序兜底。
    private func compareSemver(_ a: String, _ b: String) -> Int {
        let pa = a.split(separator: ".").map { String($0) }
        let pb = b.split(separator: ".").map { String($0) }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let av = i < pa.count ? pa[i] : "0"
            let bv = i < pb.count ? pb[i] : "0"
            if let ai = Int(av), let bi = Int(bv) {
                if ai < bi { return -1 }
                if ai > bi { return 1 }
            } else {
                if av < bv { return -1 }
                if av > bv { return 1 }
            }
        }
        return 0
    }
}
