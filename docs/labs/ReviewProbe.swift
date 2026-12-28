// Offline design probe for PanBar 2.0.0-rc.1, outside both application targets.
// Compile from the repository root as shown in docs/AI-ROADMAP.md.
import Foundation
@testable import PanBarCore

let clock = MarketClock()
let iso = ISO8601DateFormatter()
func at(_ stamp: String) -> Date { iso.date(from: stamp)! }
let close = at("2026-06-18T07:15:00Z")
let nextMonday = at("2026-06-22T00:00:00Z")
let selection = ReviewSelection(market: .a, interval: .week)
func covered(_ date: Date) -> ReportCoverage {
    ReportCoverage.window(selection, at: date, prior: false)!
}
let week = covered(nextMonday)
precondition(covered(close).first == "2026-06-08")
precondition(week.verified && week.expected.sorted() == ["2026-06-15","2026-06-16","2026-06-17","2026-06-18"])
precondition(clock.completedDays(.a, through: at("2026-06-18T04:10:00Z"), count: 1).isEmpty)
precondition(clock.completedDays(.us, through: at("2026-11-27T18:01:00Z"), count: 1).first?.kind == .early)
precondition(clock.completedDays(.hk, through: at("2026-12-24T04:01:00Z"), count: 1).first?.kind == .early)
precondition(!clock.exchangeDay(.a, at: at("2027-02-05T01:00:00Z")).verified)

// Synthetic unadjusted prices in fen, volume in shares. Single instrument,
// single venue, no corporate actions or suspensions in this fixture.
struct Bar: Codable, Equatable {
    let day: String
    let o, h, l, c, v: Int
    var valid: Bool { l > 0 && l <= min(o,c) && max(o,c) <= h && v >= 0 }
}

func rollup(_ rows: [Bar], expected: ReportCoverage, through: String) -> Bar? {
    let days = Set(rows.map(\.day))
    guard expected.verified, days == expected.expected, rows.count == days.count,
          rows.allSatisfy(\.valid), let first = rows.min(by: { $0.day < $1.day }),
          let last = rows.max(by: { $0.day < $1.day }), last.day <= through else { return nil }
    return Bar(day: last.day, o: first.o, h: rows.map(\.h).max()!, l: rows.map(\.l).min()!,
               c: last.c, v: rows.reduce(0) { $0 + $1.v })
}

let sessions = clock.completedDays(.a, through: close, count: 230)
    .filter { $0.trades && $0.verified }.reversed().map(\.id)
var daily = [Bar]()
for (i, day) in sessions.enumerated() {
    let x = Double(i - sessions.count + 6)
    let noise = Double((i * 31) % 109 - 54)
    let price = 5090 + 4.0 * x + 106 * sin(x / 4.5) + 40 * cos(x / 1.72) + noise
    let tail = [5200, 5130, 5005, 4950, 5075]
    let k = i - (sessions.count - tail.count)
    let c = k >= 0 ? tail[k] : Int(price.rounded())
    let o = (daily.last?.c ?? c) + (i * 23) % 67 - 33
    let v = day == "2026-06-18" ? 1_800_000 : 670_000 + (i * 2153 % 6361) * 100
    daily.append(Bar(day: day, o: o, h: max(c,o) + 12 + i * 7 % 42,
                     l: min(c,o) - 12 - i * 11 % 36, c: c, v: v))
}
let through = sessions.last!
let latest = daily.filter { week.expected.contains($0.day) }
let last = rollup(latest, expected: week, through: through)!
precondition(last.c == 5075 && last.o == latest.first?.o && last.h == latest.map(\.h).max())
precondition(rollup(latest.reversed(), expected: week, through: through) == last)
precondition(rollup(Array(latest.dropFirst()), expected: week, through: through) == nil)
precondition(rollup(latest + [latest[0]], expected: week, through: through) == nil)
precondition(rollup(latest, expected: week, through: "2026-06-17") == nil)
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = Market.a.timeZone
let weekly: [Bar] = (0..<30).reversed().compactMap { offset in
    let window = covered(calendar.date(byAdding: .weekOfYear, value: -offset, to: nextMonday)!)
    if window.expected.isEmpty { return nil }
    return rollup(daily.filter { window.expected.contains($0.day) }, expected: window, through: through)
}
precondition(weekly.count >= 25 && weekly.last == last && weekly.dropLast().last?.c == 5200)

