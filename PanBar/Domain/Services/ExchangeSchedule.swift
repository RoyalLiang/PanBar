import Foundation

struct ExchangeDay: Equatable, Sendable, Identifiable {
    enum Kind: Sendable { case regular, early, holiday, weekend }
    let id: String
    let market: Market
    let kind: Kind
    let verified: Bool
    var trades: Bool { kind == .regular || kind == .early }
    var closeMinute: Int {
        if kind == .early { return market == .hk ? 720 : 780 }
        return market == .a ? 900 : 960
    }

    func close(on date: Date) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        return cal.date(bySettingHour: closeMinute / 60, minute: closeMinute % 60, second: 0, of: date) ?? date
    }
}

protocol TradingCalendar: Sendable {
    func day(_ market: Market, at date: Date) -> ExchangeDay
}

/// Offline weekday exceptions. Sources and limits are in docs/CALENDAR.md.
/// Dates are local to the exchange. A mainland make-up workday is not a session.
struct ExchangeSchedule: TradingCalendar {
    private static let closed: [Market: [Int: Set<Int>]] = [
        .a: [
            2024: [101,209,212,213,214,215,216,404,405,501,502,503,610,916,917,1001,1002,1003,1004,1007],
            2025: [101,128,129,130,131,203,204,404,501,502,505,602,1001,1002,1003,1006,1007,1008],
            2026: [101,102,216,217,218,219,220,223,406,501,504,505,619,925,1001,1002,1005,1006,1007],
            2027: [101,205,208,209,210,211,212,405,503,504,505,609,915,1001,1004,1005,1006,1007]
        ],
        .hk: [
            2024: [101,212,213,329,401,404,501,515,610,701,906,918,1001,1011,1225,1226],
            2025: [101,129,130,131,404,418,421,501,505,701,1001,1007,1029,1225,1226],
            2026: [101,217,218,219,403,406,407,501,525,619,701,1001,1019,1225],
            2027: [101,208,209,326,329,405,513,609,701,916,1001,1008,1227]
        ],
        .us: [
            2024: [101,115,219,329,527,619,704,902,1128,1225],
            2025: [101,109,120,217,418,526,619,704,901,1127,1225],
            2026: [101,119,216,403,525,619,703,907,1126,1225],
            2027: [101,118,215,326,531,618,705,906,1125,1224]
        ]
    ]
    private static let early: [Market: Set<Int>] = [
        .hk: [20240209,20241224,20241231,20250128,20251224,20251231,20260216,20261224,20261231,
              20270205,20271224,20271231],
        .us: [20240703,20241129,20241224,20250703,20251128,20251224,20261127,20261224,20271126]
    ]

    func day(_ market: Market, at date: Date) -> ExchangeDay {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        let d = cal.dateComponents([.year, .month, .day, .weekday], from: date)
        let year = d.year ?? 0
        let code = (d.month ?? 0) * 100 + (d.day ?? 0)
        let holidays = Self.closed[market]?[year]
        let kind: ExchangeDay.Kind
        if d.weekday == 1 || d.weekday == 7 { kind = .weekend }
        else if holidays?.contains(code) == true { kind = .holiday }
        else if Self.early[market]?.contains(year * 10000 + code) == true { kind = .early }
        else { kind = .regular }
        let known = holidays != nil && !(market == .a && year == 2027)
        return ExchangeDay(id: String(format: "%04d-%02d-%02d", year, d.month ?? 0, d.day ?? 0),
                           market: market, kind: kind, verified: known || kind == .weekend)
    }
}
