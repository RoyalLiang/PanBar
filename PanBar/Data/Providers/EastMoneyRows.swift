import Foundation
import CoreFoundation

/// EastMoney "fltt=2" returns decimal prices. diff is either an array
/// or a dictionary keyed by row number. A "-" can occur in *any* field.
struct EastMoneyRow {
    let fields: [String: Any]

    static func decode(_ data: Data) throws -> [Self] {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let block = root?["data"] as? [String: Any] else { return [] }
        let values: [Any]
        if let rows = block["diff"] as? [Any] {
            values = rows
        } else if let rows = block["diff"] as? [String: Any] {
            values = Array(rows.values)
        } else { return [] }
        return values.compactMap { ($0 as? [String: Any]).map(Self.init(fields:)) }
    }

    func string(_ key: String) -> String? {
        if let n = fields[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            return n.stringValue
        }
        return (fields[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func number(_ key: String) -> Decimal? {
        if let n = fields[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            return Decimal(string: n.stringValue)
        }
        return string(key).flatMap(MarketNumber.parse)
    }

    var secid: String? {
        guard let market = string("f13"), var code = string("f12"), !code.isEmpty else { return nil }
        if code.allSatisfy(\.isNumber) {
            if market == "1" || market == "0" { code = code.leftPadded(toLength: 6, withPad: "0") }
            if market == "116" { code = code.leftPadded(toLength: 5, withPad: "0") }
        }
        return market + "." + code.uppercased()
    }

    var prices: (current: Decimal, previous: Decimal)? {
        guard let price = number("f2"), price > 0 else { return nil }
        if let prev = number("f18"), prev > 0 { return (price, prev) }
        if let change = number("f4"), price > change { return (price, price - change) }
        if let pct = number("f3"), pct > -100 { return (price, price / (1 + pct / 100)) }
        return nil
    }

    static func request(secids: [String]) throws -> URL {
        var comps = URLComponents(string: "https://push2.eastmoney.com/api/qt/ulist.np/get")!
        comps.queryItems = [
            URLQueryItem(name: "fltt", value: "2"), URLQueryItem(name: "invt", value: "2"),
            URLQueryItem(name: "fields", value: "f1,f2,f3,f4,f5,f12,f13,f14,f15,f16,f17,f18,f124"),
            URLQueryItem(name: "secids", value: secids.joined(separator: ",")),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000)))
        ]
        guard let url = comps.url else { throw ProviderError.empty }
        return url
    }
}
