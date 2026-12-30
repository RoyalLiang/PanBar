#if canImport(AppKit) && !SWIFT_PACKAGE
import AppKit
import SwiftUI
import XCTest
@testable import PanBar

/// Opt-in on an ephemeral runner only. Render the hosted view (not the desktop)
/// and never read the real app's database or a user's portfolio.
final class ScreenReviewTests: XCTestCase {
    @MainActor func testHoldingColumnsReserveActionsAtEverySupportedPaneWidth() async {
        let holding = Holding(
            symbol: SymbolID(code: "600519", market: .a),
            name: String(repeating: "Long portfolio holding ", count: 4), quantity: 200, costPrice: 101)
        for width in [340, 359, 437, 438, 479, 780] {
            let columns = PortfolioColumnWidths(totalWidth: CGFloat(width), holdings: [holding], nameHeader: "名称")
            XCTAssertEqual(columns.contentWidth, CGFloat(width), accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(columns.name, 88)
            XCTAssertGreaterThanOrEqual(columns.actions, 44)
            XCTAssertGreaterThanOrEqual(columns.quantity, 48)
            XCTAssertGreaterThanOrEqual(columns.cost, 76)
            let shared = columns.horizontalPadding * 2 + columns.drag + columns.name + columns.actions
            let data = columns.quantity + columns.cost
            let extra = columns.compact ? 0 : columns.symbol + columns.market + columns.spacing * 2
            XCTAssertEqual(shared + data + extra + columns.spacing * 4, CGFloat(width), accuracy: 0.01)
            if width <= 359 { XCTAssertTrue(columns.compact) }
            if width >= 479 { XCTAssertFalse(columns.compact) }
        }
    }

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
        try deps.settingsRepo.setBaseCurrency(.cny)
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
        deps.refresher.watchAssistant.loadReports(for: deps.refresher)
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
            let controller = NSHostingController(rootView: body)
            let host = controller.view
            let rect = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(
                contentRect: rect, styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentViewController = controller
            window.setContentSize(rect.size)
            window.center()
            window.makeKeyAndOrderFront(nil)
            defer {
                window.orderOut(nil)
                window.contentViewController = nil
                window.close()
            }
            let settle: UInt64 =
                name == "settings-research" || name == "settings-assistant" ? 1_700_000_000 : 500_000_000
            try await Task.sleep(nanoseconds: settle)
            host.layoutSubtreeIfNeeded()
            if name == "watch-1" {
                @MainActor func minuteFields(in view: NSView) -> [NSDatePicker] {
                    if let field = view as? NSDatePicker { return [field] }
                    return view.subviews.flatMap { minuteFields(in: $0) }
                }
                let fields = minuteFields(in: host)
                if !fields.isEmpty {
                    let times = fields.map { field -> Int in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: field.dateValue)
                        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                    }
                    XCTAssertEqual(times.sorted(), [565, 890, 915])
                }
            }
            host.displayIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(data.count, 2600, name)
            try data.write(to: output.appendingPathComponent(name + ".png"))
        }

        try await capture(BrokerPracticeSheet(), "broker-setup", 640, 482)
        var paper = BrokerSimulation.sample(.cms)
        let buy = try paper.preview(.buy, code: "600000", quantity: "300", limit: "10.00")
        try paper.confirm(buy)
        try paper.fill(buy, shares: 100)
        try await capture(BrokerPracticeSheet(initial: TradingDesk(book: paper)), "broker-orders", 640, 612, dark: true)

        var plan = TradingDesk(book: .sample(.eastmoney))
        try plan.propose(.sample, budget: 3000, market: .sample(step: 0))
        try await capture(BrokerPracticeSheet(initial: plan, page: 1), "broker-agent", 640, 612)
        var rules = TradingDesk(book: .sample(.eastmoney))
        try await capture(BrokerPracticeSheet(initial: rules, page: 2), "broker-rules", 640, 612, dark: true)
        let sell = try rules.book.preview(.sell, code: "600000", quantity: "100", limit: "9.50")
        try rules.arm(.init(order: sell, lower: 9.50, upper: 10.80, automatic: true), market: .sample(step: 0))
        try await capture(BrokerPracticeSheet(initial: rules, page: 2), "broker-armed", 640, 612)
        rules.observe(.sample(step: 2))
        rules.observe(.sample(step: 3))
        rules.stop(at: TradingMarket.sample(step: 3).now, reason: L("plan.stopped"))
        try await capture(BrokerPracticeSheet(initial: rules, page: 3), "broker-risk", 640, 612)

