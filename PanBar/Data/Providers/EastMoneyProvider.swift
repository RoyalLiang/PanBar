import Foundation

struct EastMoneyProvider: QuoteProvider {
    let id = ProviderID.eastmoney.rawValue
    let supportedMarkets = ProviderID.eastmoney.markets
    var http = HTTPClient(defaultHeaders: ["Referer": "https://quote.eastmoney.com/"])

    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        let pairs = symbols.compactMap { s in SymbolEncoder.eastMoney(s).map { ($0, s) } }
        guard !pairs.isEmpty else { return [:] }
        let url = try EastMoneyRow.request(secids: pairs.map { $0.0 })
        return try parse(await http.fetchData(url: url, timeout: symbols.first?.market == .a ? 3 : 6), encodedPairs: pairs)
    }

    func parse(_ data: Data, encodedPairs: [(String, SymbolID)]) throws -> [SymbolID: Quote] {
        let lookup = Dictionary(encodedPairs, uniquingKeysWith: { first, _ in first })
        var result: [SymbolID: Quote] = [:]
        for row in try EastMoneyRow.decode(data) {
            guard let key = row.secid, let symbol = lookup[key], let prices = row.prices else { continue }
            let time = row.number("f124").map { Date(timeIntervalSince1970: NSDecimalNumber(decimal: $0).doubleValue) }
            result[symbol] = Quote(
                symbol: symbol, name: row.string("f14") ?? symbol.code,
                price: prices.current, prevClose: prices.previous, open: row.number("f17"),
                high: row.number("f15"), low: row.number("f16"), volume: row.number("f5"),
                currency: symbol.market.defaultCurrency, timestamp: time ?? Quote.unknownTime, isClosed: false
            )
        }
        return result
    }
}
