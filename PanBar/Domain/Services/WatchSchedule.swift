import Foundation

enum WatchTopic: String, Codable, CaseIterable, Sendable {
    case profit, focus
    var title: String { self == .profit ? L("watch.profit") : L("watch.focus") }
}

struct WatchTimes: Codable, Equatable, Sendable {
    var enabled = false
    var minutes: [Int]
    var valid: Bool {
        (1...3).contains(minutes.count) && Set(minutes).count == minutes.count
            && minutes.allSatisfy { (0..<1440).contains($0) }
    }
}

struct WatchSettings: Codable, Equatable, Sendable {
    enum Days: String, Codable, Sendable, CaseIterable {
        case weekdays, every, mainland
        var title: String {
            switch self {
            case .every: return L("watch.every")
            case .weekdays: return L("watch.weekdays")
            case .mainland: return L("watch.mainland")
            }
        }
    }
    var profit = WatchTimes(minutes: [15 * 60 + 15])
    var focus = WatchTimes(minutes: [9 * 60 + 25, 14 * 60 + 50])
    var days = Days.weekdays
    var details = false
    var sound = true
    var monitoring = false
    var keepAwake: Bool?
    var connectionAlerts: Bool?
    var blockPolicy: LargeTradePolicy?
    var reviewMoves = false
    var signals = true
    var risk = true
    var move = 3
    var drawdown = 2
    var includeWatchlist = true
    var valid: Bool {
        profit.valid && focus.valid && (1...20).contains(move) && (1...20).contains(drawdown)
            && largeTrades.valid && (!monitoring || signals || risk || largeTrades.enabled)
    }
    var enabled: Bool { profit.enabled || focus.enabled || monitoring }
    func symbols(in snap: PortfolioSnapshot) -> Set<SymbolID> {
        var ids = Set(snap.positions.map(\.holding.symbol))
        if includeWatchlist { ids.formUnion(snap.watchlist.map(\.symbol)) }
        return ids
    }

    /// Up to 42 distinct one-shot calendar requests. Never round a nonexistent
    /// local time through the spring DST gap or deliver twice in the fall.
    func upcoming(after now: Date, zone: TimeZone, clock: MarketClock) -> [WatchReminder] {
        guard valid && (profit.enabled || focus.enabled) else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var result = [WatchReminder]()
        for offset in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: now)) else { continue }
            if days == .weekdays && [1, 7].contains(cal.component(.weekday, from: day)) { continue }
            for topic in WatchTopic.allCases {
                let times = topic == .profit ? profit : focus
                guard times.enabled else { continue }
                for minute in times.minutes {
                    guard
                        let target = cal.date(
                            bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day,
                            matchingPolicy: .strict, repeatedTimePolicy: .first),
                        cal.isDate(target, inSameDayAs: day), target > now
                    else { continue }
                    if days == .mainland && !clock.exchangeDay(.a, at: target).trades { continue }
                    result.append(WatchReminder(topic: topic, date: target))
                }
            }
        }
        return result.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }
}

struct WatchReminder: Identifiable, Equatable, Sendable {
    static let prefix = "panbar.watch."
    let topic: WatchTopic
    let date: Date
    var id: String { Self.prefix + topic.rawValue + "." + String(Int(date.timeIntervalSince1970)) }

    func content(
        settings: WatchSettings, snapshot: PortfolioSnapshot, privateMode: Bool,
        now: Date, clock: MarketClock, reports: [WatchReport] = []
    ) -> String {
        guard !privateMode && settings.details else { return L("watch.generic") }
        let scope = snapshot.portfolioName ?? L("portfolio.all")
        func usable(_ id: SymbolID) -> Bool {
            guard let quote = snapshot.allQuotes[id], snapshot.freshSymbols.contains(id), !snapshot.estimated(id),
                quote.symbol == id
            else { return false }
            let close = clock.status(id.market, at: now) == .open ? nil : clock.referenceClose(id.market, at: now)
            return quote.isTimely(at: now, sessionClose: close)
        }
        switch topic {
        case .profit:
            let day = snapshot.attribution
            guard !snapshot.staleFX, let total = day.total, day.days.count == 1,
                day.rows.allSatisfy({ row in
                    row.converted != nil && usable(row.id)
                        && row.day == MarketClock.dateString(now, tz: row.id.market.timeZone)
                })
            else { return L("watch.incomplete") }
            let amount = (total > 0 ? "+" : "") + snapshot.baseCurrency.format(total)
            let gain = day.capital.flatMap {
                $0 > 0 ? ResearchSignal.pct(NSDecimalNumber(decimal: total / $0).doubleValue) : nil
            }
            return [scope, amount, gain].compactMap { $0 }.joined(separator: " · ")
        case .focus:
            let ids = settings.symbols(in: snapshot)
            let movers = ids.filter(usable).compactMap { snapshot.allQuotes[$0] }.sorted {
                let first = abs($0.changePct)
                let second = abs($1.changePct)
                return first == second ? $0.symbol.description < $1.symbol.description : first > second
            }
            var parts = movers.prefix(3).map { quote in
                let day = MarketClock.dateString(quote.timestamp, tz: quote.symbol.market.timeZone)
                return "\(quote.symbol.code) \(day.suffix(5)) \(String(format: "%+.2f%%", quote.changePct * 100))"
            }
            if let report = reports.first(where: { ids.contains($0.symbol) && $0.important }) {
                parts.append("\(report.symbol.code) \(report.day) · \(report.headline)")
            }
            guard !parts.isEmpty else { return L("watch.noFocus") }
            return scope + " · " + parts.joined(separator: "  ")
        }
    }
}
