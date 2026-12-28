import Foundation

/// A broker file stays local. Map the cash side of executions, never replay
/// securities transactions. Ambiguous columns need an explicit selection.
struct BrokerTable: Identifiable, Sendable {
    enum Field: String, CaseIterable, Sendable {
        case reference, date, currency, action, amount, equity, fee, tax
        var title: String {
            switch self {
            case .reference: return L("cash.reference")
            case .date: return L("cash.date")
            case .currency: return L("cash.currency")
            case .action: return L("cash.type")
            case .amount: return L("broker.amount")
            case .equity: return L("cash.equity")
            case .fee: return L("cash.fee")
            case .tax: return L("cash.tax")
            }
        }
        var names: [String] {
            switch self {
            case .reference: return ["id","reference","transactionid","tradeid","流水号","发生序号","合同编号","成交编号","业务编号"]
            case .date: return ["date","settledate","settlementdate","交收日","交收日期","结算日","结算日期","发生日期","清算日期"]
            case .currency: return ["currency","currencycode","币种","货币","货币种类","币别"]
            case .action: return ["type","action","transactiontype","业务类型","业务名称","操作","业务摘要","摘要","买卖方向"]
            case .amount: return ["amount","cashamount","netamount","netcash","proceeds","发生金额","资金发生额","净发生额","成交金额","结算金额","变动金额"]
            case .equity: return ["equity","nav","netassetvalue","总权益","总资产","资产净值"]
            case .fee: return ["fee","commission","手续费","佣金","交易费"]
            case .tax: return ["tax","stampduty","税款","印花税","税费"]
            }
        }
    }

    struct Mapping: Sendable {
        var columns: [Field:Int] = [:]
        var gross = false
        var filterCurrency = false
    }

    let id = UUID()
    let headers: [String]
    let rows: [[String]]
    let suggested: Mapping

    static func clean(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
    }

    init(_ data: Data) throws {
        guard data.count <= CashImport.limit else { throw CashFailure.tooLarge }
        guard let text = String(data: data, encoding: .utf8), let first = text.split(whereSeparator: \.isNewline).first
        else { throw CashFailure.invalid }
        let separator: Character = first.contains("\t") ? "\t" : (first.contains(";") && !first.contains(",") ? ";" : ",")
        let values: [[String]]
        do {
            values = try CSVPortfolioIO.table(text, separator: separator, maxColumns: 100, maxRecords: CashLedger.maxLines + 1)
        } catch let bad as CSVFailure { throw CashFailure.row(bad.row) }
        let labels = values[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let keys = labels.map(Self.clean)
        var guess = Mapping()
        for field in Field.allCases {
            let indices = keys.indices.filter { field.names.contains(keys[$0]) }
            if indices.count == 1 { guess.columns[field] = indices[0] }
        }
        if guess.columns[.date] == nil {
            let indices = keys.indices.filter { ["tradedate","成交日期","交易日期"].contains(keys[$0]) }
            if indices.count == 1 { guess.columns[.date] = indices[0] }
        }
        headers = labels
        rows = Array(values.dropFirst())
        suggested = guess
    }

    private static func unit(_ raw: String) -> Currency? {
        switch raw.uppercased() {
        case "RMB","人民币","人民币元": return .cny
        case "港元","港币": return .hkd
        case "美元","美金": return .usd
        default: return Currency(rawValue: raw.uppercased())
        }
    }

    private static func action(_ value: String) -> CashLine.Action? {
        switch clean(value) {
        case "日末余额","期初余额","期末余额","closingbalance","openingbalance": return .balance
        case "银行转证券","银行转入","银证转入","转入","入金","存入","cashdeposit": return .deposit
        case "证券转银行","银行转出","银证转出","转出","出金","取出","cashwithdrawal": return .withdrawal
        case "证券买入","买入","买入成交","股票买入","purchase","bought": return .buy
        case "证券卖出","卖出","卖出成交","股票卖出","sale","sold": return .sell
        case "股息入账","现金分红","红利入账","股息红利","分红","cashdividend": return .dividend
        case "利息收入","利息","结息": return .interest
        case "佣金","手续费","费用","commission": return .fee
        case "税款","印花税","股息税","withholdingtax": return .tax
        case "换汇转入","换入": return .exchangeIn
        case "换汇转出","换出": return .exchangeOut
        default: return CashLine.Action.allCases.first { clean($0.rawValue) == clean(value) }
        }
    }

    private static func number(_ text: String) -> Decimal? {
        let value = text.hasPrefix("(") && text.hasSuffix(")") ? "-" + String(text.dropFirst().dropLast()) : text
        guard value.range(of: #"\A[+-]?(?:[0-9]{1,15}|[0-9]{1,3}(?:,[0-9]{3}){1,4})(?:\.[0-9]{1,6})?\z"#,
                          options: .regularExpression) != nil else { return nil }
        return MarketNumber.parse(value.replacingOccurrences(of: ",", with: ""))
    }

    func preview(_ map: Mapping, ledger: CashLedger) throws -> CashImport {
        let selected = map.columns.filter { map.gross || ($0.key != .fee && $0.key != .tax) }
        guard [Field.reference, .date, .currency, .action, .amount].allSatisfy({ selected[$0] != nil }),
              selected.values.allSatisfy({ headers.indices.contains($0) }),
              Set(selected.values).count == selected.count else { throw CashFailure.mapping }
        var lines: [CashLine] = []
        var ignored = 0
        for (offset, row) in rows.enumerated() {
            func read(_ field: Field) -> String {
                selected[field].map { row[$0].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            }
            let failure = CashFailure.row(offset + 2)
            guard let currency = Self.unit(read(.currency)) else { throw failure }
            if currency != ledger.currency {
                guard map.filterCurrency else { throw failure }
                ignored += 1
                continue
            }
            guard let kind = Self.action(read(.action)), let raw = Self.number(read(.amount)) else { throw failure }
            var day = read(.date).replacingOccurrences(of: "/", with: "-")
            let parts = day.split(separator: "-", omittingEmptySubsequences: false)
            if parts.count == 3, parts[0].count == 4, (1...2).contains(parts[1].count),
               (1...2).contains(parts[2].count), day.allSatisfy({ $0.isNumber || $0 == "-" }),
               let m = Int(parts[1]), let d = Int(parts[2]) {
                day = String(parts[0]) + String(format: "-%02d-%02d", m, d)
            }
            if day.utf8.count == 8 && day.allSatisfy(\.isNumber) {
                day = "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))"
            }
            var amount = raw
            if kind != .balance {
                let debit = [.buy, .withdrawal, .fee, .tax, .exchangeOut].contains(kind)
                guard debit || raw > 0 else { throw failure }
                amount = abs(raw)
                for field in [Field.fee, .tax] where !read(field).isEmpty {
                    guard let charge = Self.number(read(field)) else { throw failure }
                    if charge == 0 { continue }
                    guard [.buy, .sell, .dividend, .interest].contains(kind) else { throw failure }
                    amount += debit ? abs(charge) : -abs(charge)
                }
            }
            let line = CashLine(id: read(.reference), day: day, action: kind, amount: amount,
                                equity: kind == .balance ? Self.number(read(.equity)) : nil)
            guard line.valid else { throw failure }
            lines.append(line)
        }
        guard !lines.isEmpty else { throw CashFailure.mapping }
        return try CashImport(rows: lines, ledger: ledger, ignored: ignored)
    }
}
