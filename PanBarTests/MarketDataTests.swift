import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

private actor IndexFeed: IndexProviding {
    let rows: [IndexQuote]?
    var requests: [[String]] = []

    init(_ rows: [IndexQuote]?) { self.rows = rows }

    func fetch(_ indices: [IndexDescriptor]) throws -> [IndexQuote] {
        requests.append(indices.map(\.id))
        guard let rows else { throw ProviderError.empty }
        return rows
    }
}

private final class ReceiptClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(_ initial: Date) { time = initial }
    func next() -> Date {
        lock.lock()
        defer { lock.unlock() }
        let result = time
        time = time.addingTimeInterval(9)
        return result
    }
}

final class IndexTests: XCTestCase {
    private let service = EastMoneyIndices()
    private let raw = #"{"f13":1,"f12":"000001","f2":3020.5,"f18":3000,"f3":0.68}"#

    private func parse(_ json: String) throws -> [IndexQuote] {
        try service.parse(Data("{\"data\":{\"diff\":\(json)}}".utf8))
    }

    func testShanghai() throws {
        let q = try XCTUnwrap(parse("[\(raw)]").first)
        XCTAssertEqual(q.id, "SH000001")
        XCTAssertEqual(q.price, Decimal(string: "3020.5"))
        XCTAssertEqual(q.changePct, 0.0068, accuracy: 1e-10)
    }