        let samplesURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/broker_scenarios.json")
        let packets = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: samplesURL)) as? [String: Any])
        let base = try JSONSerialization.data(withJSONObject: XCTUnwrap(packets["emt-0"]))
        let update = try JSONSerialization.data(withJSONObject: XCTUnwrap(packets["emt-1"]))
        let markTime = try XCTUnwrap(QuoteClock.compact("20260605103030", market: .a))
        var feed = try BrokerFeed(preview: BrokerFeed.Snapshot(base, broker: .eastmoney, now: markTime))
        try feed.authorize(at: markTime)
        try feed.refresh(update, now: markTime)
        try await capture(BrokerFeedView(broker: .eastmoney, preview: feed) { _ in }, "broker-sync", 596, 510)
        for pane in SettingsRootView.Pane.allCases where pane.rawValue != "debug" {
            nav.selectedPane = pane
            if pane == .research { nav.researchTarget = symbol }
            try await capture(SettingsRootView(), "settings-" + pane.rawValue)
        }
        for tab in PopoverViewModel.Tab.allCases {
            vm.currentTab = tab
            try await capture(PopoverRoot(), "panel-" + tab.rawValue, 400, 520)
        }
        // Reproduce an after-close vendor timestamp and a missed poll without using the runner's wall clock.
        let amounts = PortfolioInputs(holdings: [
            Holding(symbol: symbol, name: "A", quantity: 200, costPrice: 100),
            Holding(symbol: other, name: "B", quantity: 100, costPrice: 100),
        ], watchlist: [], alertSymbols: [], baseCurrency: .cny)
        for (scene, stamp, age) in [
            ("closed", "20260605170000", 900), ("delayed", "20260605102500", 45),
            ("recovered", "20260605102505", 0),
        ] {
            let date = try XCTUnwrap(QuoteClock.compact(stamp, market: .a))
            let cached = quote(other, price: 99, previous: 100, at: date.addingTimeInterval(-Double(age)))
            var ticks = [symbol: quote(symbol, price: 102, previous: 100, at: date)]
            if age == 0 { ticks[other] = cached }
            let snapshot = PortfolioService.assemble(amounts, updates: ticks, cached: [other: cached],
                                                     converter: .empty, now: date)
            let reading = MenuWidget.session.read(snapshot)
            XCTAssertEqual(reading.amount, 300)
            XCTAssertEqual(reading.estimated, age != 0)
            try await capture(
                VStack(spacing: 10) {
                    SummaryCards(snapshot: snapshot).padding(.horizontal, 14)
                    Divider()
                    ReviewTab(snapshot: snapshot)
                }.padding(.top, 10).panBarControls(), "pnl-" + scene, 353, 456, dark: scene != "delayed")
        }
        for step in 0...2 {
            try await capture(OnboardingView(container: deps, onComplete: {}, step: step), "intro-\(step)", 520, 400)
        }
        var options = WatchSettings()
        options.profit.enabled = true
        options.focus.enabled = true
        options.monitoring = true
        options.reviewMoves = true
        options.blockPolicy = LargeTradePolicy(buys: true, sells: true)
        for section in 1...3 {
            try await capture(
                WatchDesk(
                    assistant: deps.refresher.watchAssistant, tab: section, initial: section == 3 ? nil : options
                )
                .panBarControls(), "watch-\(section)", 540, section == 3 ? 1050 : (section == 2 ? 1260 : 640),
                dark: section == 2)
        }
        try await capture(
            Form {
                ContinuousControls(
                    assistant: deps.refresher.watchAssistant, draft: .constant(options), relayExpanded: true)
            }.formStyle(.grouped), "watch-host", 520, 390)
        options.profit.minutes = [9 * 60 + 31, 13 * 60, 15 * 60 + 30]
        options.focus.minutes = [9 * 60 + 20, 13 * 60 + 5, 14 * 60 + 55]
        try await capture(
            WatchDesk(assistant: deps.refresher.watchAssistant, tab: 1, initial: options)
                .panBarControls(), "watch-full", 510, 720, dark: true)
        let snap = deps.refresher.snapshot
        // Synthetic ranking only. No keys or network calls in this fixture.
        let profile = try RemoteProfile(
            api: .responses, address: "https://example.invalid", model: "demo", key: "unused")
        let grant = AgentGrant(scope: sample.scope, symbols: [symbol], options: AgentOptions(), profile: profile)
        let work = try XCTUnwrap(
            AgentWork(grant: grant, book: sample, cycle: .daily, now: f.now, clock: MarketClock()))
        let inspection = await RemoteAgent(
            defaults: .standard, clock: MarketClock(), books: { [sample] _ in sample }, profiles: { [] },
            now: { [date = f.now] in date }
        ).inspect(grant, symbol: symbol, events: [], monitored: false, offline: true)
        try await capture(
            AgentPreviewContent(items: inspection.items, live: false, checks: inspection.checks).padding(16),
            "agent-input", 550, 1040)
        let response = try work.request.interpret("F1|WHY\nF2|CHECK")
        let report = try work.report(response, at: f.now)
        try await capture(
            Form {
                Section(L("auto.reports")) { AgentReportRow(report: report, snapshot: snap, expanded: true) }
            }.formStyle(.grouped), "agent-report", 535, 590, dark: true)
        let weekly = try XCTUnwrap(inspection.items.first { $0.context.cycle == .weekly })
        let weeklyReport = try weekly.report(nil, at: f.now)
        try await capture(
            Form {
                Section(L("auto.reports")) { AgentReportRow(report: weeklyReport, snapshot: snap, expanded: true) }
            }.formStyle(.grouped), "agent-weekly", 535, 590)
        let desk = DeskFixture()
        let plans = try desk.pair()
        let rows = plans.map { WatchReport(book: $0, calendar: f.grid) }
        try await capture(
            PortfolioBriefView(snapshot: desk.snapshot(), reports: rows, tolerance: 8), "desk-summary", 608, 635)
        try await capture(
            SignalStudyView(observations: rows.flatMap(\.study), issued: []), "desk-signals", 608, 760, dark: true)
        let groupGrant = AgentGrant(
            scope: sample.scope, symbols: [symbol, other], options: AgentOptions(portfolio: true), profile: profile)
        let prepared = await BasketWork.prepare(plans, grant: groupGrant, now: f.now, clock: MarketClock())
        let group = try XCTUnwrap(prepared)
        let choice = try group.request.interpret("F1|CHECK\nF4|WHY")
        let brief = try group.report(choice, at: f.now)
        try await capture(
            Form {
                Section(L("desk.reports")) { BasketReportRow(item: brief, expanded: true) }
            }.formStyle(.grouped), "desk-report", 560, 346)
        try await capture(
            AgentPreviewContent(items: [], live: false, group: group).padding(14), "desk-preview", 550, 380,
            dark: true)
        let choices = [symbol, other].map { ChoiceItem(id: $0, symbol: $0, name: snap.instrumentName($0)) }
        try await capture(
            VStack {
                SearchBox(title: L("control.filter"), text: .constant(""))
                ChoiceRows(items: choices, cursor: .constant(0), selected: symbol, pick: { _ in })
            }.padding(12), "symbols", 340, 205)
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
            "depth", 340, 450, dark: true)
        let trades = [
            LargeTradeEvent(symbol: symbol, side: .buy, stamp: f.now, time: "10:23:19", amount: 1_464_000),
            LargeTradeEvent(symbol: other, side: .sell, stamp: f.now, time: "10:22:50", amount: 1_125_000),
        ]
        try await capture(
            Form {
                LargeTradeControls(draft: .constant(options))
                LargeTradeBrief(events: trades, last: f.now, issue: nil)
            }.formStyle(.grouped).panBarControls(), "watch-block", 540, 546)
        let prints = IntradayTape(
            source: .sina, symbol: price.symbol,
            rows: (0..<8).map {
                IntradayTape.Row(
                    time: "10:23:1\(9-$0)", price: 120, quantity: ($0 + 1) * 1600,
                    label: $0 % 3 == 0 ? .buy : ($0 % 3 == 1 ? .sell : .unknown))
            },
            latest: Date())
        try await capture(
            QuoteDepthView(
                quote: price, scheme: .east, now: Date(), estimated: false, open: true, showPrints: true,
                sample: prints), "prints", 340, 430)
        for section in 0...3 {
            try await capture(
                ResearchDesk(book: sample, changed: { _ in }, section: section, selectedID: sample.latest?.id)
                    .panBarControls(),
                "research-\(section)", 542, 630)
        }
        XCTAssertNotNil(deps.refresher.snapshot.portfolioID)
        try deps.portfolios.select(nil)
        deps.refresher.portfolioDidChange()
        for _ in 0..<80 where deps.refresher.snapshot.portfolioID != nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(deps.refresher.snapshot.portfolioID)
        vm.currentTab = .holdings
        try await capture(PopoverRoot(), "panel-merged", 400, 520, dark: true)

        // Reproduce the merged-scope control in a dark grouped form.
        for pane in [SettingsRootView.Pane.performance, .risk, .analysis] {
            nav.selectedPane = pane
            try await capture(SettingsRootView(), "merged-" + pane.rawValue, dark: true)
        }
        // A narrow detail column with a long account name must leave room
        // for the actions and symbol selector next to it.
        let longName = "沪深成长与全球科技长期投资组合 · Research account 086"
        let account = Portfolio(name: longName, baseCurrency: .cny)
        try deps.portfolios.save(account)
        try deps.portfolios.select(account.id)
        deps.refresher.portfolioDidChange()
        for _ in 0..<80 where deps.refresher.snapshot.portfolioID != account.id {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(deps.refresher.snapshot.portfolioName, longName)
        try await capture(PopoverRoot(), "panel-long", 360, 520)
        for pane in SettingsRootView.Pane.allCases {
            nav.selectedPane = pane
            try await capture(SettingsRootView(), "narrow-" + pane.rawValue, 600, 480, dark: true)
        }
        try await capture(EastMoneyAccountSheet {}, "ordinary-entry", 620, 560)
        let stockTable = try MainlandPositions(Data(MainlandPositions.example.utf8))
        let previousStock = Holding(portfolioID: account.id, symbol: stockTable.rows[0].symbol,
                                    name: "浦发银行", quantity: 700, costPrice: 10.3)
        let comparison = try MainlandPositions.Review(stockTable, account: account, holdings: [previousStock])
        try await capture(EastMoneyAccountSheet(preview: comparison) {}, "ordinary-review", 620, 560, dark: true)
        try await capture(EastMoneyWebSheet {}, "web-start", 1120, 730)
        let webSample = try EastMoneyWeb.Snapshot(json:
            #"{"mask":"12****5678","rows":[["600000","浦发银行","800","500","9.856"],["000001","平安银行","200","200","12.03"]]}"#)
        let samplePreview = EastMoneyWebSession.Preview(snapshot: webSample, review: comparison, readAt: Date())
        try await capture(WebPositionReview(preview: samplePreview, busy: false, cancel: {}, apply: { _ in }),
                          "web-review", 900, 460, dark: true)
        // Present editors using the same synthetic data, without submitting changes.
        try await capture(
            HoldingEditorSheet(initial: nil, onSaved: {}, onCancel: {}), "edit-holding", 460, 420)
        try await capture(
            WatchEditorSheet(initial: nil, onSaved: {}, onCancel: {}), "edit-watch", 460, 270, dark: true)
        try await capture(
            AlertEditorSheet(initial: nil, onSaved: {}, onCancel: {}), "edit-alert", 520, 580)
        try await capture(
            AlertEditorSheet(initial: nil, onSaved: {}, onCancel: {}, showAdvanced: true),
            "edit-advanced", 520, 580, dark: true)
        try await capture(AlertHistoryView(), "edit-history", 520, 360, dark: true)
        try await capture(AccountEditor(account: account, save: { _ in }), "edit-account", 400, 220)
        let portfolios = try deps.portfolios.accounts()
        try await capture(
            TradeEditor(accounts: portfolios, holdings: [], initial: account.id, save: { _, _ in }),
            "edit-trade", 460, 425, dark: true)
        try await capture(
            RemoteProfileEditor(draft: ProfileDraft(), save: { _ in }), "edit-model", 480, 370)
        try await capture(
            DecisionEditor(
                note: DecisionNote(scope: account.id, market: .a, now: Date()),
                original: nil, saved: {}), "edit-notes", 490, 530, dark: true)
        try await capture(
            CashLedgerSheet(account: account, currency: .cny), "edit-cash", 660, 605)
        try await capture(
            CloseHistorySheet(scope: account.id, selection: ReviewSelection()),
            "edit-calendar", 610, 565, dark: true)
        try await capture(PortfolioDesk(assistant: deps.refresher.watchAssistant), "desk-long", 608, 602)
        nav.selectedPane = .analysis
        try await capture(SettingsRootView(), "wide-analysis", 1240, 720)
    }
}
#endif
