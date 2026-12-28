import Foundation

/// This is a sampled history, not a reconstruction of missed ticks.
struct MarketActivity: Identifiable, Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case move, gap, close }
    var id = UUID().uuidString
    let kind: Kind
    let date: Date
    let portfolioID: UUID?
    var market: Market?
    var symbol: SymbolID?
    var from: Date?
    var previous: Decimal?
    var price: Decimal?
    var source: ProviderID?
    var currency: Currency?
    var session: String?
    var count: Int?

    var movePercent: Double? {
        guard let previous, previous > 0, let price else { return nil }
        return NSDecimalNumber(decimal: (price - previous) / previous).doubleValue * 100
    }
}

struct ActivityRecorder {
    private var anchors: [SymbolID: Quote] = [:]
    private var lastObservation: Date?
    private var scope: UUID?
    private var closed: [Market: MarketActivity] = [:]

    mutating func observe(_ snapshot: PortfolioSnapshot, clock: MarketClock) -> [MarketActivity] {
        if snapshot.portfolioID != scope { self = Self(); scope = snapshot.portfolioID }
        let now = snapshot.asOf
        var events: [MarketActivity] = []
        anchors = anchors.filter { snapshot.allQuotes[$0.key] != nil }
        let active = Set(Market.allCases.filter { clock.status($0, at: now) == .open })
        let valid = snapshot.freshQuotes.values.filter { active.contains($0.symbol.market) && $0.isRecent(at: now) }
        if !valid.isEmpty {
            if let prior = lastObservation, now.timeIntervalSince(prior) > 300 {
                events.append(MarketActivity(kind: .gap, date: now, portfolioID: scope, from: prior))
                anchors.removeAll()
            }
            lastObservation = now
        }
        for q in valid {
            guard let prior = anchors[q.symbol],
                  MarketClock.dateString(prior.timestamp, tz: q.symbol.market.timeZone) ==
                  MarketClock.dateString(q.timestamp, tz: q.symbol.market.timeZone) else {
                anchors[q.symbol] = q
                continue
            }
            guard q.timestamp >= prior.timestamp,
                  (q.price - prior.price).magnitude >= prior.price / 100 else { continue }
            events.append(MarketActivity(kind: .move, date: now, portfolioID: scope,
                                        market: q.symbol.market, symbol: q.symbol, from: prior.timestamp,
                                        previous: prior.price, price: q.price, source: q.source))
            anchors[q.symbol] = q
        }

        for (market, rows) in Dictionary(grouping: snapshot.attribution.rows, by: { $0.id.market }) {
            guard clock.status(market, at: now) == .closed,
                  !snapshot.attribution.gaps.keys.contains(where: { $0.market == market }),
                  let day = rows.first?.day, rows.allSatisfy({ $0.day == day }) else { continue }
            let amount = rows.map(\.profit).reduce(0,+)
            if let last = closed[market], last.session == day, last.price == amount, last.count == rows.count { continue }
            let id = [scope?.uuidString ?? "all", market.rawValue, day].joined(separator: ".")
            let event = MarketActivity(id: id, kind: .close, date: now, portfolioID: scope,
                                       market: market, price: amount, currency: market.defaultCurrency,
                                       session: day, count: rows.count)
            closed[market] = event
            events.append(event)
        }
        return events
    }
}