// A five-minute synthetic slice, 50 CNY per share. Side comes from the
// simulated tape, never inferred from a price change or cumulative volume.
struct Print: Codable {
    let side: String
    let shares: Int
    var amount: Int { shares * 50 }
}
let tape = [120,-95,-80,-76,50,60,35,-24,19,-18,12,6].enumerated().map { i, units in
    Print(side: [5,11].contains(i) ? "unknown" : (units > 0 ? "buy" : "sell"), shares: abs(units) * 200)
}
func net(_ minimum: Int) -> Int {
    tape.filter { $0.amount >= minimum }.reduce(0) {
        $0 + ($1.side == "unknown" ? 0 : ($1.side == "buy" ? 1 : -1) * $1.amount)
    }
}
precondition(net(500_000) == -810_000 && net(1_000_000) == 1_200_000)
precondition(tape.reduce(0) { $0 + $1.shares } <= daily.last!.v)

// Use the released, native statement and model request types.
let account = Portfolio.defaultID
func book(_ unit: Currency, cash: Decimal, equity: Decimal, classes: [AssetClass:Decimal]) throws -> CashLedger {
    let fx: HistoricRate? = unit == .usd ? HistoricRate(base: .cny, value: 7) : nil
    return try CashLedger(account: account, currency: unit).adding([
        CashLine(id: "open", day: "2026-06-12", action: .balance, amount: cash, equity: equity, fx: fx),
        CashLine(id: "close", day: through, action: .balance, amount: cash, equity: equity, fx: fx, classes: classes)
    ])
}
let home = try book(.cny, cash: 100_000, equity: 860_000,
                    classes: [.stock: 380_000, .etf: 200_000, .bond: 180_000])
let usd = try book(.usd, cash: 2_000, equity: 20_000, classes: [.etf: 8_000, .fund: 10_000])
func report(_ foreign: CashLedger) -> AssetReport {
    AssetReport(account: account, base: .cny, ledgers: [home, foreign])
}
let assets = report(usd)
precondition(assets.issue == nil && assets.total == 1_000_000 && assets.allocation[.etf] == 256_000)
let end = usd.lines.last!
let missing = report(try usd.annotating(end, fx: nil, classes: end.classes))
precondition(missing.issue == .fx && missing.total == nil && missing.gain == nil)
var snapshot = PortfolioSnapshot.empty
snapshot.portfolioID = account
let mark = AllocationMark(snapshot: snapshot, source: .statement, report: assets, now: close)!
let request = InsightRequest(snapshot: snapshot, topic: .allocation, chinese: true, allocation: mark)
precondition(!request.prompt.contains(account.uuidString) && !request.prompt.contains(through))
precondition((try? request.interpret("F99|无法判断")) == nil)
precondition((try? request.interpret("F1|上升了10%")) == nil)
// Characterization only. The current syntax check does not verify causality.
let syntactic = try request.interpret("F1|主力正在吸筹")
precondition(syntactic.count == 1)

struct Fixture: Encodable {
    let daily, weekly: [Bar]
    let tape: [Print]
    let allocation: [String: Decimal]
    let usdInBase: Decimal
}
let fixture = Fixture(daily: daily, weekly: weekly, tape: tape,
                      allocation: Dictionary(uniqueKeysWithValues: assets.allocation.map { ($0.key.rawValue, $0.value) }),
                      usdInBase: end.equity! * end.fx!.value)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
print(String(decoding: try encoder.encode(fixture), as: UTF8.self))
