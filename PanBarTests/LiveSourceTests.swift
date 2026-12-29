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

private struct DiagnosticIndexFeed: IndexProviding {
    let name: String
    let provider: any IndexProviding
    func fetch(_ indices: [IndexDescriptor]) async throws -> [IndexQuote] {
        do {
            let rows = try await provider.fetch(indices)
            let dated = rows.compactMap(\.quotedAt)
            let age = dated.min().map { String(Int(Date().timeIntervalSince($0))) } ?? "unknown"
            print("::notice::Index \(name) rows \(rows.count), dated \(dated.count), oldest seconds \(age)")
            return rows
        } catch {
            print("::warning::Index \(name) unavailable")
            throw error
        }
    }
}

final class LiveSourceTests: XCTestCase {
    func testMainlandQuoteContracts() async throws {
        guard ProcessInfo.processInfo.environment["PANBAR_LIVE_SMOKE"] == "1" else { throw XCTSkip() }
        let symbols = ["600519", "000001", "300750"].map { SymbolID(code: $0, market: .a) }
        let sources: [any QuoteProvider] = [TencentProvider(), EastMoneyProvider(), SinaProvider()]
        for source in sources {
            do {
                let result = try await source.fetch(symbols)
                let now = Date()
                let valid = result.values.filter { $0.isValid && $0.timestamp > Quote.unknownTime }
                let books = valid.filter { $0.depth != nil }.count
                let current = valid.filter { $0.isRecent(at: now) }.count
                let open = MarketClock().status(.a, at: now) == .open
                let level = valid.isEmpty || (open && current == 0) ? "warning" : "notice"
                print("::\(level)::A-share \(source.id) dated \(valid.count)/3 depth \(books)/3 recent \(current)/3 open \(open)")
                XCTAssertTrue(result.allSatisfy { symbols.contains($0.key) && $0.key == $0.value.symbol })
            } catch {
                print("::warning::A-share \(source.id) unavailable \((error as NSError).code)")
            }
            fflush(stdout)
        }
    }

    func testPublicMainlandSearchAndIndices() async throws {
        guard ProcessInfo.processInfo.environment["PANBAR_LIVE_SMOKE"] == "1" else { throw XCTSkip() }
        do {
            let hits = try await SymbolSearch().search("600519.SH")
            let ok = hits.contains { $0.symbol == SymbolID(code: "600519", market: .a) }
            print("::\(ok ? "notice" : "warning")::A-share search found fixed ticker \(ok)")
        } catch {
            print("::warning::A-share search unavailable")
        }
        let start = Date()
        let open = MarketClock().status(.a, at: start) == .open
        let indices = IndexCatalog.all.filter { $0.market == .a }
        let service = IndexService(providers: [
            DiagnosticIndexFeed(name: "eastmoney", provider: EastMoneyIndices()),
            DiagnosticIndexFeed(name: "tencent", provider: TencentIndices())
        ])
        let result = (try? await service.fetchAll(indices, mainlandOpen: open)) ?? []
        let valid = result.filter { $0.quotedAt != nil && !$0.delayed(at: Date(), mainlandOpen: open) }
        let level = valid.count == indices.count ? "notice" : "warning"
        print("::\(level)::A-share indices dated and usable \(valid.count)/\(indices.count) open \(open)")
        fflush(stdout)
    }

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
