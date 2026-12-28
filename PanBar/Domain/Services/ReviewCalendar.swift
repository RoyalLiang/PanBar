import Foundation

enum ReviewInterval: String, Codable, CaseIterable, Identifiable, Sendable {
    case samples, week, month
    var id: Self { self }
    var label: String {
        switch self {
        case .samples: return L("report.rolling")
        case .week: return L("report.week")
        case .month: return L("report.month")
        }
    }
}

struct ReportCoverage {
    let first: String
    let last: String
    let expected: Set<String>
    let verified: Bool

    var range: String { first + " – " + last }
    func complete(_ records: [SessionReturn]) -> Bool {
        verified && !expected.isEmpty && records.count == expected.count && Set(records.map(\.day)) == expected
    }
    func contains(_ row: SessionReturn) -> Bool { row.day >= first && row.day <= last }

    /// Full Monday–Sunday weeks or full calendar months in exchange time.
    static func window(_ selection: ReviewSelection, at now: Date, prior: Bool,
                       calendar: TradingCalendar = ExchangeSchedule()) -> Self? {
        guard selection.interval != .samples else { return nil }
        let market = selection.market
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        cal.firstWeekday = 2
        let unit: Calendar.Component = selection.interval == .week ? .weekOfYear : .month
        guard let current = cal.dateInterval(of: unit, for: now),
              let start = cal.date(byAdding: unit, value: prior ? -2 : -1, to: current.start),
              let end = cal.date(byAdding: unit, value: 1, to: start),
              let last = cal.date(byAdding: .day, value: -1, to: end) else { return nil }
        let dates = (0..<31).compactMap { offset -> ExchangeDay? in
            guard let date = cal.date(byAdding: .day, value: offset, to: start), date < end else { return nil }
            return calendar.day(market, at: date)
        }
        return Self(first: MarketClock.dateString(start, tz: market.timeZone),
                    last: MarketClock.dateString(last, tz: market.timeZone),
                    expected: Set(dates.filter(\.trades).map(\.id)), verified: dates.allSatisfy(\.verified))
    }
}
