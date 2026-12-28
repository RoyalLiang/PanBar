import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

protocol HistoricalBarProvider: Sendable {
    func history(_ symbol: SymbolID, calendar: ResearchCalendar) async throws -> [PriceBar]
}

struct YahooHistory: HistoricalBarProvider {
    func history(_ symbol: SymbolID, calendar: ResearchCalendar) async throws -> [PriceBar] {
        guard symbol.isValid, let code = SymbolEncoder.yahoo(symbol),
            let url = URL(
                string:
                    "https://query1.finance.yahoo.com/v8/finance/chart/\(code)?interval=1d&range=1y&includePrePost=false&events=div%2Csplits"
            )
        else { throw ResearchError.noHistory }
        let data = try await HTTPClient().fetchData(url: url, timeout: 15)
        return try Self.decode(data, symbol: symbol, calendar: calendar)
    }

    private struct Envelope: Decodable {
        let chart: Chart
        struct Chart: Decodable { let result: [Result]? }
        struct Result: Decodable {
            let meta: Meta
            let timestamp: [Int]
            let indicators: Indicators
        }
        struct Meta: Decodable { let symbol, currency, dataGranularity: String }
        struct Indicators: Decodable {
            let quote: [Prices]
            let adjclose: [Adjusted]?
        }
        struct Adjusted: Decodable { let adjclose: [Double?] }
        struct Prices: Decodable {
            let open, high, low, close: [Double?]
            let volume: [Double?]?
        }
    }

    /// Apply the same adjusted-close factor to all four prices. Never combine
    /// two vendors' prices or substitute raw prices for missing adjusted bars.
    static func decode(_ data: Data, symbol: SymbolID, calendar: ResearchCalendar) throws -> [PriceBar] {
        guard data.count <= 2_097_152, symbol.market == calendar.market,
            let row = try JSONDecoder().decode(Envelope.self, from: data).chart.result?.first,
            row.meta.symbol.uppercased() == SymbolEncoder.yahoo(symbol)?.uppercased(),
            row.meta.currency == symbol.market.defaultCurrency.rawValue,
            row.meta.dataGranularity == "1d", let prices = row.indicators.quote.first,
            let adjusted = row.indicators.adjclose?.first?.adjclose
        else { throw ResearchError.malformed }
        let n = row.timestamp.count
        guard n <= 400, [prices.open, prices.high, prices.low, prices.close, adjusted].allSatisfy({ $0.count == n }),
            prices.volume == nil || prices.volume?.count == n
        else { throw ResearchError.malformed }
        let days = Set(calendar.days)
        var series = [String: PriceBar]()
        for (i, stamp) in row.timestamp.enumerated() {
            guard stamp > 0 && stamp < 4_102_444_800 else { throw ResearchError.malformed }
            let day = MarketClock.dateString(Date(timeIntervalSince1970: Double(stamp)), tz: symbol.market.timeZone)
            guard days.contains(day), let o = prices.open[i], let h = prices.high[i], let l = prices.low[i],
                let c = prices.close[i], let adj = adjusted[i], c > 0, adj > 0
            else { continue }
            let factor = adj / c
            let bar = PriceBar(
                day: day, open: o * factor, high: h * factor, low: l * factor,
                close: c * factor, volume: prices.volume?[i] ?? nil)
            guard bar.valid, series[day] == nil else { throw ResearchError.malformed }
            series[day] = bar
        }
        guard !series.isEmpty else { throw ResearchError.noHistory }
        return series.values.sorted { $0.day < $1.day }
    }
}

enum ResearchFile: String, CaseIterable, Identifiable, Sendable {
    case bars, prints, reports
    var id: String { rawValue }
    var header: String {
        switch self {
        case .bars: return "market,code,date,open,high,low,close,volume"
        case .prints: return "market,code,date,time,id,price,shares,side"
        case .reports: return "market,code,date,source,rating,target,currency"
        }
    }
    var title: String {
        switch self {
        case .bars: return L("lab.bars")
        case .prints: return L("lab.prints")
        case .reports: return L("lab.reports")
        }
    }

