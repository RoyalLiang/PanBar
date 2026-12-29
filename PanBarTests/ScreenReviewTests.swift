#if canImport(AppKit) && !SWIFT_PACKAGE
import AppKit
import SwiftUI
import XCTest
@testable import PanBar

/// Opt-in on an ephemeral runner only. Render the hosted view (not the desktop)
/// and never read the real app's database or a user's portfolio.
final class ScreenReviewTests: XCTestCase {
    @MainActor func testRenderScreens() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let output = root.appendingPathComponent("build/screen-review")
        guard FileManager.default.fileExists(atPath: output.appendingPathComponent("enabled").path) else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let deps = try DependencyContainer(databasePath: dir.appendingPathComponent("ui.sqlite").path)
        let nav = SettingsNavigation()
        let f = ResearchFixture()
        let symbol = f.symbol
        let other = SymbolID(code: "300750", market: .a)
        try deps.holdingsRepo.upsert(Holding(symbol: symbol, name: "贵州茅台", quantity: 200, costPrice: 101))
        try deps.watchlistRepo.upsert(WatchItem(symbol: other, name: "宁德时代"))
        try deps.alertsRepo.upsert(Alert(symbol: symbol, name: "贵州茅台", condition: .priceAbove, threshold: 125))
        try await deps.quoteCacheRepo.upsertMany([symbol: quote(symbol), other: quote(other, price: 111)])
        var sample = try f.sample()
        sample.automatic = true
        try deps.portfolios.select(sample.scope)
        _ = try await deps.portfolios.saveResearch(sample)
        deps.refresher.setOffline(true)
        try await Task.sleep(nanoseconds: 450_000_000)
        let vm = PopoverViewModel(
            refresher: deps.refresher, holdingsRepo: deps.holdingsRepo,
            watchlistRepo: deps.watchlistRepo, settingsRepo: deps.settingsRepo)
        @MainActor func capture<V: View>(
            _ view: V, _ name: String, _ width: CGFloat = 720, _ height: CGFloat = 640,
            dark: Bool = false
        ) async throws {
            let theme: ColorScheme = dark ? .dark : .light
            let body = view.environmentObject(deps.refresher).environmentObject(nav)
                .environmentObject(vm).environmentObject(deps.appearancePrefs)
                .environmentObject(deps.tickerPrefs).environment(\.container, deps)
                .frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, theme)
            let host = NSHostingView(rootView: body)
            let rect = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(
                contentRect: rect, styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.center()
            window.makeKeyAndOrderFront(nil)
            defer {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
            try await Task.sleep(nanoseconds: 450_000_000)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(data.count, 2600, name)
            try data.write(to: output.appendingPathComponent(name + ".png"))
        }

        for pane in SettingsRootView.Pane.allCases where pane.rawValue != "debug" {
            nav.selectedPane = pane
            try await capture(SettingsRootView(), "settings-" + pane.rawValue)
        }
        for tab in PopoverViewModel.Tab.allCases {
            vm.currentTab = tab
            try await capture(PopoverRoot(), "panel-" + tab.rawValue, 400, 520)
        }
        for step in 0...2 {
            try await capture(OnboardingView(container: deps, onComplete: {}, step: step), "intro-\(step)", 520, 400)
        }
        var options = WatchSettings()
        options.profit.enabled = true
        options.focus.enabled = true
        options.monitoring = true
        for section in 1...2 {
            try await capture(
                WatchDesk(assistant: deps.refresher.watchAssistant, tab: section, initial: options)
                    .panBarControls(), "watch-\(section)", 540, 640, dark: section == 2)
        }
        let snap = deps.refresher.snapshot
        try await capture(
            AutomationSheet(snapshot: snap, symbols: [symbol, other], finish: { _ in }),
            "plans", 536, 576, dark: true)
        try await capture(ResearchBoard(snapshot: snap, select: { _ in }), "board", 510, 480)
        var price = quote(symbol)
        price.source = .tencent
        let bookFields = [
            "119", "80", "118", "147", "117", "42", "116", "105", "115", "55",
            "121", "90", "122", "45", "123", "72", "124", "120", "125", "67",
        ]
        price.depth = MainlandDepth(fields: bookFields, start: 0, unit: .lots)
        try await capture(
            QuoteDepthView(quote: price, scheme: .east, now: Date(), estimated: false, open: true),
            "depth", 340, 392, dark: true)
        for section in 1...3 {
            try await capture(
                ResearchDesk(book: sample, changed: { _ in }, section: section).panBarControls(),
                "research-\(section)", 542, 630)
        }
    }
}
#endif
