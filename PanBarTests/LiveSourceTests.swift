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

private struct CapturedMainlandFeed: QuoteProvider {
    let id: String
    let supportedMarkets: Set<Market> = [.a]
    let ticks: [SymbolID: Quote]
    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        let requested = Set(symbols)
        return ticks.filter { requested.contains($0.key) }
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
        var feeds: [ProviderID: any QuoteProvider] = [:]
        var diagnostics = [String]()
        var incomplete = false
        for source in sources {
            do {
                let result = try await source.fetch(symbols)
                if let id = ProviderID(rawValue: source.id) {
                    feeds[id] = CapturedMainlandFeed(id: source.id, ticks: result)
                }
                let now = Date()
                let valid = result.values.filter { $0.isValid && $0.timestamp > Quote.unknownTime }
                let books = valid.filter { $0.depth != nil }.count
                let current = valid.filter { $0.isRecent(at: now) }.count
                let open = MarketClock().status(.a, at: now) == .open
                incomplete = incomplete || valid.count < symbols.count || (open && current < symbols.count)
                diagnostics.append("\(source.id) dated \(valid.count)/3 depth \(books)/3 recent \(current)/3")
                XCTAssertTrue(result.allSatisfy { symbols.contains($0.key) && $0.key == $0.value.symbol })
            } catch {
                incomplete = true
                diagnostics.append("\(source.id) unavailable \((error as NSError).code)")
            }
            fflush(stdout)
        }
        print("::\(incomplete ? "warning" : "notice")::A-share sources · " + diagnostics.joined(separator: " · "))
        // Exercise the production fallback and corroboration logic on the same
        // public responses, with no second network request or personal symbols.
        let pref = ProviderPreference(
            order: [.tencent, .eastmoney, .sina], enabled: [.tencent: true, .eastmoney: true, .sina: true])
        let captured = feeds
        let at = Date()
        let router = ProviderOrchestrator(providers: captured, preferences: [.a: pref], now: { at })
        let result = (try? await router.fetch(symbols)) ?? [:]
        let clock = MarketClock()
        let open = clock.status(.a, at: at) == .open
        let close = open ? nil : clock.referenceClose(.a, at: at)
        let usable = result.values.filter { $0.isTimely(at: at, sessionClose: close) }
        XCTAssertTrue(result.allSatisfy { symbols.contains($0.key) && $0.key == $0.value.symbol && $0.value.isValid })
        if open {
            XCTAssertTrue(usable.allSatisfy { clock.status(.a, at: $0.timestamp) == .open })
        }
        let level = usable.count == symbols.count ? "notice" : "warning"
        print("::\(level)::A-share routed \(result.count)/3 timely \(usable.count)/3 open \(open)")
        guard open else { return }