    /// Optional user-provided CSV feed. No credentials, query strings,
    /// automatic requests, symbol substitution or redirects.
    static func download(_ address: String) async throws -> Data {
        guard let parts = URLComponents(string: address), parts.scheme == "https",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
            parts.query == nil, parts.fragment == nil, let url = parts.url
        else { throw ResearchError.malformed }
        let session = AnalysisTransport.session(.ephemeral)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: url, timeoutInterval: 20)
        #if os(macOS)
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            response.expectedContentLength <= 2_097_152
        else { throw ResearchError.malformed }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_097_152 else { throw ResearchError.malformed }
            data.append(byte)
        }
        #else
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 2_097_152 else {
            throw ResearchError.malformed
        }
        #endif
        return data
    }

    func parse(_ data: Data, symbol: SymbolID, calendar: ResearchCalendar, now: Date) throws -> ResearchImport {
        guard data.count <= 2_097_152, symbol.isValid, calendar.market == symbol.market,
            let text = String(data: data, encoding: .utf8)
        else { throw ResearchError.malformed }
        let names = header.components(separatedBy: ",")
        let rows = try CSVPortfolioIO.rows(text, header: names, required: names.count, maxRecords: 20_001)
        guard !rows.isEmpty else { throw ResearchError.malformed }
        let validDays = Set(calendar.days)
        let today = MarketClock.dateString(now, tz: symbol.market.timeZone)
        var bars = [String: PriceBar]()
        var tape = [String: TradePrint]()
        var papers = [String: AnalystReport]()
        var printDay: String?
        for (offset, r) in rows.enumerated() {
            let error = CSVFailure(row: offset + 2)
            guard r.count == names.count, r[0].lowercased() == symbol.market.rawValue,
                SymbolID(code: r[1], market: symbol.market) == symbol, StatementDay.ordinal(r[2]) != nil,
                r[2] <= today
            else { throw error }
            let day = r[2]
            func number(_ i: Int) throws -> Double {
                guard let value = Double(r[i]), value.isFinite, value >= 0, value <= 1e15 else { throw error }
                return value
            }
            switch self {
            case .bars:
                let bar = try PriceBar(
                    day: day, open: number(3), high: number(4), low: number(5), close: number(6),
                    volume: r[7].isEmpty ? nil : number(7))
                guard validDays.contains(day), bar.valid, bars[day] == nil else { throw error }
                bars[day] = bar
            case .prints:
                guard day == (printDay ?? day), validDays.contains(day),
                    let time = TradePrint.seconds(r[3]), !r[4].isEmpty, r[4].utf8.count <= 80,
                    let px = MarketNumber.parse(r[5]), px > 0, px <= 1e10,
                    let size = Int(r[6]), size > 0, size <= 1_000_000_000,
                    let side = TradePrint.Side(rawValue: r[7].lowercased())
                else { throw error }
                let trade = TradePrint(seconds: time, price: px, shares: size, side: side)
                if let old = tape[r[4]], old != trade { throw ResearchError.direction }
                tape[r[4]] = trade
                printDay = day
            case .reports:
                let source = r[3].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !source.isEmpty, source.count <= 64, !source.contains(where: { $0.isNewline }),
                    let rating = AnalystReport.Rating(rawValue: r[4].lowercased()),
                    r[6].uppercased() == symbol.market.defaultCurrency.rawValue
                else { throw error }
                let target = r[5].isEmpty ? nil : try number(5)
                let key = day + "." + source.lowercased()
                guard target != 0, papers[key] == nil else { throw error }
                papers[key] = AnalystReport(day: day, source: source, rating: rating, target: target)
            }
        }
        switch self {
        case .bars: return .bars(bars.values.sorted { $0.day < $1.day })
        case .prints:
            let trades = tape.sorted { $0.key < $1.key }.map(\.value).sorted { $0.seconds < $1.seconds }
            return .prints(TradeSample(day: printDay!, trades: trades))
        case .reports:
            return .reports(papers.sorted { $0.key < $1.key }.map(\.value))
        }
    }
}

enum ResearchImport: Sendable {
    case bars([PriceBar])
    case prints(TradeSample)
    case reports([AnalystReport])
    var count: Int {
        switch self {
        case .bars(let rows): return rows.count
        case .prints(let sample): return sample.trades.count
        case .reports(let rows): return rows.count
        }
    }
}
