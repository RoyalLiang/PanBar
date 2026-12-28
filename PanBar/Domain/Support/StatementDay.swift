import Foundation

/// A civil date on a statement has no time zone. Day differences must be
/// unaffected by daylight saving changes on the Mac or at the exchange.
enum StatementDay {
    static func ordinal(_ day: String) -> Int? {
        guard day.utf8.count == 10 else { return nil }
        let b = Array(day.utf8)
        guard b[4] == 45, b[7] == 45,
              [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy({ (48...57).contains(b[$0]) }) else { return nil }
        func pair(_ i: Int) -> Int { Int(b[i] - 48) * 10 + Int(b[i + 1] - 48) }
        let year = pair(0) * 100 + pair(2)
        let month = pair(5)
        let date = pair(8)
        guard year > 0, (1...12).contains(month) else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...lengths[month - 1]).contains(date) else { return nil }
        let y = year - 1
        let elapsed = 365 * y + y / 4 - y / 100 + y / 400
        return elapsed + lengths.prefix(month - 1).reduce(0, +) + date
    }
}
