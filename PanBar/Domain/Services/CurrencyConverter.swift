import Foundation

/// Rates are amounts of the pivot currency per one source unit.
struct CurrencyConverter: Sendable, Equatable {
    private let rates: [Currency: Decimal]
    private let dates: [Currency: Date]
    static let empty = CurrencyConverter(fromCache: [:])

    init(fromCache cache: [String: FXRate]) {
        var values: [Currency: Decimal] = [.cny: 1]
        var dates: [Currency: Date] = [:]
        for r in cache.values where r.to == .cny && r.from != .cny && r.rate > 0 {
            values[r.from] = r.rate
            dates[r.from] = r.asOf
        }
        rates = values
        self.dates = dates
    }

    init(usdcny: Decimal?, hkdcny: Decimal?) {
        var values: [Currency: Decimal] = [.cny: 1]
        if let rate = usdcny, rate > 0 { values[.usd] = rate }
        if let rate = hkdcny, rate > 0 { values[.hkd] = rate }
        rates = values
        dates = [:]
    }

    func convert(_ value: Decimal, from: Currency, to: Currency) -> Decimal? {
        if from == to { return value }
        guard let source = rates[from], let target = rates[to] else { return nil }
        return value * source / target
    }

    func isStale(from: Currency, to: Currency, at date: Date) -> Bool {
        from != to && [from, to].compactMap { dates[$0] }.contains { date.timeIntervalSince($0) > 86400 }
    }
}
