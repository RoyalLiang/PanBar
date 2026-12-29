import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public, fixed destinations. No remote credentials, uploaded portfolio or
/// redirect-based fallback between vendors.
enum ResearchSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case yahoo, tencent, sina, eastmoney
    var id: String { rawValue }
    var title: String {
        switch self {
        case .yahoo: return L("feed.yahoo")
        case .tencent: return L("feed.tencent")
        case .sina: return L("feed.sina")
        case .eastmoney: return L("feed.eastmoney")
        }
    }
    var kind: ResearchFile {
        switch self {
        case .yahoo, .tencent: return .bars
        case .sina: return .prints
        case .eastmoney: return .reports
        }
    }
    func supports(_ symbol: SymbolID) -> Bool {
        guard symbol.isValid else { return false }
        if self == .yahoo { return SymbolEncoder.yahoo(symbol) != nil }
        return symbol.mainlandStock
    }

    func request(symbol: SymbolID, calendar: ResearchCalendar, compact: Bool = false) throws -> URLRequest {
        guard supports(symbol), symbol.market == calendar.market, let end = calendar.last,
            let ticker = SymbolEncoder.tencent(symbol)
        else { throw FeedIssue.unavailable }
        let address: String
        let referrer: String
        switch self {
        case .yahoo:
            guard let code = SymbolEncoder.yahoo(symbol) else { throw FeedIssue.unavailable }
            address =
                "https://query1.finance.yahoo.com/v8/finance/chart/\(code)?interval=1d&range=1y&includePrePost=false&events=div%2Csplits"
            referrer = "https://finance.yahoo.com/"
        case .tencent:
            address =
                "https://proxy.finance.qq.com/ifzqgtimg/appstock/app/newfqkline/get?param=\(ticker),day,,,320,qfq"
            referrer = "https://gu.qq.com/"
        case .sina:
            address =
                "https://vip.stock.finance.sina.com.cn/quotes_service/api/json_v2.php/CN_Bill.GetBillList?symbol=\(ticker)&num=\(compact ? 30 : 60)&page=1&sort=ticktime&asc=0&volume=0&amount=0&type=0&day=\(end)"
            referrer = "https://vip.stock.finance.sina.com.cn/quotes_service/view/cn_bill.php?symbol=\(ticker)"
        case .eastmoney:
            guard let start = calendar.days.suffix(112).first else { throw FeedIssue.unavailable }
            address =
                "https://reportapi.eastmoney.com/report/list?industryCode=*&pageSize=300&industry=*&rating=*&ratingChange=*&beginTime=\(start)&endTime=\(end)&pageNo=1&fields=&qType=0&orgCode=&code=\(symbol.code)&rcode=&p=1&pageNum=1&pageNumber=1"
            referrer = "https://data.eastmoney.com/report/"
        }
        guard let url = URL(string: address) else { throw FeedIssue.unavailable }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(HTTPClient.defaultUA, forHTTPHeaderField: "User-Agent")
        req.setValue(referrer, forHTTPHeaderField: "Referer")
        return req
    }
}

enum FeedIssue: String, Error, Codable, Sendable, LocalizedError {
    case unavailable, network, limited, identity, format, noRows, delayed, partial, notJSON, badTime, badSize
    var errorDescription: String? {
        switch self {
        case .unavailable: return L("feed.unavailable")
        case .network: return L("feed.network")
        case .limited: return L("feed.limited")
        case .identity: return L("feed.identity")
        case .format: return L("feed.format")
        case .notJSON: return L("feed.nonJSON")
        case .badTime: return L("feed.time")
        case .badSize: return L("feed.size")
        case .noRows: return L("feed.empty")
        case .delayed: return L("feed.delayed")
        case .partial: return L("feed.partial")
        }
    }
}

struct FeedBatch: Sendable {
    let value: ResearchImport
    let inputCount: Int
    init(_ value: ResearchImport, inputCount: Int? = nil) {
        self.value = value
        self.inputCount = inputCount ?? value.count
    }
}

protocol ResearchFeed: Sendable {
    func fetch(_ source: ResearchSource, symbol: SymbolID, calendar: ResearchCalendar) async throws -> FeedBatch
}

struct MarketResearchFeed: ResearchFeed {
    #if !os(macOS)
    private static let session = AnalysisTransport.session(.ephemeral)
    #endif
    func fetch(_ source: ResearchSource, symbol: SymbolID, calendar: ResearchCalendar) async throws -> FeedBatch {
        try await Self.attempt(allowCompactRetry: source == .sina) { compact in
            let request = try source.request(symbol: symbol, calendar: calendar, compact: compact)
            let data = try await Self.read(request)
            return try Self.decode(data, source: source, symbol: symbol, calendar: calendar)
        }
    }