        if let tick = result[symbols[0]] {
            var results = [String]()
            var success = 0
            for id in [ProviderID.sina, .eastmoney] {
                var detail = ""
                do {
                    let raw = try await IntradayTape.bytes(id, quote: tick)
                    if let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                        let payload = obj["data"] as? [String: Any],
                        let rows = payload["details"] as? [String], let last = rows.last
                    {
                        let fields = last.components(separatedBy: ",")
                        if fields.count >= 2, let seconds = TradePrint.seconds(fields[0]),
                            let price = MarketNumber.parse(fields[1])
                        {
                            detail = " last seconds \(seconds), delta \(price-tick.price)"
                        }
                    }
                    let sample = try IntradayTape.decode(raw, source: id, quote: tick, now: Date())
                    XCTAssertEqual(sample.symbol, tick.symbol)
                    XCTAssertFalse(sample.rows.isEmpty)
                    let labeled = sample.rows.filter { $0.label != .unknown }.count
                    var book = LargeTradeLedger()
                    let policy = LargeTradePolicy(buys: true, sells: true, minimum: 1)
                    let received = Date()
                    let alerts = book.observe(sample, policy: policy, scope: nil, now: received, clock: clock)
                    XCTAssertTrue(alerts.allSatisfy { $0.side != .unknown && $0.amount >= 10000 })
                    XCTAssertTrue(
                        book.observe(sample, policy: policy, scope: nil, now: received, clock: clock).isEmpty)
                    results.append(
                        "\(id.rawValue) \(sample.rows.count), vendor labels \(labeled), dry alerts \(alerts.map(\.kind).joined(separator:","))"
                    )
                    success += 1
                } catch {
                    let issue = (error as? FeedIssue)?.rawValue ?? "network \((error as NSError).code)"
                    results.append("\(id.rawValue) \(issue)\(detail)")
                }
            }
            print("::\(success==2 ? "notice":"warning")::Intraday samples · " + results.joined(separator: " · "))
        }
        // Poll the actual router for four refreshes at a conservative cadence.
        // Report exchange time separately from end-to-end request duration.
        let live = ProviderOrchestrator(
            providers: [.tencent: TencentProvider(), .eastmoney: EastMoneyProvider(), .sina: SinaProvider()],
            preferences: [.a: pref])
        var last = [SymbolID: Date]()
        var ages = [TimeInterval]()
        var delays = [TimeInterval]()
        var selected = [String: Int]()
        var advanced = Set<SymbolID>()
        for index in 0..<4 {
            if index > 0 { try await Task.sleep(nanoseconds: 4_000_000_000) }
            guard clock.status(.a, at: Date()) == .open else { break }
            let start = ProcessInfo.processInfo.systemUptime
            let quotes = (try? await live.fetch(symbols)) ?? [:]
            delays.append(ProcessInfo.processInfo.systemUptime - start)
            let received = Date()
            for (id, tick) in quotes where tick.isRecent(at: received) {
                XCTAssertTrue(symbols.contains(id))
                XCTAssertEqual(id, tick.symbol)
                if let previous = last[id] {
                    XCTAssertGreaterThanOrEqual(tick.timestamp, previous)
                    if tick.timestamp > previous { advanced.insert(id) }
                }
                last[id] = tick.timestamp
                ages.append(received.timeIntervalSince(tick.timestamp))
                selected[tick.source?.rawValue ?? "unknown", default: 0] += 1
            }
        }
        let expected = delays.count * symbols.count
        let detail = selected.keys.sorted().map { "\($0) \(selected[$0] ?? 0)" }.joined(separator: ", ")
        let status = ages.count == expected && advanced.count == symbols.count ? "notice" : "warning"
        let age = ages.max().map { String(format: "%.2fs", $0) } ?? "n/a"
        let duration = String(format: "%.2fs", delays.max() ?? 0)
        print(
            "::\(status)::A-share session \(ages.count)/\(expected) fresh, timestamps advanced \(advanced.count)/3, max age \(age), slowest poll \(duration), \(detail)"
        )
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
            DiagnosticIndexFeed(name: "tencent", provider: TencentIndices()),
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
        var summary = [String]()
        for source in ResearchSource.allCases {
            let symbol = source == .yahoo ? SymbolID(code: "AAPL", market: .us) : SymbolID(code: "600519", market: .a)
            let calendar = ResearchCalendar(market: symbol.market, now: now, clock: MarketClock())
            print("Checking public contract \(source.rawValue)")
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
                summary.append("\(source.rawValue) accepted \(batch.value.count)/\(batch.inputCount) \(status)")
            } catch {
                let reason = (error as? FeedIssue)?.rawValue ?? "unavailable \((error as NSError).code)"
                print("::warning::Public contract \(source.rawValue) · \(reason)")
            }
        }
        print("::notice::Public research sources · " + summary.joined(separator: " · "))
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
        // Validate a real close through the agent without contacting any language model.
        let profile = try RemoteProfile(api: .chat, address: "https://example.invalid", model: "mock", key: "fixture")
        let grant = AgentGrant(scope: nil, symbols: [book.symbol], options: AgentOptions(), profile: profile)
        let work = try XCTUnwrap(AgentWork(grant: grant, book: book, cycle: .daily, now: now, clock: MarketClock()))
        let report = try work.report(nil, at: now)
        XCTAssertFalse(report.remote)
        XCTAssertFalse(work.request.prompt.contains(book.symbol.code))
        XCTAssertFalse(work.request.prompt.contains(card.day))
        XCTAssertEqual(report.day, card.day)
        XCTAssertFalse(report.sections.isEmpty)
        let blob = try JSONEncoder().encode(book)
        let saved = try JSONDecoder().decode(ResearchBook.self, from: blob)
        XCTAssertEqual(saved, book)
        print(
            "::notice::Combined close \(report.day), trades, ratings and local agent report passed. \(work.signals.count) model facts, \(report.sections.count) picks."
        )
    }
}
#endif
