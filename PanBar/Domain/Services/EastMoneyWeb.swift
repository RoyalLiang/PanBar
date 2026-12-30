import Foundation

/// Human-facing pages linked from East Money's public navigation. Never construct
/// a transaction request or put a symbol, account, credentials or order into a URL.
enum EastMoneyWeb: CaseIterable, Sendable {
    case login, positions, trading, orders

    static let host = "jywg.18.cn"

    var url: URL {
        let path: String
        switch self {
        case .login: path = "/Login?el=1&clear=&returl=%2fSearch%2fPosition"
        case .positions: path = "/Search/Position"
        case .trading: path = "/Trade/Buy"
        case .orders: path = "/Search/Orders"
        }
        return URL(string: "https://" + Self.host + path)!
    }

    var title: String {
        switch self {
        case .login: return L("web.login")
        case .positions: return L("web.positions")
        case .trading: return L("web.trading")
        case .orders: return L("web.orders")
        }
    }

    static func allows(_ url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme?.lowercased() == "https" && parts.percentEncodedHost?.lowercased() == host
            && parts.user == nil && parts.password == nil && (parts.port == nil || parts.port == 443)
    }

    static func canRead(_ url: URL?) -> Bool {
        guard allows(url), let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.query == nil, parts.fragment == nil else { return false }
        return ["/search/position", "/search/position/"].contains(parts.percentEncodedPath.lowercased())
    }

    enum Failure: LocalizedError {
        case unavailable, unreadable, changed, stale
        var errorDescription: String? {
            switch self {
            case .unavailable: return L("web.unavailable")
            case .unreadable: return L("web.unreadable")
            case .changed: return L("web.changed")
            case .stale: return L("web.stale")
            }
        }
    }

    struct Snapshot: Equatable, Sendable {
        let mask: String?
        let positions: MainlandPositions

        init(json: String) throws {
            struct Output: Decodable { let mask: String?; let rows: [[String]] }
            guard json.utf8.count <= CashImport.limit,
                  let value = try? JSONDecoder().decode(Output.self, from: Data(json.utf8)),
                  !value.rows.isEmpty, value.rows.count <= 10000,
                  value.rows.allSatisfy({ $0.count == 5 && $0.allSatisfy { cell in
                      !cell.isEmpty && cell.count <= 32 && !cell.contains("\"") &&
                          !cell.contains(where: { $0.isNewline || $0 == "\t" })
                  } }) else { throw Failure.unreadable }
            if let mask = value.mask {
                guard mask.range(of: #"\A[0-9]{0,4}\*{2,12}[0-9]{4}\z"#, options: .regularExpression) != nil
                else { throw Failure.unreadable }
            }
            let tsv = "证券代码\t证券名称\t股票余额\t可用数量\t成本价\n" +
                value.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            positions = try MainlandPositions(Data(tsv.utf8))
            mask = value.mask
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.mask == rhs.mask && lhs.positions.rows == rhs.positions.rows
        }
    }

    /// The user authorizes a short-lived, fixed set of holdings. A new listing,
    /// a disappearance or an account change requires another review. Keep the
    /// original local state for compare-and-swap, including unchanged rows.
    struct Grant: Sendable {
        let account: Portfolio
        private let mask: String
        private let start: Date
        private var last: Date
        private let names: [SymbolID: String]
        private var expected: [Holding]

        init(snapshot: Snapshot, account: Portfolio, saved: [Holding], now: Date) throws {
            guard let mask = snapshot.mask, account.baseCurrency == .cny else { throw Failure.changed }
            self.account = account
            self.mask = mask
            start = now
            last = now
            names = Dictionary(uniqueKeysWithValues: snapshot.positions.rows.map { ($0.symbol, $0.name) })
            expected = saved
            let review = try MainlandPositions.Review(snapshot.positions, account: account, holdings: saved)
            guard review.changeCount == 0 else { throw Failure.changed }
        }

        func validate(at now: Date) throws {
            guard (0..<1800).contains(now.timeIntervalSince(start)), (0...100).contains(now.timeIntervalSince(last)),
                  MarketClock.dateString(now, tz: Market.a.timeZone) == MarketClock.dateString(start, tz: Market.a.timeZone)
            else { throw Failure.stale }
        }

        mutating func update(_ snapshot: Snapshot, at now: Date,
                             save: (MainlandPositions.Review) throws -> [Holding]) throws -> Int {
            try validate(at: now)
            guard now.timeIntervalSince(last) >= 55, snapshot.mask == mask,
                  snapshot.positions.rows.count == names.count,
                  snapshot.positions.rows.allSatisfy({ names[$0.symbol] == $0.name })
            else { throw Failure.changed }
            let review = try MainlandPositions.Review(snapshot.positions, account: account, holdings: expected)
            let saved = try save(review)
            expected = saved
            last = now
            return review.changeCount
        }
    }
}
