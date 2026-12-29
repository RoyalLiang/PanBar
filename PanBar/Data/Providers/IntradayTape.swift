import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Intraday samples never enter closing research. The two vendors have
/// different volume semantics. Do not merge rows or infer the aggressor.
struct IntradayTape: Sendable {
    struct Row: Sendable {
        let time: String
        let price: Decimal
        let quantity: Int
        var label: TradePrint.Side = .unknown
    }
    let source: ProviderID
    let symbol: SymbolID
    let rows: [Row]
    let latest: Date

    static func fetch(_ source: ProviderID, quote: Quote) async throws -> Self {
        let raw = try await bytes(source, quote: quote)
        return try decode(raw, source: source, quote: quote, now: Date())
    }

    static func bytes(_ source: ProviderID, quote: Quote) async throws -> Data {
        try await MarketResearchFeed.attempt(allowCompactRetry: true) { compact in
            let request = try request(source, quote: quote, now: Date(), compact: compact)
            return try await MarketResearchFeed.read(request)
        }
    }

    static func request(_ source: ProviderID, quote: Quote, now: Date, compact: Bool) throws -> URLRequest {
        guard quote.symbol.mainlandStock, quote.isRecent(at: now), MarketClock().status(.a, at: now) == .open,
            let id = SymbolEncoder.eastMoney(quote.symbol), let ticker = SymbolEncoder.tencent(quote.symbol)
        else { throw FeedIssue.delayed }
        let url: String
        let referer: String
        switch source {
        case .eastmoney:
            url =
                "https://push2.eastmoney.com/api/qt/stock/details/get?secid=\(id)&fields1=f1,f2,f3,f4,f5&fields2=f51,f52,f53,f54,f55&pos=-\(compact ? 30 : 60)&iscca=1&invt=2"
            referer = "https://quote.eastmoney.com/"
        case .sina:
            let day = MarketClock.dateString(now, tz: Market.a.timeZone)
            url =
                "https://vip.stock.finance.sina.com.cn/quotes_service/api/json_v2.php/CN_Bill.GetBillList?symbol=\(ticker)&num=\(compact ? 30 : 60)&page=1&sort=ticktime&asc=0&volume=0&amount=0&type=0&day=\(day)"
            referer = "https://vip.stock.finance.sina.com.cn/quotes_service/view/cn_bill.php?symbol=\(ticker)"
        default: throw FeedIssue.unavailable
        }
        guard let endpoint = URL(string: url) else { throw FeedIssue.format }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue(HTTPClient.defaultUA, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func decode(_ data: Data, source: ProviderID, quote: Quote, now: Date) throws -> Self {
        let symbol = quote.symbol
        let clock = MarketClock()
        let day = MarketClock.dateString(now, tz: Market.a.timeZone)
        guard symbol.mainlandStock, quote.isRecent(at: now), clock.status(.a, at: now) == .open,
            clock.status(.a, at: quote.timestamp) == .open, let high = quote.high, let low = quote.low,
            day == MarketClock.dateString(quote.timestamp, tz: Market.a.timeZone)
        else { throw FeedIssue.delayed }
        guard !data.isEmpty, data.count <= 262144 else { throw FeedIssue.partial }
        var bytes = data
        if source == .sina, String(data: data, encoding: .utf8) == nil, let text = GBKDecoder.decode(data) {
            bytes = Data(text.utf8)
        }
        guard let json = try? JSONSerialization.jsonObject(with: bytes) else { throw FeedIssue.notJSON }
        let rows: [Row]
        switch source {
        case .sina:
            guard let ticker = SymbolEncoder.tencent(symbol) else { throw FeedIssue.identity }
            rows = try MarketResearchFeed.sinaRows(json, ticker: ticker, day: day).map { pair in
                Row(time: pair.print.time, price: pair.print.price, quantity: pair.print.shares, label: pair.label)
            }
        case .eastmoney:
            guard let top = json as? [String: Any], let payload = top["data"] as? [String: Any],
                let code = payload["code"] as? String, let market = payload["market"] as? Int,
                "\(market).\(code)" == SymbolEncoder.eastMoney(symbol)
            else { throw FeedIssue.identity }
            for key in ["day", "date", "trade_date"] where payload[key] != nil {
                guard
                    (payload[key] as? String)?.replacingOccurrences(of: "-", with: "")
                        == day.replacingOccurrences(of: "-", with: "")
                else { throw FeedIssue.delayed }
            }
            guard let details = payload["details"] as? [String], (1...60).contains(details.count) else {
                throw FeedIssue.noRows
            }
            rows = try details.map { raw in
                let fields = raw.components(separatedBy: ",")
                guard fields.count >= 3, let value = MarketNumber.parse(fields[1]), let size = Int(fields[2]),
                    (1...1_000_000_000).contains(size)
                else { throw FeedIssue.badSize }
                return Row(time: fields[0], price: value, quantity: size)
            }
        default: throw FeedIssue.unavailable
        }
        let ordered = rows.sorted { $0.time > $1.time }
        for row in ordered {
            guard let seconds = TradePrint.seconds(row.time),
                (33900...41459).contains(seconds) || (46800...54059).contains(seconds)
            else { throw FeedIssue.badTime }
            guard row.price >= low - 0.005, row.price <= high + 0.005 else { throw FeedIssue.delayed }
        }
        guard let last = ordered.first,
            let latest = QuoteClock.compact((day + last.time).filter(\.isNumber), market: .a),
            (-5...90).contains(now.timeIntervalSince(latest)), abs(last.price - quote.price) <= quote.price * 0.02
        else { throw FeedIssue.delayed }
        return Self(source: source, symbol: symbol, rows: ordered, latest: latest)
    }
}
