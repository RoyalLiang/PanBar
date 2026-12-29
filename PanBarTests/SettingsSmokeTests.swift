#if canImport(AppKit) && !SWIFT_PACKAGE
import AppKit
import SwiftUI
import XCTest
@testable import PanBar

final class SettingsSmokeTests: XCTestCase {
    /// Mount the actual SwiftUI forms with temporary storage and an idle
    /// refresher. No remote credentials or provider requests are needed.
    @MainActor func testInvestmentScreensMountWithMigratedStorage() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let deps = try DependencyContainer(databasePath: dir.appendingPathComponent("smoke.sqlite").path)
        let nav = SettingsNavigation()
        let account = try XCTUnwrap(deps.portfolios.accounts().first)
        let ledger = CashLedger(account: account.id, currency: account.baseCurrency)
        let csv = Data(CashImport.example(account.baseCurrency).utf8)
        let table = try BrokerTable(csv)
        let preview = try table.preview(table.suggested, ledger: ledger)
        try await deps.portfolios.saveLedger(preview.result, replacing: ledger)
        nav.analysisTopic = .allocation
        let fixture = ResearchFixture()
        let book = try fixture.sample()
        let research = ResearchEvidence(try XCTUnwrap(book.latest), symbol: book.symbol)
        let sample = try XCTUnwrap(book.tape)
        let report = try await deps.portfolios.assetReport(account: account.id, base: account.baseCurrency)
        let latest = try XCTUnwrap(book.latest)
        let choices = [ChoiceItem(id: book.symbol, symbol: book.symbol, name: "贵州茅台")]
        var price = quote(book.symbol, at: fixture.now)
        price.depth = MainlandDepth(fields: ["100", "42"] + Array(repeating: "0", count: 8) +
            ["101", "28"] + Array(repeating: "0", count: 8), start: 0, unit: .lots)
        let windows = [
            AnyView(AutomationSheet(snapshot: .empty, symbols: [book.symbol], finish: { _ in })),
            AnyView(SearchableChoice(title: "Ticker", items: choices, selection: .constant(book.symbol))),
            AnyView(ChoiceRows(items: choices, cursor: .constant(0), selected: book.symbol, pick: { _ in })),
            AnyView(SearchBox(title: "Search", text: .constant("600519"), loading: true).environment(\.colorScheme, .dark)),
            AnyView(QuoteDepthView(quote: price, scheme: .east, now: fixture.now, estimated: false, open: true)),
            AnyView(QuoteDepthView(quote: price, scheme: .mono, now: fixture.now, estimated: true, open: false)
                .environment(\.colorScheme, .dark)),
            AnyView(Form { ReviewTimingControls(plan: .constant(ResearchPlan()), notify: .constant(true)) }),
            AnyView(Form { ResearchSourcesView(book: book, disabled: true, fetch: { _ in }) }),
            AnyView(
                Form {
                    ResearchPlanControls(
                        symbol: book.symbol, plan: .constant(ResearchPlan(history: .tencent)),
                        online: .constant(true), onDevice: .constant(true))
                }),
            AnyView(Form { ReviewDigestView(card: latest) }),
            AnyView(ResearchBoard(snapshot: .empty, select: { _ in })),
            AnyView(ResearchPane()),
            AnyView(ResearchDesk(book: book, changed: { _ in })),
            AnyView(AnalysisPane(research: research)),
            AnyView(Form { ResearchChart(book: book, calendar: fixture.grid) }),
            AnyView(TradeFlowView(tape: sample, minimum: 500_000, currency: .cny)),
            AnyView(AnalystView(papers: book.papers, symbol: book.symbol, through: sample.day)),
            AnyView(Form { StatementStressPanel(report: report) }),
            AnyView(Form { StatementPricingEditor(currency: .cny, date: sample.day, fields: .constant([:])) }),
            AnyView(AssetsPane()), AnyView(AnalysisPane()), AnyView(AccountsPane()),
            AnyView(PerformancePane()), AnyView(RiskPane()), AnyView(NotesPane()),
            AnyView(CashLedgerSheet(account: account, currency: account.baseCurrency)),
            AnyView(
                BrokerMappingView(table: table, ledger: ledger, account: account.name, mapping: table.suggested) {
                    _ in
                }),
            AnyView(CashPreview(item: preview, account: account.name) {}),
            AnyView(
                StatementDetailEditor(
                    line: try XCTUnwrap(preview.result.lines.first),
                    ledger: preview.result, base: account.baseCurrency
                ) { _ in }),
        ]
        for form in windows {
            let view = NSHostingView(
                rootView: form.panBarControls().environmentObject(deps.refresher)
                    .environmentObject(nav).environment(\.container, deps).frame(width: 720, height: 640))
            view.frame = NSRect(x: 0, y: 0, width: 720, height: 640)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.fittingSize.height, 0)
        }
        XCTAssertEqual(try deps.portfolios.list(CashLedger.self), [preview.result])
    }
}
#endif
