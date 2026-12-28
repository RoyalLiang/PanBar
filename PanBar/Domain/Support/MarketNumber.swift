import Foundation

/// Foundation's Decimal(string:) accepts numeric prefixes, e.g. "10oops".
/// Feed placeholders and malformed numbers must not turn into valid prices.
enum MarketNumber {
    static func parse(_ raw: String) -> Decimal? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 64,
              text.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"#,
                         options: .regularExpression) != nil,
              let n = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              !n.isNaN else { return nil }
        return n
    }
}
