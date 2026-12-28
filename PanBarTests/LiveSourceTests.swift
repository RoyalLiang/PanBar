#if SWIFT_PACKAGE
import XCTest
@testable import PanBarCore

/// Voluntary connectivity check. Never use any saved user data or API keys.
/// Outages are reported independently of the deterministic acceptance suite.
final class LiveSourceTests: XCTestCase {
    func testPublicResearchContracts() async throws {
        guard ProcessInfo.processInfo.environment["PANBAR_LIVE_SMOKE"] == "1" else {
            throw XCTSkip("Enable PANBAR_LIVE_SMOKE to contact the public research sources")
        }
        let now = Date()
        for source in ResearchSource.allCases {
            let symbol = source == .yahoo ? SymbolID(code: "AAPL", market: .us) : SymbolID(code: "600519", market: .a)
            let calendar = ResearchCalendar(market: symbol.market, now: now, clock: MarketClock())
            print("::notice::Checking public contract \(source.rawValue)")
            fflush(stdout)
            do {
                let batch = try await MarketResearchFeed().fetch(source, symbol: symbol, calendar: calendar)
                XCTAssertGreaterThan(batch.value.count, 0)
                let status: String
                switch batch.value {
                case .bars(let prices): status = prices.last?.day == calendar.last ? "current" : "lagging"
                case .prints(let tape): status = tape.day == calendar.last ? "requested date" : "lagging"
                case .reports: status = "dated ratings"
                }
                print("::notice::Public contract \(source.rawValue) accepted \(batch.value.count) / \(batch.inputCount) · \(status)")
            } catch {
                let reason = (error as? FeedIssue)?.rawValue ?? "unavailable \((error as NSError).code)"
                print("::warning::Public contract \(source.rawValue) · \(reason)")
            }
        }
    }
}
#endif
