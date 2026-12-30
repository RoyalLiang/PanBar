import Foundation

/// A selected local file from a single broker terminal session. Account
/// credentials, raw execution IDs and portfolio write access stay outside it.
struct BrokerFeed: Sendable {
    enum Failure: LocalizedError {
        case format, changed, stale, conflict, stopped
        var errorDescription: String? {
            switch self {
            case .format: return L("link.invalid")
            case .changed: return L("link.changed")
            case .stale: return L("link.stale")
            case .conflict: return L("link.conflict")
            case .stopped: return L("link.stopped")
            }
        }
    }

    struct Fill: Decodable, Equatable, Sendable {
        let reference, code, time, side: String
        let shares: Int
        let price: String
        let fee: String?
    }

    struct Snapshot: Equatable, Sendable {
        private struct File: Decodable {
            struct Item: Decodable {
                let code: String
                let total, sellable: Int
            }
            let version: Int
            let broker, source, capturedAt, cash: String
            let connection: UUID
            let positions: [Item]
            let fills: [Fill]
        }

        let broker: BrokerSimulation.Broker
        let source: String
        let connection: UUID
        let capturedAt: String
        let date: Date
        let cash: Decimal
        let positions: [String: BrokerSimulation.Position]
        let fills: [String: Fill]

        init(_ bytes: Data, broker: BrokerSimulation.Broker, now: Date) throws {
            guard bytes.count <= CashImport.limit, let file = try? JSONDecoder().decode(File.self, from: bytes),
                  file.version == 1, file.broker == broker.rawValue,
                  file.source == "xtquant" || (file.source == "emt" && broker == .eastmoney),
                  let date = QuoteClock.compact(file.capturedAt, market: .a), date <= now,
                  let cash = BrokerSimulation.money(file.cash),
                  file.positions.count <= 10000, file.fills.count <= 10000 else { throw Failure.format }
            var positions: [String: BrokerSimulation.Position] = [:]
            for item in file.positions {
                guard BrokerSimulation.supports(item.code), positions[item.code] == nil,
                      (0...9_999_999_999).contains(item.total), (0...item.total).contains(item.sellable)
                else { throw Failure.format }
                positions[item.code] = .init(total: item.total, sellable: item.sellable)
            }
            var fills: [String: Fill] = [:]
            for item in file.fills {
                guard item.reference.utf8.count == 64, item.reference.utf8.allSatisfy({
                    (48...57).contains($0) || (97...102).contains($0)
                }), BrokerSimulation.supports(item.code), ["buy", "sell"].contains(item.side),
                      let execution = QuoteClock.compact(item.time, market: .a), execution <= date,
                      item.time.prefix(8) == file.capturedAt.prefix(8),
                      let price = BrokerSimulation.money(item.price), price > 0, price < 1_000_000,
                      (1...1_000_000).contains(item.shares),
                      item.fee == nil || BrokerSimulation.money(item.fee ?? "") != nil else { throw Failure.format }
                if let old = fills[item.reference], old != item { throw Failure.conflict }
                fills[item.reference] = item
            }
            self.broker = broker
            source = file.source
            connection = file.connection
            capturedAt = file.capturedAt
            self.date = date
            self.cash = cash
            self.positions = positions
            self.fills = fills
        }

        func isCurrent(at now: Date) -> Bool {
            (0...120).contains(now.timeIntervalSince(date)) &&
                MarketClock.dateString(date, tz: Market.a.timeZone) == MarketClock.dateString(now, tz: Market.a.timeZone)
        }

        var simulation: BrokerSimulation {
            BrokerSimulation(broker: broker, source: source, capturedAt: capturedAt, cash: cash, positions: positions)
        }
    }

    struct Reconciliation: Equatable, Sendable {
        let added: Int
        let cashMovement, tradeMovement: Decimal
        let missingFees: Int
        let differences: [String: Int]
        var residual: Decimal { cashMovement - tradeMovement }
        var matches: Bool { residual == 0 && differences.isEmpty && missingFees == 0 }
    }

    private(set) var current: Snapshot
    private let opening: Snapshot
    private(set) var authorized = false
    private(set) var result: Reconciliation?

    init(preview: Snapshot) { opening = preview; current = preview }

    mutating func authorize(at now: Date) throws {
        guard current.isCurrent(at: now) else { throw Failure.stale }
        authorized = true
    }

    mutating func revoke() { authorized = false }

    /// Compare against the original snapshot so a prior discrepancy stays
    /// visible across subsequent refreshes. Never infer fills from cash deltas.
    mutating func refresh(_ data: Data, now: Date) throws {
        guard authorized else { throw Failure.stopped }
        do {
            let next = try Snapshot(data, broker: current.broker, now: now)
            guard next.connection == opening.connection, next.source == opening.source,
                  next.capturedAt.prefix(8) == opening.capturedAt.prefix(8) else { throw Failure.changed }
            guard next.isCurrent(at: now), next.date >= current.date else { throw Failure.stale }
            guard next != current else { return }
            guard next.date > current.date,
                  current.fills.allSatisfy({ next.fills[$0.key] == $0.value }) else { throw Failure.conflict }
            let new = next.fills.values.filter { opening.fills[$0.reference] == nil }
            var expected = opening.positions.mapValues(\.total)
            var missing = 0
            var net = Decimal.zero
            for fill in new {
                let delta = fill.side == "buy" ? fill.shares : -fill.shares
                expected[fill.code, default: 0] += delta
                guard let price = BrokerSimulation.money(fill.price) else { throw Failure.format }
                net -= price * Decimal(delta)
                if let fee = fill.fee.flatMap(BrokerSimulation.money) { net -= fee } else { missing += 1 }
            }
            var differences: [String: Int] = [:]
            for code in Set(expected.keys).union(next.positions.keys) {
                let diff = (next.positions[code]?.total ?? 0) - (expected[code] ?? 0)
                if diff != 0 { differences[code] = diff }
            }
            result = Reconciliation(added: new.count, cashMovement: next.cash - opening.cash,
                                    tradeMovement: net, missingFees: missing, differences: differences)
            current = next
        } catch {
            authorized = false
            throw error
        }
    }
}
