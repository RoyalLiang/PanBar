import Foundation

/// Optional A-share snapshots. No other market, no automatic opt-in.
struct SinaProvider: QuoteProvider {
    let id = ProviderID.sina.rawValue
    let supportedMarkets: Set<Market> = [.a]
    let batchLimit = 50
    var http = HTTPClient(defaultHeaders: ["Referer": "https://finance.sina.com.cn/"])

    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        let pairs = symbols.filter(\.mainlandStock).compactMap { symbol in
            SymbolEncoder.tencent(symbol).map { ($0, symbol) }
        }
        guard !pairs.isEmpty else { return [:] }
        let names = pairs.map(\.0).joined(separator: ",")
        guard let url = URL(string: "https://hq.sinajs.cn/list=\(names)") else { throw ProviderError.empty }
        let text = try await http.fetchString(url: url, encoding: GBKDecoder.encoding, timeout: 3)
        return parse(text, symbols: Dictionary(pairs, uniquingKeysWith: { a, _ in a }))
    }

    func parse(_ raw: String, symbols: [String: SymbolID]) -> [SymbolID: Quote] {
        var output = [SymbolID: Quote]()
        let prefix = "var hq_str_"
        for chunk in raw.split(separator: ";") {
            let line = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(prefix), let delimiter = line.firstIndex(of: "=") else { continue }
            let code = String(line[..<delimiter].dropFirst(prefix.count))
            guard let symbol = symbols[code], symbol.mainlandStock, SymbolEncoder.tencent(symbol) == code else {
                continue
            }
            let text = line[line.index(after: delimiter)...].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let fields = text.components(separatedBy: ",")
            guard fields.count >= 32, let current = MarketNumber.parse(fields[3]), current > 0,
                let previous = MarketNumber.parse(fields[2]), previous > 0
            else { continue }
            let stamp =
                fields[30].replacingOccurrences(of: "-", with: "")
                + fields[31].replacingOccurrences(of: ":", with: "")
            let time = QuoteClock.compact(stamp, market: .a) ?? Quote.unknownTime
            let volume = MarketNumber.parse(fields[8]).map { $0 / 100 }
            output[symbol] = Quote(
                symbol: symbol, name: fields[0], price: current, prevClose: previous,
                open: MarketNumber.parse(fields[1]), high: MarketNumber.parse(fields[4]),
                low: MarketNumber.parse(fields[5]),
                volume: volume, currency: .cny, timestamp: time, isClosed: false,
                depth: MainlandDepth(fields: fields, start: 10, unit: .shares))
        }
        return output
    }
}