    /// Only retry an interrupted sample read, never an access refusal or a
    /// validation failure. Keep the ticker, date and destination unchanged.
    static func attempt<T>(
        allowCompactRetry: Bool, wait: UInt64 = 700_000_000,
        _ send: (Bool) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        do { return try await send(false) } catch {
            try Task.checkCancellation()
            let network =
                (error as? URLError).map {
                    [.timedOut, .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed]
                        .contains($0.code)
                } ?? false
            guard allowCompactRetry, network || (error as? FeedIssue) == .network else { throw error }
            try await Task.sleep(nanoseconds: wait)
            try Task.checkCancellation()
            return try await send(true)
        }
    }

    static func read(_ request: URLRequest) async throws -> Data {
        #if os(macOS)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = NetworkConfig.sharedSession.configuration.connectionProxyDictionary
        let session = AnalysisTransport.session(config)
        defer { session.finishTasksAndInvalidate() }
        #else
        let session = Self.session
        #endif
        let limit = 2_097_152
        func check(_ response: URLResponse) throws {
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == 429 || code == 403 { throw FeedIssue.limited }
            if let code, (500...599).contains(code) { throw FeedIssue.network }
            guard code == 200 else { throw FeedIssue.unavailable }
            guard response.expectedContentLength <= Int64(limit) else { throw FeedIssue.partial }
        }
        #if os(macOS)
        let (bytes, response) = try await session.bytes(for: request)
        try check(response)
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw FeedIssue.partial }
            data.append(byte)
        }
        #else
        let (data, response) = try await session.data(for: request)
        try check(response)
        #endif
        try Task.checkCancellation()
        return data
    }

    static func decode(_ data: Data, source: ResearchSource, symbol: SymbolID, calendar: ResearchCalendar) throws
        -> FeedBatch
    {
        guard data.count <= 2_097_152, source.supports(symbol), calendar.market == symbol.market,
            let day = calendar.last
        else { throw FeedIssue.unavailable }
        if source == .yahoo {
            return try FeedBatch(.bars(YahooHistory.decode(data, symbol: symbol, calendar: calendar)))
        }
        let bytes: Data
        if source == .sina, String(data: data, encoding: .utf8) == nil, let text = GBKDecoder.decode(data) {
            bytes = Data(text.utf8)
        } else {
            bytes = data
        }
        guard let json = try? JSONSerialization.jsonObject(with: bytes) else { throw FeedIssue.notJSON }
        guard let ticker = SymbolEncoder.tencent(symbol) else { throw FeedIssue.format }
        switch source {
        case .tencent: return try tencent(json, ticker: ticker, calendar: calendar)
        case .sina: return try sina(json, ticker: ticker, day: day)
        case .eastmoney: return try reports(json, code: symbol.code, day: day)
        case .yahoo: throw FeedIssue.format
        }
    }

    // NSNumber also bridges JSON booleans. Never accept true as a price.
    private static func decimal(_ value: Any?) -> Decimal? {
        if let s = value as? String { return MarketNumber.parse(s) }
        guard let n = value as? NSNumber, String(cString: n.objCType) != "c" else { return nil }
        return MarketNumber.parse(n.stringValue)
    }
    private typealias Object = [String: Any]

    private static func tencent(_ json: Any, ticker: String, calendar: ResearchCalendar) throws -> FeedBatch {
        guard let root = json as? Object, decimal(root["code"]) == 0,
            let data = root["data"] as? Object
        else { throw FeedIssue.format }
        guard let series = data[ticker] as? Object else { throw FeedIssue.identity }
        // Never substitute an unadjusted series for the requested adjusted one.
        guard let rows = series["qfqday"] as? [[Any]], !rows.isEmpty, rows.count <= 640 else {
            throw FeedIssue.noRows
        }
        let eligible = Set(calendar.days)
        let multiplier = ticker.hasPrefix("sh688") || ticker.hasPrefix("sh689") ? 1.0 : 100.0
        var bars = [String: PriceBar]()
        for row in rows {
            guard row.count >= 6, let day = row[0] as? String, StatementDay.ordinal(day) != nil else {
                throw FeedIssue.format
            }
            guard eligible.contains(day) else { continue }
            let fields = row[1...5].compactMap { decimal($0).map { NSDecimalNumber(decimal: $0).doubleValue } }
            guard fields.count == 5, bars[day] == nil else { throw FeedIssue.format }
            let bar = PriceBar(
                day: day, open: fields[0], high: fields[2], low: fields[3], close: fields[1],
                volume: fields[4] * multiplier)
            guard bar.valid else { throw FeedIssue.format }
            bars[day] = bar
        }
        guard !bars.isEmpty else { throw FeedIssue.noRows }
        return FeedBatch(.bars(bars.values.sorted { $0.day < $1.day }), inputCount: rows.count)
    }

    static func sina(_ json: Any, ticker: String, day: String) throws -> FeedBatch {
        let trades = try sinaRows(json, ticker: ticker, day: day).map(\.print)
        return FeedBatch(.prints(TradeSample(day: day, trades: trades.sorted { $0.seconds < $1.seconds })))
    }

    // The bill feed labels buy/sell/neutral with U/D/E. Keep that vendor
    // classification separate from verified aggressor data in research.
    static func sinaRows(_ json: Any, ticker: String, day: String) throws -> [(
        print: TradePrint, label: TradePrint.Side
    )] {
        guard let rows = json as? [Object], rows.count <= 60 else { throw FeedIssue.format }
        guard !rows.isEmpty else { throw FeedIssue.noRows }
        var trades = [(print: TradePrint, label: TradePrint.Side)]()
        var ids = Set<String>()
        for row in rows {
            guard (row["symbol"] as? String)?.lowercased() == ticker else { throw FeedIssue.identity }
            for key in ["day", "date", "trade_date"] where row[key] != nil {
                guard (row[key] as? String) == day else { throw FeedIssue.delayed }
            }
            guard let time = row["ticktime"] as? String, let seconds = TradePrint.seconds(time),
                (33900...41460).contains(seconds) || (46800...54060).contains(seconds)
            else { throw FeedIssue.badTime }
            guard let price = decimal(row["price"]), price > 0, price < 1e8,
                let shares = decimal(row["volume"]), shares > 0, shares <= 1_000_000_000,
                let count = Int(NSDecimalNumber(decimal: shares).stringValue)
            else { throw FeedIssue.badSize }
            // Deduplicate only explicit exchange/vendor identifiers. Two real
            // executions can have identical time, quantity and price.
            if let id = row["trade_id"] ?? row["tick_id"] {
                let key = String(describing: id)
                guard !key.isEmpty, ids.insert(key).inserted else { throw FeedIssue.partial }
            }
            let label: TradePrint.Side
            switch row["kind"] as? String {
            case "U": label = .buy
            case "D": label = .sell
            default: label = .unknown
            }
            trades.append((TradePrint(seconds: seconds, price: price, shares: count, side: .unknown), label))
        }
        return trades
    }

    private static func reports(_ json: Any, code: String, day: String) throws -> FeedBatch {
        guard let root = json as? Object, let rows = root["data"] as? [Object] else { throw FeedIssue.format }
        guard !rows.isEmpty else { throw FeedIssue.noRows }
        guard rows.count <= 300, (decimal(root["TotalPage"]) ?? 1) <= 1,
            (decimal(root["hits"]) ?? 0) <= Decimal(rows.count)
        else { throw FeedIssue.partial }
        var papers = [String: AnalystReport]()
        for row in rows {
            guard row["stockCode"] as? String == code else { throw FeedIssue.identity }
            guard let date = row["publishDate"] as? String else { throw FeedIssue.format }
            let published = String(date.prefix(10))
            guard StatementDay.ordinal(published) != nil, published <= day else { throw FeedIssue.delayed }
            let rating: AnalystReport.Rating
            switch row["emRatingName"] as? String {
            case "买入", "增持", "强烈推荐", "推荐", "优于大市": rating = .positive
            case "中性", "持有", "同步大市": rating = .neutral
            case "卖出", "减持", "回避", "弱于大市": rating = .negative
            default: continue
            }
            guard let org = clean(row["orgSName"] ?? row["orgName"], max: 64) else { continue }
            let key = published + "." + org.lowercased()
            let title = clean(row["title"], max: 180)
            let id = (row["infoCode"] as? String).flatMap {
                $0.range(of: #"^AP[0-9]{10,30}$"#, options: .regularExpression) == nil ? nil : $0
            }
            let paper = AnalystReport(
                day: published, source: org, rating: rating, target: nil, title: title, infoCode: id)
            if let old = papers[key] {
                guard old.rating == rating else { throw FeedIssue.partial }
                continue
            }
            papers[key] = paper
        }
        guard !papers.isEmpty else { throw FeedIssue.noRows }
        return FeedBatch(.reports(papers.sorted { $0.key < $1.key }.map(\.value)), inputCount: rows.count)
    }

    private static func clean(_ value: Any?, max: Int) -> String? {
        guard let string = value as? String else { return nil }
        let result = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty, result.count <= max,
            !result.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else { return nil }
        return result
    }
}
