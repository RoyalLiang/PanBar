import Foundation

/// Security identity is independent of how a feed spells a ticker. Every
/// ingestion path (including persisted rows and JSON backups) uses this init.
struct SymbolID: Hashable, Codable, Sendable, CustomStringConvertible {
    let code: String
    let market: Market

    init(code: String, market: Market) {
        let raw = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.market = market
        if !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }), market != .us {
            self.code = raw.leftPadded(toLength: market == .a ? 6 : 5, withPad: "0")
        } else {
            self.code = raw
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(code: try values.decode(String.self, forKey: .code),
                  market: try values.decode(Market.self, forKey: .market))
    }

    var isValid: Bool {
        guard !code.isEmpty else { return false }
        switch market {
        case .us:
            return code.count <= 32 && code.utf8.allSatisfy {
                (65...90).contains($0) || (48...57).contains($0) || [45, 46, 94, 61].contains($0)
            }
        case .a, .hk:
            return code.count == (market == .a ? 6 : 5) && code.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    var description: String { "\(market.rawValue):\(code)" }
    var storageKey: String { "\(market.rawValue)_\(code)" }
}
