import Foundation

enum CashFailure: LocalizedError {
    case duplicate, balance, tooLarge, invalid, mapping, row(Int)
    var errorDescription: String? {
        switch self {
        case .mapping: return L("broker.mappingError")
        case .duplicate: return L("cash.duplicate")
        case .balance: return L("cash.oneBalance")
        case .tooLarge: return L("cash.limit")
        case .invalid: return L("cash.invalid")
        case .row(let n): return String(format: L("cash.csvRow"), n)
        }
    }
}

/// Independent broker cash settlements. Recording a statement never replays
/// trades against holdings or adds a second copy of a settlement from Trade.
struct CashLine: Identifiable, Equatable, Sendable, Codable {
    enum Action: String, CaseIterable, Codable, Sendable {
        case balance, deposit, withdrawal, buy, sell, dividend, interest, fee, tax, exchangeIn, exchangeOut

        var title: String {
            switch self {
            case .exchangeIn: return L("assets.in")
            case .exchangeOut: return L("assets.out")
            case .balance: return L("cash.balance")
            case .deposit: return L("cash.deposit")
            case .withdrawal: return L("cash.withdrawal")
            case .buy: return L("cash.buy")
            case .sell: return L("cash.sell")
            case .dividend: return L("cash.dividend")
            case .interest: return L("cash.interest")
            case .fee: return L("cash.fee")
            case .tax: return L("cash.tax")
            }
        }
    }

    let id: String
    let day: String
    let action: Action
    let amount: Decimal
    let equity: Decimal?
    var fx: HistoricRate? = nil
    var classes: [AssetClass:Decimal]? = nil

    var external: Decimal { action == .deposit || action == .withdrawal || isExchange ? delta : 0 }
    var isExchange: Bool { action == .exchangeIn || action == .exchangeOut }
    var delta: Decimal {
        switch action {
        case .balance: return 0
        case .exchangeOut, .withdrawal, .buy, .fee, .tax: return -amount
        case .exchangeIn, .deposit, .sell, .dividend, .interest: return amount
        }
    }

    private static func inRange(_ amount: Decimal) -> Bool {
        guard !amount.isNaN, abs(amount) < 1_000_000_000_000_000 else { return false }
        var value = amount, rounded = Decimal()
        NSDecimalRound(&rounded, &value, 6, .plain)
        return rounded == amount
    }

    var valid: Bool {
        guard StatementDay.ordinal(day) != nil, Self.inRange(amount), id.utf8.count <= 80,
              id.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._:/-]*\z"#, options: .regularExpression) != nil else { return false }
        if let fx, !fx.valid || !(action == .balance || action == .deposit || action == .withdrawal) { return false }
        if action == .balance {
            guard let equity, Self.inRange(equity) else { return false }
            let values = classes ?? [:]
            return equity >= 0 && equity >= amount &&
                values.allSatisfy { $0.key != .cash && Self.inRange($0.value) && $0.value >= 0 } &&
                values.values.reduce(0, +) <= equity - amount
        }
        return amount > 0 && equity == nil && classes == nil
    }

    static func make(id: String, day: String, action: Action, amount: String, equity: String) throws -> Self {
        func number(_ raw: String) throws -> Decimal {
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard text.range(of: #"\A-?[0-9]{1,15}(?:\.[0-9]{1,6})?\z"#, options: .regularExpression) != nil,
                  let result = MarketNumber.parse(text) else { throw CashFailure.invalid }
            return result
        }
        let row = Self(id: id, day: day, action: action, amount: try number(amount),
                       equity: equity.isEmpty ? nil : try number(equity))
        guard row.valid else { throw CashFailure.invalid }
        return row
    }
}

struct CashLedger: Codable, Sendable, Identifiable, Equatable {
    static let maxLines = 10_000
    let account: UUID
    let currency: Currency
    private(set) var lines: [CashLine] = []
    var id: String { account.uuidString + "." + currency.rawValue }

    init(account: UUID, currency: Currency) {
        self.account = account
        self.currency = currency
    }

    var valid: Bool {
        let anchors = lines.filter { $0.action == .balance }
        return lines.count <= Self.maxLines && Set(lines.map(\.id)).count == lines.count &&
            Set(anchors.map(\.day)).count == anchors.count && lines.allSatisfy(\.valid)
    }

