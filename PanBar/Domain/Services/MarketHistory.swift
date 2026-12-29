import Foundation

struct PriceBar: Codable, Sendable, Equatable, Identifiable {
    let day: String
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    let volume: Double?
    var id: String { day }
    var valid: Bool {
        StatementDay.ordinal(day) != nil && low >= 1e-12 && high <= 1e12
            && [open, close].allSatisfy { low <= $0 && $0 <= high }
            && (volume.map { ($0 == 0 || $0 >= 1e-12) && $0 < 1e18 } ?? true)
    }
    var location: Double? { high > low ? (close - low) / (high - low) : nil }
    var body: Double? { high > low ? abs(close - open) / (high - low) : nil }
    static func aggregate(_ rows: [Self]) -> Self? {
        guard let first = rows.first, let last = rows.last else { return nil }
        let volumes = rows.compactMap(\.volume)
        return Self(
            day: last.day, open: first.open, high: rows.map(\.high).max()!,
            low: rows.map(\.low).min()!, close: last.close,
            volume: volumes.count == rows.count ? volumes.reduce(0, +) : nil)
    }
}

enum ResearchError: LocalizedError {
    case malformed, noHistory, direction, changed
    var errorDescription: String? {
        switch self {
        case .malformed: return L("lab.bad")
        case .noHistory: return L("lab.empty")
        case .direction: return L("lab.tapeError")
        case .changed: return L("store.changed")
        }
    }
}

/// Calendar grid with deliberate holes. A verified week can end on Thursday.
/// No bar from an unfinished session may enter a rolling window.
struct ResearchCalendar: Sendable {
    struct Week: Sendable {
        var days = [String]()
        var verified = true
    }
    let market: Market
    var weeks = [Week]()
    var days = [String]()
    var uncertain = Set<String>()
    var halfDays = Set<String>()
    var last: String? { days.last }

    init(market: Market, now: Date, clock: MarketClock, depth: Int = 430) {
        self.market = market
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        cal.firstWeekday = 2
        let override = clock.activeOverride(market)
        let start = cal.date(byAdding: .day, value: -depth, to: now)!
        var cursor = cal.dateInterval(of: .weekOfYear, for: start)!.start
        let end = cal.dateInterval(of: .weekOfYear, for: now)!.end
        var week = Week()
        while cursor < end {
            let session = clock.day(market, at: cursor, override: override)
            if !session.verified { week.verified = false }
            if session.trades {
                week.days.append(session.id)
                if session.close(on: cursor).addingTimeInterval(900) <= now {
                    days.append(session.id)
                    if !session.verified { uncertain.insert(session.id) }
                    if session.kind == .early { halfDays.insert(session.id) }
                }
            }
            if cal.component(.weekday, from: cursor) == 1 {
                if !week.days.isEmpty { weeks.append(week) }
                week = Week()
            }
            cursor = cal.date(byAdding: .day, value: 1, to: cursor)!
        }
    }

    func weekEnding(_ day: String) -> Week? { weeks.last { $0.days.last == day } }

    static func date(_ day: String, market: Market) -> Date? {
        guard StatementDay.ordinal(day) != nil else { return nil }
        let fields = day.split(separator: "-").compactMap { Int($0) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        return cal.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2], hour: 12))
    }
}

