#if SWIFT_PACKAGE
import XCTest
@testable import PanBarCore

/// Voluntary connectivity check. Never use any saved user data or API keys.
/// Outages are reported independently of the deterministic acceptance suite.
private struct CapturedBatches: ResearchFeed {
    var values = [ResearchSource: FeedBatch]()
    func fetch(_ source: ResearchSource, symbol: SymbolID, calendar: ResearchCalendar) async throws -> FeedBatch {
        guard let batch = values[source] else { throw FeedIssue.unavailable }
        return batch
    }
}

final class LiveSourceTests: XCTestCase {
    func testPublicResearchContracts() async throws {
        guard ProcessInfo.processInfo.environment["PANBAR_LIVE_SMOKE"] == "1" else {
            throw XCTSkip("Enable PANBAR_LIVE_SMOKE to contact the public research sources")
        }
        let now = Date()
        var captured = CapturedBatches()
        for source in ResearchSource.allCases {
            let symbol = source == .yahoo ? SymbolID(code: "AAPL", market: .us) : SymbolID(code: "600519", market: .a)
            let calendar = ResearchCalendar(market: symbol.market, now: now, clock: MarketClock())
            print("::notice::Checking public contract \(source.rawValue)")
            fflush(stdout)
            do {
                let batch = try await MarketResearchFeed().fetch(source, symbol: symbol, calendar: calendar)
                XCTAssertGreaterThan(batch.value.count, 0)
                captured.values[source] = batch
                let status: String
                switch batch.value {
                case .bars(let prices): status = prices.last?.day == calendar.last ? "current" : "lagging"
                case .prints(let tape): status = tape.day == calendar.last ? "requested date" : "lagging"
                case .reports: status = "dated ratings"
                }
                print(
                    "::notice::Public contract \(source.rawValue) accepted \(batch.value.count) / \(batch.inputCount) · \(status)"
                )
            } catch {
                let reason = (error as? FeedIssue)?.rawValue ?? "unavailable \((error as NSError).code)"
                print("::warning::Public contract \(source.rawValue) · \(reason)")
            }
        }
        guard [.tencent, .sina, .eastmoney].allSatisfy({ captured.values[$0] != nil }) else {
            print("::warning::Cannot verify a combined review without all three mainland services")
            throw XCTSkip("One or more public research services unavailable")
        }
        var book = ResearchBook(scope: nil, symbol: SymbolID(code: "600519", market: .a))
        let grid = ResearchCalendar(market: .a, now: now, clock: MarketClock())
        book.automatic = true
        book.online = true
        book.plan = ResearchPlan(history: .tencent, trades: true, ratings: true)
        book = try await book.refreshing(book.selectedSources, now: now, calendar: grid, feed: captured)
        book.rebuild(calendar: grid, sessions: [])
        guard let card = book.latest, card.complete, book.tape?.day == card.day, !book.papers.isEmpty else {
            print("::warning::Combined live review pending close, calendar, or matching trade range")
            throw XCTSkip("Combined review requires a verified matching close")
        }
        let input = InsightRequest(research: ResearchEvidence(card, symbol: book.symbol), chinese: true)
        XCTAssertFalse(input.prompt.contains(book.symbol.code))
        XCTAssertFalse(input.prompt.contains(card.day))
        XCTAssertTrue(
            card.signals.contains {
                if case .concentration = $0 { return true }
                return false
            })
        XCTAssertFalse(card.rulePicks.isEmpty)
        let blob = try JSONEncoder().encode(book)
        let saved = try JSONDecoder().decode(ResearchBook.self, from: blob)
        XCTAssertEqual(saved, book)
        print(
            "::notice::Combined current close, trade range, and ratings passed. \(input.facts.count) model facts and \(card.rulePicks.count) offline picks."
        )
    }
}
#endif