    /// Stable order for previews, reconciliation and stale-write comparisons.
    var ordered: [CashLine] {
        lines.sorted {
            if $0.day != $1.day { return $0.day < $1.day }
            if ($0.action == .balance) != ($1.action == .balance) { return $1.action == .balance }
            return $0.id < $1.id
        }
    }

    func removing(_ line: CashLine) -> Self {
        var next = self
        next.lines.removeAll { $0 == line }
        return next
    }

    func annotating(_ line: CashLine, fx: HistoricRate?, classes: [AssetClass: Decimal]?) throws -> Self {
        guard let index = lines.firstIndex(of: line) else { throw CashFailure.invalid }
        var next = self
        next.lines[index].fx = fx
        next.lines[index].classes = classes
        guard next.lines[index].valid else { throw CashFailure.invalid }
        return next
    }

    func adding(_ rows: [CashLine]) throws -> Self {
        guard valid else { throw CashFailure.invalid }
        var byID = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        var balances = Set(lines.filter { $0.action == .balance }.map(\.day))
        var next = self
        for row in rows {
            guard row.valid else { throw CashFailure.invalid }
            if let existing = byID[row.id] {
                var combined = row
                combined.fx = row.fx ?? existing.fx
                combined.classes = row.classes ?? existing.classes
                guard existing == combined else { throw CashFailure.duplicate }
                continue
            }
            if row.action == .balance && !balances.insert(row.day).inserted { throw CashFailure.balance }
            guard next.lines.count < Self.maxLines else { throw CashFailure.tooLarge }
            next.lines.append(row)
            byID[row.id] = row
        }
        return next
    }
}

struct CashImport: Identifiable, Sendable {
    let id = UUID()
    let original: CashLedger
    let result: CashLedger
    let ignored: Int
    let skipped: Int
    let gap: CashReport.Gap?
    var additions: ArraySlice<CashLine> { result.lines.dropFirst(original.lines.count) }

    init(rows: [CashLine], ledger: CashLedger, ignored: Int = 0) throws {
        self.ignored = ignored
        original = ledger
        result = try ledger.adding(rows)
        skipped = rows.count - (result.lines.count - ledger.lines.count)
        gap = CashReport(result).gap
    }

    static let limit = 2 * 1024 * 1024
    static let header = "id,date,currency,type,amount,equity"
    static func example(_ currency: Currency) -> String {
        let unit = currency.rawValue
        return [
            header,
            "example-open,2026-03-01,\(unit),balance,500,10000",
            "example-deposit,2026-03-06,\(unit),deposit,1000,",
            "example-mid,2026-03-06,\(unit),balance,1500,12000",
            "example-buy,2026-03-07,\(unit),buy,100,",
            "example-fee,2026-03-07,\(unit),fee,2,",
            "example-end,2026-03-11,\(unit),balance,1398,13200"
        ].joined(separator: "\r\n") + "\r\n"
    }

    static func parse(_ data: Data, ledger: CashLedger) throws -> Self {
        guard data.count <= limit else { throw CashFailure.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw CashFailure.invalid }
        let records: [[String]]
        do {
            records = try CSVPortfolioIO.rows(text, header: header.components(separatedBy: ","), required: 6,
                                               maxRecords: CashLedger.maxLines + 1)
        } catch let error as CSVFailure {
            if error.row > CashLedger.maxLines + 1 { throw CashFailure.tooLarge }
            throw CashFailure.row(error.row)
        }
        guard records.count <= CashLedger.maxLines else { throw CashFailure.tooLarge }
        let lines = try records.enumerated().map { offset, fields -> CashLine in
            guard fields[2].uppercased() == ledger.currency.rawValue,
                  let action = CashLine.Action.allCases.first(where: { $0.rawValue.lowercased() == fields[3].lowercased() }),
                  let line = try? CashLine.make(id: fields[0], day: fields[1], action: action,
                                                amount: fields[4], equity: fields[5]) else {
                throw CashFailure.row(offset + 2)
            }
            return line
        }
        return try Self(rows: lines, ledger: ledger)
    }
}