struct ResearchSeries: Sendable {
    struct Slot: Identifiable, Sendable {
        let day: String
        let bar: PriceBar?
        var id: String { day }
    }
    var daily: [Slot]
    var weekly: [Slot]
    let dailyStats: TrendMetrics
    let weeklyStats: TrendMetrics
    let expected: Int
    let received: Int
    let verified: Bool
    init(rows: [PriceBar], calendar: ResearchCalendar, through day: String) {
        var byDay = [String: PriceBar]()
        for bar in rows where bar.valid && bar.day <= day { byDay[bar.day] = bar }
        let completed = calendar.days.prefix { $0 <= day }
        daily = completed.map { Slot(day: $0, bar: byDay[$0]) }
        let periods = calendar.weeks.filter { ($0.days.last ?? "") <= (completed.last ?? "") }
        weekly = periods.map { week in
            let found = week.days.compactMap { byDay[$0] }
            let ok = week.verified && found.count == week.days.count
            return Slot(day: week.days.last!, bar: ok ? PriceBar.aggregate(found) : nil)
        }
        let latest = periods.last
        expected = latest?.days.count ?? 0
        received = latest?.days.filter { byDay[$0] != nil }.count ?? 0
        verified = latest?.verified == true
        let days = daily.reversed().prefix { $0.bar != nil && !calendar.uncertain.contains($0.day) }.reversed()
            .compactMap(\.bar)
        let full = weekly.reversed().prefix { $0.bar != nil }.reversed().compactMap(\.bar)
        dailyStats = TrendMetrics(
            days, comparableVolume: days.suffix(21).allSatisfy { !calendar.halfDays.contains($0.day) })
        weeklyStats = TrendMetrics(full, comparableVolume: false)
    }
}

struct TrendMetrics: Sendable, Equatable {
    let count: Int
    var change, ma5, ma10, ma20, ma60, ema12, macd, signal, rsi, atr, k, d, j, upper, lower, relativeVolume: Double?
    init(_ rows: [PriceBar], comparableVolume: Bool = true) {
        count = rows.count
        guard let last = rows.last else { return }
        let prices = rows.map(\.close)
        func mean(_ n: Int) -> Double? { rows.count >= n ? prices.suffix(n).reduce(0, +) / Double(n) : nil }
        ma5 = mean(5)
        ma10 = mean(10)
        ma20 = mean(20)
        ma60 = mean(60)
        if let ma20 {
            let deviations = prices.suffix(20).reduce(0.0) { sum, price in
                let delta = price - ma20
                return sum + delta * delta
            }
            let spread = 2.0 * sqrt(deviations / 20.0)
            upper = ma20 + spread
            lower = ma20 - spread
        }
        guard rows.count >= 2 else { return }
        change = last.close / prices[prices.count - 2] - 1
        if comparableVolume, let volume = last.volume {
            let prior = rows.dropLast().suffix(20).compactMap(\.volume)
            let sum = prior.reduce(0, +)
            if prior.count == 20 && sum > 0 { relativeVolume = volume * 20 / sum }
        }
        func ema(_ values: [Double], _ n: Int) -> [Double] {
            guard values.count >= n else { return [] }
            var series = [values.prefix(n).reduce(0, +) / Double(n)]
            for value in values.dropFirst(n) {
                let previous = series.last!
                series.append(previous + (value - previous) * 2 / Double(n + 1))
            }
            return series
        }
        let fast = ema(prices, 12)
        ema12 = fast.last
        let differences = zip(fast.dropFirst(14), ema(prices, 26)).map { $0 - $1 }
        macd = differences.last
        signal = ema(differences, 9).last
        var up = 0.0
        var down = 0.0
        var tr = 0.0
        var slowK = 50.0
        var slowD = 50.0
        for i in 1..<rows.count {
            let bar = rows[i]
            let prev = prices[i - 1]
            let weight = i <= 14 ? 1.0 / Double(i) : 1.0 / 14
            up += (max(0, bar.close - prev) - up) * weight
            down += (max(0, prev - bar.close) - down) * weight
            tr += (max(bar.high, prev) - min(bar.low, prev) - tr) * weight
            if i >= 8 {
                let range = rows[(i - 8)...i]
                let lo = range.map(\.low).min()!
                let hi = range.map(\.high).max()!
                if hi == lo {
                    k = nil
                    d = nil
                    j = nil
                    slowK = 50
                    slowD = 50
                } else {
                    slowK = (2 * slowK + (bar.close - lo) / (hi - lo) * 100) / 3
                    slowD = (2 * slowD + slowK) / 3
                    k = slowK
                    d = slowD
                    j = 3 * slowK - 2 * slowD
                }
            }
        }
        if count >= 15 {
            atr = tr
            if up + down > 0 { rsi = 100 * up / (up + down) }
        }
    }
}
