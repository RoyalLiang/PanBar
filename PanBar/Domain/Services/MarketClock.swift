import Foundation

/// 各市场交易时段判定。
///
/// 默认规则:
///   - A 股:09:30-11:30 + 13:00-15:00(Asia/Shanghai),周六/日休市
///   - 港股:09:30-12:00 + 13:00-16:00(Asia/Hong_Kong),周六/日休市
///   - 美股:09:30-16:00(America/New_York),周六/日休市
///
enum MarketStatus: Equatable, Sendable {
    case open
    case lunchBreak
    case closed
}

enum MarketOverride: String, Equatable, Sendable {
    case forceOpen = "open"
    case forceClosed = "closed"
}

protocol MarketOverrides: Sendable {
    func overrideValue(_ market: Market) -> String?
}

final class MarketClock: Sendable {
    private let settingsRepo: MarketOverrides?

    private let schedule: TradingCalendar

    init(settingsRepo: MarketOverrides? = nil, schedule: TradingCalendar = ExchangeSchedule()) {
        self.settingsRepo = settingsRepo
        self.schedule = schedule
    }

    func activeOverride(_ market: Market) -> String? { settingsRepo?.overrideValue(market) }

    func day(_ market: Market, at date: Date, override: String?) -> ExchangeDay {
        let day = schedule.day(market, at: date)
        guard let override, override.hasPrefix(day.id + ":"),
              let rule = MarketOverride(rawValue: String(override.dropFirst(day.id.count + 1))) else { return day }
        return ExchangeDay(id: day.id, market: market, kind: rule == .forceOpen ? .regular : .holiday, verified: true)
    }

    func exchangeDay(_ market: Market, at date: Date) -> ExchangeDay {
        day(market, at: date, override: settingsRepo?.overrideValue(market))
    }

    func status(_ market: Market, at date: Date = Date()) -> MarketStatus {
        let session = exchangeDay(market, at: date)
        guard session.trades else { return .closed }
        return statusByHours(market, at: date, close: session.closeMinute)
    }

    /// 不考虑周末/节假日,仅根据时段判断(午休 / 开盘 / 收盘)。
    /// forceOpen 用户认为今天该开,我们就跳过周末检查走这里。
    private func statusByHours(_ market: Market, at date: Date, close: Int) -> MarketStatus {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        let comps = cal.dateComponents([.hour, .minute], from: date)
        let minutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)

        if minutes > close { return .closed }
        switch market {
        case .a:
            if minutes >= 9 * 60 + 30 && minutes <= 11 * 60 + 30 { return .open }
            if minutes >= 13 * 60 && minutes <= 15 * 60 { return .open }
            if minutes > 11 * 60 + 30 && minutes < 13 * 60 { return .lunchBreak }
            return .closed
        case .hk:
            if minutes >= 9 * 60 + 30 && minutes <= 12 * 60 { return .open }
            if minutes >= 13 * 60 && minutes <= 16 * 60 { return .open }
            if minutes > 12 * 60 && minutes < 13 * 60 { return .lunchBreak }
            return .closed
        case .us:
            if minutes >= 9 * 60 + 30 && minutes <= 16 * 60 { return .open }
            return .closed
        }
    }

    /// The caller has already matched the exchange-local trading date. Mainland
    /// feeds sometimes timestamp the last price hours after the close. Do not
    /// apply that exception to US extended trading or change strict close rules.
    func canEstimateSession(with quote: Quote, at now: Date) -> Bool {
        let stamp = quote.timestamp, market = quote.symbol.market
        guard stamp > Quote.unknownTime, stamp <= now else { return false }
        // Mainland sessions have fixed hours. Avoid reading overrides from
        // SQLite again for every position after the day has been resolved.
        let session = market == .a ? schedule.day(market, at: stamp) : exchangeDay(market, at: stamp)
        if statusByHours(market, at: stamp, close: session.closeMinute) != .closed { return true }
        let close = session.close(on: stamp)
        return market == .a ? stamp >= close : Self.matchesClose(stamp, market: market, close: close)
    }

    /// A valid number may still be from a prior session. A lunch break uses
    /// the morning close. Closed days use the most recent scheduled trading session.
    func referenceClose(_ market: Market, at now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = market.timeZone
        let override = settingsRepo?.overrideValue(market)
        let status = status(market, at: now)
        if status == .lunchBreak {
            return calendar.date(bySettingHour: market == .a ? 11 : 12,
                                 minute: market == .a ? 30 : 0, second: 0, of: now) ?? now
        }
        for offset in 0...31 {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let session = day(market, at: date, override: override)
            let end = session.close(on: date)
            if session.trades && end <= now { return end }
        }
        return now
    }

    /// Allow for reporting lag and the Hong Kong closing auction.
    static func matchesClose(_ timestamp: Date, market: Market, close: Date) -> Bool {
        let offset = timestamp.timeIntervalSince(close)
        return offset >= -300 && offset <= (market == .hk ? 600 : 300)
    }

    /// 任一市场开盘则视为活跃。午休不算活跃(行情确实不动)。
    func anyOpen(at date: Date = Date()) -> Bool {
        for m in Market.allCases where status(m, at: date) == .open {
            return true
        }
        return false
    }

    /// Walk calendar days in exchange time. The current day is counted only after
    /// the final trading minute, never during lunch or before the open.
    func completedDays(_ market: Market, through now: Date, count: Int) -> [ExchangeDay] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = market.timeZone
        let override = settingsRepo?.overrideValue(market)
        return (0..<max(0, count)).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let session = day(market, at: date, override: override)
            guard !session.trades || session.close(on: date).addingTimeInterval(60) <= now else { return nil }
            return session
        }
    }

    static func dateString(_ date: Date, tz: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
