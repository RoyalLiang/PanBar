import Foundation

struct Quote: Equatable, Codable, Sendable {
    let symbol: SymbolID
    let name: String
    let price: Decimal
    let prevClose: Decimal
    let open: Decimal?
    let high: Decimal?
    let low: Decimal?
    let volume: Decimal?
    let currency: Currency
    let timestamp: Date
    let isClosed: Bool
    var source: ProviderID? = nil
    var depth: MainlandDepth? = nil

    /// Receipt time must never make an undated price eligible for a notification.
    static let unknownTime = Date(timeIntervalSince1970: 0)

    var isValid: Bool {
        guard symbol.isValid, price > 0, prevClose > 0, currency == symbol.market.defaultCurrency else { return false }
        guard symbol.market == .a else { return true }
        // Missing fields are allowed. An impossible daily range is not a usable tick.
        if let high, high < price { return false }
        if let low, low <= 0 || low > price { return false }
        if let open, open > 0, open > (high ?? open) || open < (low ?? open) { return false }
        return (volume ?? 0) >= 0
    }

    func isRecent(at now: Date) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        let liveRange: ClosedRange<TimeInterval> = symbol.market == .a ? -5...30 : -60...300
        return isValid && !isClosed && timestamp > Self.unknownTime && liveRange.contains(age)
    }

    func isTimely(at now: Date, sessionClose: Date?) -> Bool {
        guard let sessionClose else { return isRecent(at: now) }
        return isValid && timestamp > Self.unknownTime && timestamp.timeIntervalSince(now) <= 60 &&
            MarketClock.matchesClose(timestamp, market: symbol.market, close: sessionClose)
    }

    var change: Decimal { price - prevClose }

    var changePct: Double {
        guard prevClose > 0 else { return 0 }
        let pct = (change / prevClose) as NSDecimalNumber
        return pct.doubleValue
    }
}
