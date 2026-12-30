import AppKit
import WebKit
import Combine

extension WKWebView {
    /// The overload with a defaulted completion handler can silently return
    /// Void even with "try await". Require a string from the isolated world.
    @MainActor func isolatedString(_ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value):
                    guard let string = value as? String else {
                        continuation.resume(throwing: EastMoneyWeb.Failure.unreadable)
                        return
                    }
                    continuation.resume(returning: string)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// One visible, ephemeral browser per sheet. Only the user interacts with
/// transaction forms. The timer may initiate exactly one GET, for positions.
@MainActor
final class EastMoneyWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    struct Preview {
        let snapshot: EastMoneyWeb.Snapshot
        let review: MainlandPositions.Review
        let readAt: Date
    }

    let browser: WKWebView
    @Published private(set) var opened = false
    @Published private(set) var onPositions = false
    @Published private(set) var busy = false
    @Published private(set) var preview: Preview?
    @Published private(set) var syncing = false
    @Published private(set) var message: String?
    @Published private(set) var warning: String?

    private weak var container: DependencyContainer?
    private var scope: UUID?
    private var changed: (() -> Void)?
    private var grant: EastMoneyWeb.Grant?
    private var nextRead = Date.distantFuture
    private var refreshNavigation: WKNavigation?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var ended = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        browser = WKWebView(frame: .zero, configuration: config)
        super.init()
        browser.navigationDelegate = self
        browser.uiDelegate = self
        browser.allowsBackForwardNavigationGestures = false
        browser.allowsLinkPreview = false
    }

    func connect(_ container: DependencyContainer, changed: @escaping () -> Void) {
        self.container = container
        scope = container.refresher.snapshot.portfolioID
        self.changed = changed
    }

    func open(_ page: EastMoneyWeb) {
        guard !ended, container?.refresher.privacyHidden == false else { return }
        stop()
        message = nil
        warning = nil
        opened = true
        onPositions = false
        browser.load(URLRequest(url: page.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25))
    }

    func stop(_ reason: String? = nil) {
        generation = UUID()
        task?.cancel()
        task = nil
        busy = false
        preview = nil
        grant = nil
        syncing = false
        refreshNavigation = nil
        nextRead = .distantFuture
        warning = reason
        message = nil
    }

    func close() {
        guard !ended else { return }
        ended = true
        stop()
        changed = nil
        browser.navigationDelegate = nil
        browser.uiDelegate = nil
        browser.stopLoading()
        browser.loadHTMLString("", baseURL: nil)
    }

    private var permitted: Bool {
        guard !ended, let container, !container.refresher.privacyHidden, let scope else { return false }
        return container.refresher.snapshot.portfolioID == scope && container.refresher.snapshot.baseCurrency == .cny
    }

    private var readable: Bool {
        permitted && onPositions && !browser.isLoading && browser.hasOnlySecureContent && EastMoneyWeb.canRead(browser.url)
    }

    func tick() {
        if let preview, Date().timeIntervalSince(preview.readAt) > 60 {
            stop(L("web.stale"))
            return
        }
        guard let grant else { return }
        do {
            let now = Date()
            try grant.validate(at: now)
            guard permitted else { throw EastMoneyWeb.Failure.changed }
            guard refreshNavigation == nil else { return }
            guard readable else { throw EastMoneyWeb.Failure.unavailable }
            guard !busy, now >= nextRead else { return }
            // Always a new public page navigation, never reload a previous POST.
            nextRead = .distantFuture
            refreshNavigation = browser.load(URLRequest(url: EastMoneyWeb.positions.url,
                                                       cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
            if refreshNavigation == nil { throw EastMoneyWeb.Failure.unavailable }
        } catch { stop(error.localizedDescription) }
    }

    private func sample(_ token: UUID) async throws -> EastMoneyWeb.Snapshot {
        guard token == generation, readable, !Task.isCancelled else { throw EastMoneyWeb.Failure.changed }
        let json = try await browser.isolatedString(EastMoneyWeb.readPositions)
        guard token == generation, readable, !Task.isCancelled, !json.isEmpty else { throw EastMoneyWeb.Failure.unreadable }
        return try EastMoneyWeb.Snapshot(json: json)
    }

    enum Action { case inspect, apply(continuous: Bool), refresh }

    func read(_ action: Action) {
        guard !busy, readable else { stop(L("web.unreadable")); return }
        let token = generation
        warning = nil
        busy = true
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var first: EastMoneyWeb.Snapshot?
                // Wait for a freshly navigated page's asynchronous table to settle.
                for i in 0..<8 {
                    do {
                        first = try await self.sample(token)
                        break
                    } catch {
                        guard case .refresh = action, i < 7, self.generation == token, self.readable else { throw error }
                        try await Task.sleep(nanoseconds: 750_000_000)
                    }
                }
                try await Task.sleep(nanoseconds: 600_000_000)
                let snapshot = try await self.sample(token)
                guard first == snapshot, let container = self.container, self.generation == token,
                      self.readable else { throw EastMoneyWeb.Failure.changed }
                try self.accept(snapshot, action: action, store: container.portfolios)
                self.busy = false
                self.task = nil
            } catch {
                guard token == self.generation, !Task.isCancelled else { return }
                // Avoid displaying WebKit errors containing a redirect URL.
                self.stop((error as? LocalizedError)?.errorDescription ?? L("web.unreadable"))
            }
        }
    }

    private func accept(_ snapshot: EastMoneyWeb.Snapshot, action: Action, store: PortfolioRepository) throws {
        let now = Date()
        let count: Int
        switch action {
        case .inspect:
            guard grant == nil else { throw EastMoneyWeb.Failure.changed }
            let data = try store.loadPortfolio()
            guard let account = data.portfolio, account.id == scope else { throw EastMoneyWeb.Failure.changed }
            let review = try MainlandPositions.Review(snapshot.positions, account: account, holdings: data.holdings)
            preview = Preview(snapshot: snapshot, review: review, readAt: now)
            message = nil
            return
        case .apply(let continuous):
            guard let preview, preview.snapshot == snapshot, preview.review.account.id == scope,
                  (0...60).contains(now.timeIntervalSince(preview.readAt)), !continuous || snapshot.mask != nil
            else { throw EastMoneyWeb.Failure.changed }
            count = preview.review.changeCount
            let saved = try store.applyPositions(preview.review)
            self.preview = nil
            if continuous {
                grant = try EastMoneyWeb.Grant(snapshot: snapshot, account: preview.review.account, saved: saved, now: now)
                syncing = true
            }
        case .refresh:
            guard var current = grant, current.account.id == scope else { throw EastMoneyWeb.Failure.changed }
            count = try current.update(snapshot, at: now, save: store.applyPositions)
            grant = current
        }
        nextRead = now.addingTimeInterval(60)
        message = String(format: L("web.updated"), now.formatted(date: .omitted, time: .standard), count)
        if count > 0 { changed?() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !ended, action.targetFrame != nil, EastMoneyWeb.allows(action.request.url),
              !action.shouldPerformDownload else {
            decisionHandler(.cancel)
            if !ended { stop(L("web.blocked")) }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard !ended, EastMoneyWeb.allows(response.response.url), response.canShowMIMEType,
              let http = response.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            decisionHandler(.cancel)
            if !ended { stop(L("web.unavailable")) }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onPositions = false
        guard let refreshNavigation, navigation === refreshNavigation else {
            stop(syncing || preview != nil ? L("web.stopped") : nil)
            return
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !ended else { return }
        onPositions = EastMoneyWeb.canRead(webView.url) && webView.hasOnlySecureContent
        if let refreshNavigation, navigation === refreshNavigation {
            self.refreshNavigation = nil
            guard readable, grant != nil else { stop(L("web.stopped")); return }
            read(.refresh)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onPositions = false
        stop(L("web.unavailable"))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        onPositions = false
        stop(L("web.unavailable"))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onPositions = false
        stop(L("web.unavailable"))
    }

    // A site's JavaScript confirmation is never answered automatically. A cancel
    // is the safe default, including when the sheet is hidden or detached.
    private func dialog(_ message: String, frame: WKFrameInfo, confirm: Bool) -> Bool {
        guard !ended, frame.isMainFrame, EastMoneyWeb.allows(frame.request.url), EastMoneyWeb.allows(browser.url),
              browser.window?.isVisible == true, container?.refresher.privacyHidden == false else { return false }
        let alert = NSAlert()
        alert.messageText = EastMoneyWeb.host
        alert.informativeText = message
        if confirm { alert.addButton(withTitle: L("action.cancel")) }
        alert.addButton(withTitle: L("web.confirmSite"))
        let result = alert.runModal()
        return confirm && result == .alertSecondButtonReturn && !ended && container?.refresher.privacyHidden == false
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(dialog(message, frame: frame, confirm: true))
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        _ = dialog(message, frame: frame, confirm: false)
        completionHandler()
    }
}
