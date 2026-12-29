import Foundation

/// Top five displayed levels from one vendor snapshot. Never combine books
/// or infer executed trades. Empty levels at a daily limit are allowed.
struct MainlandDepth: Codable, Equatable, Sendable {
    struct Level: Codable, Equatable, Sendable {
        let price: Decimal
        let size: Decimal
    }
    enum Unit: String, Codable, Sendable { case lots, shares }
    let bids, asks: [Level]
    let unit: Unit

    init?(fields: [String], start: Int, unit: Unit) {
        guard start >= 0, fields.count >= start + 20 else { return nil }
        func side(at index: Int, bid: Bool) -> [Level]? {
            var levels = [Level]()
            var ended = false
            for i in 0..<5 {
                let offset = index + i * 2
                let p = fields[offset + (unit == .lots ? 0 : 1)]
                let v = fields[offset + (unit == .lots ? 1 : 0)]
                guard let price = MarketNumber.parse(p.isEmpty ? "0" : p),
                    let size = MarketNumber.parse(v.isEmpty ? "0" : v)
                else { return nil }
                if price == 0 && size == 0 {
                    ended = true
                    continue
                }
                guard !ended, price > 0, price < 1e9, size > 0, size <= 1e12 else { return nil }
                if let previous = levels.last, bid ? price >= previous.price : price <= previous.price { return nil }
                levels.append(Level(price: price, size: size))
            }
            return levels
        }
        guard let buy = side(at: start, bid: true), let sell = side(at: start + 10, bid: false),
            !buy.isEmpty || !sell.isEmpty
        else { return nil }
        if let a = buy.first, let b = sell.first, a.price >= b.price { return nil }
        bids = buy
        asks = sell
        self.unit = unit
    }

    var spread: Decimal? {
        guard let bid = bids.first, let ask = asks.first else { return nil }
        return ask.price - bid.price
    }
    var imbalance: Double? {
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        let buy = bids.reduce(Decimal.zero) { $0 + $1.size }
        let sell = asks.reduce(Decimal.zero) { $0 + $1.size }
        guard buy + sell > 0 else { return nil }
        return NSDecimalNumber(decimal: (buy - sell) / (buy + sell)).doubleValue
    }
}

/// Only Shanghai/Shenzhen stocks, where both sources use the same currency
/// and the size unit is known. Do not assume ETF, bond or B-share conventions.
extension SymbolID {
    var mainlandStock: Bool {
        market == .a && isValid && ["60", "68", "00", "30"].contains(String(code.prefix(2)))
    }
}

enum QuoteClock {
    static func compact(_ raw: String, market: Market) -> Date? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 14, bytes.allSatisfy({ (48...57).contains($0) }) else { return nil }
        func pair(_ i: Int) -> Int { Int(bytes[i] - 48) * 10 + Int(bytes[i + 1] - 48) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        let parts = DateComponents(
            year: pair(0) * 100 + pair(2), month: pair(4), day: pair(6),
            hour: pair(8), minute: pair(10), second: pair(12))
        return parts.isValidDate(in: cal) ? cal.date(from: parts) : nil
    }
}