    func testDictionaryDiffAndStringNumbers() throws {
        let q = try XCTUnwrap(parse(#"{"0":{"f13":"0","f12":"399001","f2":"10000.12","f18":"9990","f3":"-"}}"#).first)
        XCTAssertEqual(q.id, "SZ399001")
        XCTAssertEqual(q.change, Decimal(string: "10.12"))
    }

    func testMalformedRowDoesNotInvalidateSiblings() throws {
        let bad = #"{"f13":0,"f12":"399001","f2":"-","f18":1}"#
        XCTAssertEqual(try parse("[null,{},\(bad),\(raw)]").map(\.id), ["SH000001"])
    }

    func testCSIPaddingAndPreviousCloseFromChange() throws {
        let q = try XCTUnwrap(parse(#"[{"f13":1,"f12":300,"f2":4000,"f4":-10}]"#).first)
        XCTAssertEqual(q.id, "SH000300")
        XCTAssertEqual(q.prevClose, 4010)
    }

    func testChiNextFromPercentage() throws {
        let q = try XCTUnwrap(parse(#"[{"f13":0,"f12":"399006","f2":2020,"f3":1}]"#).first)
        XCTAssertEqual(q.prevClose, 2000)
    }

    func testIgnoresShenzhenStockWithSameCode() throws {
        XCTAssertTrue(try parse(#"[{"f13":0,"f12":"000001","f2":11,"f18":10}]"#).isEmpty)
    }

    func testMissingPriceDoesNotBecomeZero() throws {
        XCTAssertTrue(try parse(#"[{"f13":1,"f12":"000001","f18":100}]"#).isEmpty)
    }

    func testRejectsInvalidJSON() {
        XCTAssertThrowsError(try service.parse(Data("<html>".utf8)))
    }

    func testTencentMainlandBatch() {
        let text = #"v_sh000001="1~沪~000001~3020~3000";v_sz399001="1~深~399001~10000~10200";v_sh000300="1~300~000300~4010~4000";v_sz399006="1~创~399006~2000~2000";"#
        let quotes = TencentIndices().parse(text)
        XCTAssertEqual(quotes.map(\.id), ["SH000001", "SZ399001", "SH000300", "SZ399006"])
        XCTAssertEqual(quotes[1].change, -200)
    }

    func testTencentSkipsPlaceholder() {
        XCTAssertTrue(TencentIndices().parse(#"v_sh000001="1~Shanghai~000001~--~10";"#).isEmpty)
    }

    func testTencentInternational() {
        let rows = TencentIndices().parse(#"v_hkHSI="1~HSI~HSI~21200~21000";v_us.DJI="1~DJI~DJI~50000~51000";"#)
        XCTAssertEqual(rows.map(\.id), ["HSI", "DJIA"])
    }

    func testFallbackOnlyMissingAndCanonicalOrder() async throws {
        let sh = try parse("[\(raw)]")
        let sz = TencentIndices().parse(#"v_sz399001="1~SZ~399001~10000~9999";"#)
        let backup = IndexFeed(sh)
        let result = try await IndexService(providers: [IndexFeed(sz + sz), backup])
            .fetchAll(Array(IndexCatalog.all.prefix(2)))
        let requests = await backup.requests
        XCTAssertEqual(requests, [["SH000001"]])
        XCTAssertEqual(result.map(\.id), ["SH000001", "SZ399001"])
    }

    func testStaleMainlandIndexProbesBackupAndCannotRollBack() async throws {
        let now = QuoteClock.compact("20260605103000", market: .a)!
        var old = try XCTUnwrap(parse("[\(raw)]").first)
        old.quotedAt = now.addingTimeInterval(-45)
        old.fetchedAt = now
        var fresh = old
        fresh.quotedAt = now.addingTimeInterval(-2)
        fresh.source = .tencent
        let feed = IndexService(providers: [IndexFeed([old]), IndexFeed([fresh])], now: { now })
        let result = try await feed.fetchAll([old.descriptor], mainlandOpen: true)
        XCTAssertEqual(result, [fresh])
        XCTAssertTrue(old.delayed(at: now, mainlandOpen: true))
        XCTAssertFalse(old.delayed(at: now, mainlandOpen: false))
        let merged = IndexQuote.merge([old], cached: result)
        XCTAssertEqual(merged.first?.quotedAt, fresh.quotedAt)
        XCTAssertTrue(merged.first!.isCached)
    }

    func testIndexBackupUsesItsOwnReceiptClock() async throws {
        let start = QuoteClock.compact("20260605103000", market: .a)!
        let clock = ReceiptClock(start)
        var quote = try XCTUnwrap(parse("[\(raw)]").first)
        quote.quotedAt = start.addingTimeInterval(8)
        let feed = IndexService(providers: [IndexFeed(nil), IndexFeed([quote])], now: { clock.next() })
        let result = try await feed.fetchAll([quote.descriptor], mainlandOpen: true)
        XCTAssertEqual(result, [quote])
    }

    func testNoRequestForEmptySelection() async throws {
        let feed = IndexFeed(nil)
        let result = try await IndexService(providers: [feed]).fetchAll([])
        let requests = await feed.requests
        XCTAssertTrue(result.isEmpty && requests.isEmpty)
    }

    func testPrimaryFailureUsesBackup() async throws {
        let fallback = IndexFeed(try parse("[\(raw)]"))
        let result = try await IndexService(providers: [IndexFeed(nil), fallback]).fetchAll()
        XCTAssertEqual(result.first?.price, 3020.5)
    }

    func testAllEmptyIsFailure() async {
        do {
            _ = try await IndexService(providers: [IndexFeed([])]).fetchAll()
            XCTFail("No quotes")
        } catch { XCTAssertTrue(error is ProviderError) }
    }

    func testColdStartPreservesDate() throws {
        let sh = try parse("[\(raw)]")
        let data = try JSONEncoder().encode(sh)
        let stored = try JSONDecoder().decode([IndexQuote].self, from: data)
        let restored = IndexQuote.merge([], cached: stored)
        XCTAssertEqual(restored.first?.fetchedAt, sh.first?.fetchedAt)
        XCTAssertEqual(restored.first?.isCached, true)
    }

    func testPartialRefreshKeepsCachedRows() throws {
        let sh = try parse("[\(raw)]")
        let sz = TencentIndices().parse(#"v_sz399001="1~SZ~399001~10000~9999";"#)
        let rows = IndexQuote.merge(sz, cached: sh)
        XCTAssertEqual(rows.map(\.isCached), [true, false])
        XCTAssertEqual(IndexQuote.merge(sh, cached: rows).map(\.isCached), [false, true])
    }
}

let apple = SymbolID(code: "AAPL", market: .us)
let microsoft = SymbolID(code: "MSFT", market: .us)
let mainland = SymbolID(code: "600519", market: .a)

func quote(_ symbol: SymbolID, price: Decimal = 120, previous: Decimal = 115, at date: Date = Date()) -> Quote {
    Quote(symbol: symbol, name: symbol.code, price: price, prevClose: previous, open: nil, high: nil, low: nil,
          volume: nil, currency: symbol.market.defaultCurrency, timestamp: date, isClosed: false)
}

final class SymbolTests: XCTestCase {
    func testCaseFolding() { XCTAssertEqual(Set([apple, SymbolID(code: " aapl\n", market: .us)]).count, 1) }
    func testHKLeadingZeros() { XCTAssertEqual(SymbolID(code: "700", market: .hk).code, "00700") }
    func testMainlandZeros() { XCTAssertEqual(SymbolID(code: "1", market: .a).code, "000001") }
    func testBlankInvalid() { XCTAssertFalse(SymbolID(code: "  ", market: .us).isValid) }
    func testBadNumericCode() { XCTAssertFalse(SymbolID(code: "abc", market: .hk).isValid) }
    func testWrongLength() { XCTAssertFalse(SymbolID(code: "1234567", market: .a).isValid) }
    func testRejectSeparator() { XCTAssertFalse(SymbolID(code: "X,Y", market: .us).isValid) }
    func testDecodeLegacyID() throws {
        let data = Data(#"{"market":"us","code":" aapl"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(SymbolID.self, from: data), apple)
    }
    func testShareClass() {
        let result = SymbolSearch().parse(#"v_hint="us~brk.b.n~Berkshire~b~GP";"#)
        XCTAssertEqual(result.first?.symbol.code, "BRK.B")
    }
    func testShareClassHasYahooSpelling() {
        XCTAssertEqual(SymbolEncoder.yahoo(SymbolID(code: "BRK.B", market: .us)), "BRK-B")
    }
    func testHKProviderTimestamp() {
        var fields = Array(repeating: "", count: 31)
        fields[3] = "435"
        fields[4] = "430"
        fields[30] = "2026/06/01 10:30:00"
        let hk = SymbolID(code: "700", market: .hk)
        let text = "v_hk00700=" + fields.joined(separator: "~")
        let result = TencentProvider().parse(text, encodedPairs: [("hk00700", hk)])
        XCTAssertEqual(result[hk]?.timestamp, ISO8601DateFormatter().date(from: "2026-06-01T02:30:00Z"))
    }
    func testYahooPadding() { XCTAssertEqual(SymbolEncoder.yahoo(SymbolID(code: "00700", market: .hk)), "0700.HK") }
    func testYahooMainland() { XCTAssertEqual(SymbolEncoder.yahoo(mainland), "600519.SS") }
    func testYahooShenzhen() { XCTAssertEqual(SymbolEncoder.yahoo(SymbolID(code: "1", market: .a)), "000001.SZ") }
    func testEastMoneyHK() { XCTAssertEqual(SymbolEncoder.eastMoney(SymbolID(code: "700", market: .hk)), "116.00700") }
    func testFunds() { XCTAssertEqual(SymbolEncoder.tencent(SymbolID(code: "510300", market: .a)), "sh510300") }
    func testUnknownExchange() { XCTAssertNil(SymbolEncoder.tencent(SymbolID(code: "920001", market: .a))) }
    func testFinnhubScope() { XCTAssertNil(SymbolEncoder.finnhub(mainland)) }
    func testTencentDuplicates() {
        let pairs = [("usAAPL", apple), ("usAAPL", apple)]
        let batch = TencentProvider().parse(#"v_usAAPL="1~Apple~AAPL~120~115~110~1";"#, encodedPairs: pairs)
        XCTAssertEqual(batch[apple]?.price, 120)
    }
    func testInvalidTencentPrice() {
        for price in ["--", "", "0", "-1", "42abc"] {
            let text = "v_usAAPL=\"1~Apple~AAPL~\(price)~115~110~1\";"
            XCTAssertTrue(TencentProvider().parse(text, encodedPairs: [("usAAPL", apple)]).isEmpty)
        }
    }
    func testEastMoneyMixedFields() throws {
        let sample = #"{"data":{"diff":[{"f13":1,"f12":"600519","f2":"121.50","f18":100,"f5":"-"},{"f13":105,"f12":"AAPL","f2":false,"f18":1}]}}"#
        let result = try EastMoneyProvider().parse(Data(sample.utf8), encodedPairs: [
            ("1.600519", mainland), ("1.600519", mainland), ("105.AAPL", apple)
        ])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[mainland]?.price, 121.5)
    }
}

private actor Feed: QuoteProvider {
    let id = "fixture"
    let supportedMarkets: Set<Market> = [.us, .a]
    let batchLimit: Int
    let values: [SymbolID: Quote]?
    var calls: [[SymbolID]] = []
    init(_ values: [SymbolID: Quote]?, limit: Int = 80) { self.values = values; self.batchLimit = limit }
    func fetch(_ symbols: [SymbolID]) throws -> [SymbolID: Quote] {
        calls.append(symbols)
        guard let values else { throw ProviderError.empty }
        return values.filter { symbols.contains($0.key) }
    }
}

private struct SplitFeed: QuoteProvider {
    let id = "split"
    let supportedMarkets: Set<Market> = [.a]
    let batchLimit = 1
    let now: Date
    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        if symbols.contains(mainland) { throw ProviderError.empty }
        return Dictionary(uniqueKeysWithValues: symbols.map { ($0, quote($0, at: now)) })
    }
}

final class ProviderTests: XCTestCase {
    func testBatchFailureDoesNotDiscardOtherResponsesOrSuspendWorkingSource() async throws {
        let now = QuoteClock.compact("20260605100500", market: .a)!
        let sz = SymbolID(code: "000001", market: .a)
        let backup = Feed([mainland: quote(mainland, at: now)])
        let provider = ProviderOrchestrator(providers: [.tencent: SplitFeed(now: now), .eastmoney: backup],
                                             preferences: [:], now: { now })
        let result = try await provider.fetch([sz, mainland])
        XCTAssertEqual(result[sz]?.source, .tencent)
        XCTAssertEqual(result[mainland]?.source, .eastmoney)
        let health = await provider.health[.a]?[.tencent]
        XCTAssertNil(health?.retryAfter)
        let calls = await backup.calls
        XCTAssertEqual(calls, [[mainland]])
    }

    func testRetainedCloseIsNotAnAlertSample() {
        let now = QuoteClock.compact("20260605100500", market: .a)!
        let close = MarketClock().referenceClose(.us, at: now)
        let inputs = PortfolioInputs(holdings: [], watchlist: [], alertSymbols: [apple, mainland], baseCurrency: .cny)
        var snapshot = PortfolioService.assemble(inputs, updates: [mainland: quote(mainland, at: now)],
            cached: [apple: quote(apple, at: close)], converter: CurrencyConverter(fromCache: [:]),
            now: now, openMarkets: [.a], retainingFresh: [apple])
        snapshot.retainedCloses = [apple]
        XCTAssertNotNil(snapshot.freshQuotes[apple])
        XCTAssertNil(snapshot.downloadedQuotes[apple])
        XCTAssertNotNil(snapshot.downloadedQuotes[mainland])
        XCTAssertFalse(snapshot.estimated(apple))
    }

    private let session = ISO8601DateFormatter().date(from: "2026-06-05T19:00:00Z")!
    private func make(_ first: Feed, _ second: Feed) -> ProviderOrchestrator {
        ProviderOrchestrator(providers: [.tencent: first, .eastmoney: second], preferences: [:], now: { [session] in session })
    }

    func testUpgradePreservesOptOutsAndDropsDuplicates() {
        let saved = ProviderPreference(order: [.yahoo, .finnhub, .yahoo], enabled: [.yahoo: false]).normalized(for: .a)
        XCTAssertEqual(saved.order, [.yahoo, .tencent, .eastmoney, .sina])
        XCTAssertTrue(saved.enabled.values.allSatisfy { !$0 })
    }

    func testMainlandRefreshProbesOnlySlowQuotesAndKeepsTheNewest() async throws {
        let now = QuoteClock.compact("20260605100500", market: .a)!
        let sz = SymbolID(code: "000001", market: .a)
        let first = Feed([mainland: quote(mainland, at: now), sz: quote(sz, at: now.addingTimeInterval(-10))])
        for lag in [1, 25, 50, -6] {
            let next = Feed([sz: quote(sz, at: now.addingTimeInterval(-Double(lag)))])
            let router = ProviderOrchestrator(providers: [.tencent: first, .eastmoney: next], preferences: [:], now: { now })
            let result = try await router.fetch([sz, mainland])
            let calls = await next.calls
            XCTAssertEqual(calls, [[sz]])
            XCTAssertEqual(result[mainland]?.source, .tencent)
            XCTAssertEqual(result[sz]?.source, lag == 1 ? .eastmoney : .tencent)
        }
        XCTAssertFalse(quote(sz, at: now.addingTimeInterval(-31)).isRecent(at: now))
        XCTAssertTrue(quote(sz, at: now.addingTimeInterval(-30)).isRecent(at: now))
        XCTAssertFalse(quote(sz, at: now.addingTimeInterval(6)).isRecent(at: now))
        XCTAssertTrue(quote(apple, at: now.addingTimeInterval(-60)).isRecent(at: now))
    }

    func testDepthUnitsCalendarAndWireFormats() throws {
        XCTAssertEqual(GBKDecoder.decode(Data([0xb9, 0xf3, 0xd6, 0xdd])), "贵州")
        XCTAssertNil(QuoteClock.compact("20260230101500", market: .a))
        let now = QuoteClock.compact("20260605100500", market: .a)
        let levels = [99,98,97,96,95,101,102,103,104,105]
        let tencent = ["1","name","600519","100","99","98","120","0","0"] +
            levels.flatMap { [String($0), $0 < 100 ? "12" : "8"] } + ["","20260605100500"]
        let raw = "v_sh600519=\"\(tencent.joined(separator: "~"))\";"
        let q = try XCTUnwrap(TencentProvider().parse(raw, encodedPairs: [("sh600519", mainland)])[mainland])
        XCTAssertEqual(q.timestamp, now)
        XCTAssertEqual(q.depth?.unit, .lots)
        XCTAssertEqual(q.depth?.spread, 2)
        XCTAssertEqual(q.depth?.imbalance, 0.2)
        XCTAssertEqual(q.depth?.asks.last?.price, 105)
        let sina = ["name","98","99","100","101","96","99","101","12000","0"] +
            levels.flatMap { [$0 < 100 ? "1200" : "800", String($0)] } + ["2026-06-05","10:05:00"]
        let wire = "var hq_str_sh600519=\"\(sina.joined(separator: ","))\";"
        let other = try XCTUnwrap(SinaProvider().parse(wire, symbols: ["sh600519":mainland])[mainland])
        XCTAssertEqual(other.volume, q.volume)
        XCTAssertEqual(other.timestamp, now)
        XCTAssertEqual(other.depth?.unit, .shares)
        XCTAssertEqual(other.depth?.imbalance, 0.2)
        XCTAssertEqual(other.depth?.bids.first?.size, 1200)
        XCTAssertEqual(try JSONDecoder().decode(Quote.self, from: JSONEncoder().encode(q)), q)
        XCTAssertTrue(SinaProvider().parse(wire, symbols: ["sh600519":apple]).isEmpty)
        XCTAssertFalse(ProviderPreference.defaults[.a]!.enabled[.sina]!)
    }

    func testInvalidOrOneSidedBook() {
        var levels = ["10","50"] + Array(repeating: "0", count: 18)
        func book() -> MainlandDepth? { MainlandDepth(fields: levels, start: 0, unit: .lots) }
        XCTAssertNotNil(book())
        XCTAssertNil(book()?.imbalance)
        XCTAssertNil(book()?.spread)
        levels[10] = "9"
        levels[11] = "50"
        XCTAssertNil(book())
        levels[10] = "11"
        levels[2] = "12"
        levels[3] = "1"
        XCTAssertNil(book())
        levels[2] = "9"
        XCTAssertNotNil(book())
        levels[1] = "-50"
        XCTAssertNil(book())
    }

    func testProviderCountsOnlyItsOwnAttempt() async throws {
        let provider = make(Feed([apple: quote(apple, at: session)]), Feed([microsoft: quote(microsoft, at: session)]))
        _ = try await provider.fetch([apple, microsoft])
        let stats = await provider.health[.us]
        XCTAssertEqual(stats?[.tencent]?.requested, 2)
        XCTAssertEqual(stats?[.tencent]?.received, 1)
        XCTAssertEqual(stats?[.eastmoney]?.requested, 1)
        XCTAssertEqual(stats?[.eastmoney]?.received, 1)
    }

    func testFillsOnlyMissing() async throws {
        let second = Feed([microsoft: quote(microsoft, at: session)])
        let result = try await make(Feed([apple: quote(apple, at: session)]), second).fetch([apple, microsoft])
        let calls = await second.calls
        XCTAssertEqual(calls, [[microsoft]])
        XCTAssertEqual(result.count, 2)
    }

    func testSkipsInvalidPrice() async throws {
        let result = try await make(Feed([apple: quote(apple, price: 0, at: session)]), Feed([apple: quote(apple, at: session)])).fetch([apple])
        XCTAssertEqual(result[apple]?.price, 120)
    }

    func testSkipsMismatchedSymbol() async throws {
        let result = try await make(Feed([apple: quote(mainland, at: session)]), Feed([apple: quote(apple, at: session)])).fetch([apple])
        XCTAssertEqual(result[apple]?.symbol, apple)
    }

    func testCooldown() async throws {
        let primary = Feed(nil)
        let provider = make(primary, Feed([apple: quote(apple, at: session)]))
        for _ in 1...2 { _ = try await provider.fetch([apple]) }
        let calls = await primary.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testDedupAndBatch() async throws {
        let primary = Feed([apple: quote(apple, at: session), microsoft: quote(microsoft, at: session)], limit: 1)
        _ = try await make(primary, Feed(nil)).fetch([apple, apple, microsoft])
        let calls = await primary.calls
        XCTAssertEqual(calls.count, 2)
    }

    func testPartialMarketSuccess() async throws {
        let result = try await make(Feed([apple: quote(apple, at: session)]), Feed(nil)).fetch([apple, mainland])
        XCTAssertEqual(Array(result.keys), [apple])
    }

    func testDisabledProvider() async throws {
        let first = Feed([apple: quote(apple, at: session)])
        let provider = make(first, Feed([apple: quote(apple, price: 130, at: session)]))
        await provider.updatePreferences([.us: ProviderPreference(order: [.tencent, .eastmoney], enabled: [.eastmoney: true])])
        let result = try await provider.fetch([apple])
        let calls = await first.calls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(result[apple]?.price, 130)
    }

    func testRateLimitAndRotation() async {
        let symbols = (1...80).map { SymbolID(code: "S\($0)", market: .us) }
        let limit = RequestQuota()
        let now = Date()
        let initial = await limit.take(symbols, now: now)
        let blocked = await limit.take(symbols, now: now.addingTimeInterval(59))
        let next = await limit.take(symbols, now: now.addingTimeInterval(60))
        XCTAssertEqual(initial.count, 60)
        XCTAssertTrue(blocked.isEmpty)
        XCTAssertEqual(next.first, symbols[60])
    }
}

final class TickerSelectionTests: XCTestCase {
    func testStockLimitDoesNotDropIndices() {
        let selection = TickerSelection(openMarkets: [])
        XCTAssertEqual(selection.stocks([apple, apple, microsoft], limit: 1), [apple])
        XCTAssertEqual(selection.indices(["SH000001", "SZ399001", "SH000300", "invalid"]).map(\.id),
                       ["SH000001", "SZ399001", "SH000300"])
    }

    func testOpenMarketPriorityIsStable() {
        let selection = TickerSelection(openMarkets: [.us])
        let sh = SymbolID(code: "600000", market: .a)
        XCTAssertEqual(selection.stocks([sh, apple, apple, microsoft], limit: 3), [apple, microsoft, sh])
        XCTAssertEqual(selection.indices(["SH000001", "SPX", "NDX"]).map(\.id), ["NDX", "SPX", "SH000001"])
    }

    func testTencentUSAlias() {
        XCTAssertEqual(TencentIndices().parse("v_usINX=\"1~SPX~INX~6400~6300\";").first?.id, "SPX")
    }
}

/// A session-local transport exercises the actual request builders and fallback
/// parsers. No external network access, global intercepts or recorded user data.
private final class IndexProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = components.queryItems ?? []
        let response: String
        switch url.host {
        case "push2.eastmoney.com":
            guard url.scheme == "https",
                  query.contains(URLQueryItem(name: "secids", value: "1.000001,0.399001,0.399006,1.000300")),
                  query.contains(URLQueryItem(name: "fltt", value: "2")) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            response = #"{"data":{"diff":{"0":{"f12":1,"f13":"1","f2":"3623.50","f18":3600},"1":{"f12":"399001","f13":0,"f2":"-"}}}}"#
        case "qt.gtimg.cn":
            guard url.scheme == "https", query == [URLQueryItem(name: "q", value: "sz399001,sz399006,sh000300")] else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            response = """
                v_sh000300="1~CSI~000300~4221~4230~0";
                v_sz399001="1~SZSE~399001~10500~10501~0";
                v_sz399006="1~ChiNext~399006~2040~2030~0";
                """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class IndexTransportTests: XCTestCase {
    func testMainlandIndexRequestThroughBothFeeds() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IndexProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = HTTPClient(session: session)
        let service = IndexService(providers: [EastMoneyIndices(http: client), TencentIndices(http: client)])
        let values = try await service.fetchAll(IndexCatalog.all.filter { $0.market == .a })
        XCTAssertEqual(values.map(\.id), ["SH000001", "SZ399001", "SZ399006", "SH000300"])
        XCTAssertEqual(values.map(\.price), [3623.5, 10500, 2040, 4221])
        XCTAssertEqual(values.map(\.source), [.eastmoney, .tencent, .tencent, .tencent])
    }
}

#if canImport(AppKit) && !SWIFT_PACKAGE
final class IndexRendererTests: XCTestCase {
    @MainActor func testIndexLabelSurvivesHiddenStockLabels() async throws {
        let index = try XCTUnwrap(IndexCatalog.all.first { $0.id == "SH000300" })
        let renderer = TickerRenderer(showsQuoteCode: false, showsQuoteName: false)
        let row = IndexQuote(descriptor: index, price: 4200, prevClose: 4000, change: 200,
                             changePct: 0.05, isCached: true)
        let full = renderer.render(items: [.index(row)]).string
        XCTAssertTrue(full.contains(index.displayName))
        XCTAssertTrue(full.contains("≈"))
        XCTAssertTrue(full.contains("+5.00%"))
        let compact = renderer.render(items: [.index(row)], compactIndices: true).string
        XCTAssertTrue(compact.contains(index.shortName))
        XCTAssertTrue(renderer.render(items: [.missingIndex(index)]).string.contains(index.displayName))
    }
}
#endif
