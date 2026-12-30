import Foundation

/// An offline exercise. No credentials, account numbers, network transport,
/// Trade records or persistence are part of the paper account.
struct BrokerSimulation: Sendable {
    enum Broker: String, CaseIterable, Sendable {
        case eastmoney, cms
        var title: String { self == .eastmoney ? L("paper.eastmoney") : L("paper.cms") }
    }

    enum Failure: LocalizedError, Equatable {
        case format, wrongBroker, code, quantity, price, cash, sellable, changed
        var errorDescription: String? {
            switch self {
            case .format: return L("paper.format")
            case .wrongBroker: return L("paper.wrongBroker")
            case .code: return L("paper.invalidCode")
            case .quantity: return L("paper.invalidQuantity")
            case .price: return L("paper.invalidPrice")
            case .cash: return L("paper.noCash")
            case .sellable: return L("paper.noShares")
            case .changed: return L("paper.changed")
            }
        }
    }

    struct Position: Equatable, Sendable {
        var total = 0
        var sellable = 0
    }

    enum Side: Sendable { case buy, sell }

    struct Order: Identifiable, Equatable, Sendable {
        let id: UUID
        let code: String
        let side: Side
        let shares: Int
        let price: Decimal
        fileprivate(set) var filled = 0
        fileprivate(set) var cancelled = false
        var remaining: Int { shares - filled }
        var active: Bool { !cancelled && remaining > 0 }
        var amount: Decimal { price * Decimal(shares) }
    }

    let broker: Broker
    let source: String
    let capturedAt: String
    private(set) var cash: Decimal
    private(set) var positions: [String: Position]
    private(set) var orders: [Order] = []
    // A preview is good for one unchanged account state. A new import, fill,
    // cancellation or confirmation invalidates it, including across brokers.
    private var revision = UUID()

    static let header = "broker,source,captured_at,cash,code,total,sellable"
    static func example(_ broker: Broker) -> String {
        let fields = "\(broker.rawValue),manual,20260605103000,20000.00"
        return "\(header)\n\(fields),600000,800,500\n\(fields),000001,200,200\n"
    }

    static func sample(_ broker: Broker) -> Self {
        Self(broker: broker, source: "demo", capturedAt: "20260605103000", cash: 20000,
             positions: ["600000": Position(total: 800, sellable: 500),
                         "000001": Position(total: 200, sellable: 200)])
    }

    private init(broker: Broker, source: String, capturedAt: String, cash: Decimal, positions: [String: Position]) {
        self.broker = broker
        self.source = source
        self.capturedAt = capturedAt
        self.cash = cash
        self.positions = positions
    }

    /// One redacted, single-account snapshot. Repeated cash is never added up.
    /// Reject ambiguous or partial files instead of inferring a tradable balance.
    init(csv: Data, broker: Broker, now: Date = Date()) throws {
        guard csv.count <= CashImport.limit, let text = String(data: csv, encoding: .utf8) else { throw Failure.format }
        let rows = try CSVPortfolioIO.rows(text, header: Self.header.components(separatedBy: ","),
                                           required: 7, maxRecords: 10001)
        guard let first = rows.first, let owner = Broker(rawValue: first[0]),
              ["manual", "emt", "xtquant"].contains(first[1]),
              first[1] != "emt" || owner == .eastmoney,
              let date = QuoteClock.compact(first[2], market: .a), date <= now,
              let amount = Self.money(first[3]) else { throw Failure.format }
        guard owner == broker else { throw Failure.wrongBroker }
        var positions: [String: Position] = [:]
        for (i, row) in rows.enumerated() {
            let error = CSVFailure(row: i + 2)
            guard row.prefix(4) == first.prefix(4) else { throw error }
            if rows.count == 1 && row.suffix(3).allSatisfy(\.isEmpty) { break }
            let code = row[4]
            guard Self.supports(code), positions[code] == nil,
                  let total = Self.count(row[5]), let sellable = Self.count(row[6]),
                  sellable <= total else { throw error }
            positions[code] = Position(total: total, sellable: sellable)
        }
        self.init(broker: broker, source: first[1], capturedAt: first[2], cash: amount, positions: positions)
    }

    private static func supports(_ code: String) -> Bool {
        let prefixes = ["600", "601", "603", "605", "000", "001", "002", "003"]
        return code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
            && prefixes.contains(String(code.prefix(3))) && code != "000000"
    }

    private static func count(_ text: String) -> Int? {
        guard (1...10).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(text)
    }

    private static func money(_ text: String) -> Decimal? {
        guard text.utf8.count <= 18, text.range(of: #"\A[0-9]{1,15}(?:\.[0-9]{1,2})?\z"#,
                                                  options: .regularExpression) != nil else { return nil }
        return MarketNumber.parse(text)
    }

    func preview(_ side: Side, code: String, quantity: String, limit: String) throws -> Order {
        guard Self.supports(code) else { throw Failure.code }
        guard let shares = Self.count(quantity), (1...1_000_000).contains(shares) else { throw Failure.quantity }
        guard let price = Self.money(limit), price > 0, price < 1_000_000 else { throw Failure.price }
        let order = Order(id: revision, code: code, side: side, shares: shares, price: price)
        let available = positions[code]?.sellable ?? 0
        guard shares % 100 == 0 || (side == .sell && shares == available) else { throw Failure.quantity }
        if side == .buy && order.amount > cash { throw Failure.cash }
        if side == .sell && shares > available { throw Failure.sellable }
        return order
    }

    mutating func confirm(_ order: Order) throws {
        guard order.id == revision,
              order == (try preview(order.side, code: order.code, quantity: String(order.shares),
                                    limit: NSDecimalNumber(decimal: order.price).stringValue)) else { throw Failure.changed }
        switch order.side {
        case .buy: cash -= order.amount
        case .sell: positions[order.code]?.sellable -= order.shares
        }
        orders.insert(order, at: 0)
        revision = UUID()
    }

    /// Simulate a fill at the limit, never automatically on a price tick.
    /// Replaying a button action against an older copy of an order is a no-op.
    mutating func fill(_ order: Order, shares: Int) throws {
        guard order.active, let index = orders.firstIndex(of: order) else { throw Failure.changed }
        guard (1...order.remaining).contains(shares) else { throw Failure.quantity }
        switch order.side {
        case .buy:
            // Same-session purchases do not increase today's sellable balance.
            positions[order.code, default: Position()].total += shares
        case .sell:
            positions[order.code]?.total -= shares
            cash += order.price * Decimal(shares)
        }
        orders[index].filled += shares
        revision = UUID()
    }

    mutating func cancel(_ order: Order) throws {
        guard order.active, let index = orders.firstIndex(of: order) else { throw Failure.changed }
        switch order.side {
        case .buy: cash += order.price * Decimal(order.remaining)
        case .sell: positions[order.code]?.sellable += order.remaining
        }
        orders[index].cancelled = true
        revision = UUID()
    }
}
