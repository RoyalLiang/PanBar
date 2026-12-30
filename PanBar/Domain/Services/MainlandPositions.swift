import Foundation

/// A user-supplied positions table. It establishes no broker identity, trading
/// authority or transaction history. Sellable shares are for review only.
struct MainlandPositions: Sendable {
    struct Row: Equatable, Sendable {
        let symbol: SymbolID
        let name: String
        let shares: Int
        let cost: Decimal
        let sellable: Int?
    }

    enum Failure: LocalizedError {
        case format, sensitive, portfolio, ambiguous, row(Int)
        var errorDescription: String? {
            switch self {
            case .format: return L("ordinary.format")
            case .sensitive: return L("ordinary.sensitive")
            case .portfolio: return L("ordinary.portfolio")
            case .ambiguous: return L("ordinary.ambiguous")
            case .row(let n): return String(format: L("ordinary.row"), n)
            }
        }
    }

    static let example = """
        证券代码,证券名称,股票余额,可用数量,成本价
        600000,浦发银行,800,500,9.856
        000001,平安银行,200,200,12.03
        """
    let rows: [Row]

    init(_ data: Data) throws {
        guard data.count <= CashImport.limit, let text = String(data: data, encoding: .utf8),
              let first = text.split(whereSeparator: \.isNewline).first else { throw Failure.format }
        let separator: Character = first.contains("\t") ? "\t" : ","
        let table = try CSVPortfolioIO.table(text, separator: separator, maxColumns: 80, maxRecords: 10001)
        let labels = table[0].map { BrokerTable.clean($0) }
        let privateFields = ["账号", "帐号", "账户", "股东", "股民", "客户", "姓名", "证件", "身份证", "密码",
                             "手机号", "资金号", "席位", "account", "customer", "password", "token", "userid"]
        guard !labels.contains(where: { label in privateFields.contains(where: { label.contains($0) }) })
        else { throw Failure.sensitive }
        func column(_ names: Set<String>) throws -> Int? {
            let found = labels.indices.filter { names.contains(labels[$0]) }
            guard found.count <= 1 else { throw Failure.format }
            return found.first
        }
        guard let code = try column(["证券代码", "股票代码", "代码", "symbol"]),
              let name = try column(["证券名称", "股票名称", "名称", "name"]),
              let held = try column(["股票余额", "证券余额", "持仓数量", "持仓股数", "当前持仓", "证券数量", "quantity"]),
              let cost = try column(["成本价", "成本价格", "持仓成本价", "成本价(元)", "成本价（元）", "costprice"])
        else { throw Failure.format }
        let free = try column(["可用余额", "可用股份", "可卖数量", "可用数量", "可卖股数", "可卖余额", "sellable"])
        var seen = Set<SymbolID>()
        var positions = [Row]()
        for (index, fields) in table.dropFirst().enumerated() {
            func value(_ i: Int) -> String { fields[i].trimmingCharacters(in: .whitespacesAndNewlines) }
            let raw = value(code)
            let symbol = SymbolID(code: raw, market: .a)
            let title = value(name)
            let error = Failure.row(index + 2)
            guard raw.utf8.count == 6, symbol.mainlandStock,
                  BrokerSimulation.supports(raw) || ["300", "301", "688"].contains(String(raw.prefix(3))),
                  seen.insert(symbol).inserted, (1...32).contains(title.count),
                  !title.hasPrefix("="), !title.hasPrefix("+"), !title.hasPrefix("-"), !title.hasPrefix("@"),
                  !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  let total = Self.number(value(held), scale: 0), total > 0, total < 10_000_000_000,
                  let price = Self.number(value(cost), scale: 6), price > 0, price < 1_000_000
            else { throw error }
            var available: Int?
            if let free {
                guard let amount = Self.number(value(free), scale: 0), amount <= total else { throw error }
                available = NSDecimalNumber(decimal: amount).intValue
            }
            positions.append(Row(symbol: symbol, name: title, shares: NSDecimalNumber(decimal: total).intValue,
                                 cost: price, sellable: available))
        }
        rows = positions
    }

    private static func number(_ input: String, scale: Int) -> Decimal? {
        guard input.utf8.count <= 22,
              input.range(of: #"\A(?:[0-9]{1,10}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,6})?\z"#,
                          options: .regularExpression) != nil else { return nil }
        if let dot = input.firstIndex(of: "."), input[input.index(after: dot)...].count > scale { return nil }
        return MarketNumber.parse(input.replacingOccurrences(of: ",", with: ""))
    }

    struct Change: Identifiable, Sendable {
        let row: Row
        let before: Holding?
        var id: SymbolID { row.symbol }
        var changed: Bool { before?.quantity != Decimal(row.shares) || before?.costPrice != row.cost }
    }

    struct Review: Sendable {
        let account: Portfolio
        let changes: [Change]
        let omitted: [Holding]
        var changeCount: Int { changes.filter(\.changed).count }

        init(_ table: MainlandPositions, account: Portfolio, holdings: [Holding]) throws {
            guard account.baseCurrency == .cny else { throw Failure.portfolio }
            let local = holdings.filter { $0.account == account.id && $0.symbol.mainlandStock }
            let grouped = Dictionary(grouping: local, by: \.symbol)
            let imported = Set(table.rows.map(\.symbol))
            omitted = local.filter { !imported.contains($0.symbol) }.sorted { $0.symbol.code < $1.symbol.code }
            changes = try table.rows.map { row in
                let matches = grouped[row.symbol] ?? []
                guard matches.count <= 1, matches.allSatisfy({
                    $0.currency == .cny && ($0.assetClass == nil || $0.assetClass == .stock)
                }) else { throw Failure.ambiguous }
                return Change(row: row, before: matches.first)
            }
            self.account = account
        }
    }
}
