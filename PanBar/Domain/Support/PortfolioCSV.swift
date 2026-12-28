import Foundation

struct CSVFailure: LocalizedError {
    let row: Int
    var errorDescription: String? { String(format: L("csv.invalidRow"), row) }
}

enum CSVPortfolioIO {
    private static func field(_ text: String) -> String {
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func exportHoldings(_ holdings: [Holding]) -> String {
        let rows = holdings.map { h in
            [h.symbol.code, h.symbol.market.rawValue, field(h.name), "\(h.quantity)", "\(h.costPrice)",
             h.currency.rawValue, field(h.note ?? ""), h.portfolioID?.uuidString ?? ""].joined(separator: ",")
        }
        return (["symbol,market,name,quantity,cost_price,currency,note,portfolio_id"] + rows).joined(separator: "\r\n")
    }

    static func exportWatchlist(_ items: [WatchItem]) -> String {
        let rows = items.map { [$0.symbol.code, $0.symbol.market.rawValue, field($0.name), "\($0.order)"].joined(separator: ",") }
        return (["symbol,market,name,order"] + rows).joined(separator: "\r\n")
    }

    static func importHoldings(_ text: String) throws -> [Holding] {
        try rows(text, header: ["symbol","market","name","quantity","cost_price","currency","note","portfolio_id"], required: 5)
            .enumerated().map { i, row in
                let error = CSVFailure(row: i + 2)
                guard let market = Market(rawValue: row[1].lowercased()),
                      let quantity = MarketNumber.parse(row[3]), quantity > 0,
                      let cost = MarketNumber.parse(row[4]), cost > 0 else { throw error }
                let symbol = SymbolID(code: row[0], market: market)
                let currency = row[safe: 5] ?? ""
                let account = row[safe: 7] ?? ""
                guard symbol.isValid, currency.isEmpty || currency.uppercased() == market.defaultCurrency.rawValue,
                      account.isEmpty || UUID(uuidString: account) != nil else { throw error }
                let note = row[safe: 6] ?? ""
                return Holding(portfolioID: UUID(uuidString: account), symbol: symbol, name: row[2],
                               quantity: quantity, costPrice: cost, note: note.isEmpty ? nil : note)
            }
    }

    static func importWatchlist(_ text: String) throws -> [WatchItem] {
        try rows(text, header: ["symbol","market","name","order"], required: 3)
            .enumerated().map { i, row in
                let error = CSVFailure(row: i + 2)
                guard let market = Market(rawValue: row[1].lowercased()) else { throw error }
                let symbol = SymbolID(code: row[0], market: market)
                guard symbol.isValid, let order = Int(row[safe: 3] ?? String(i)) else { throw error }
                return WatchItem(symbol: symbol, name: row[2], order: order)
            }
    }

    /// Parse logical records. Quoted newlines and escaped double quotes survive a round trip.
    static func rows(_ text: String, header: [String], required: Int, maxRecords: Int = .max) throws -> [[String]] {
        let rows = try table(text, separator: ",", maxColumns: header.count, maxRecords: maxRecords)
        guard let first = rows.first, first.count >= required,
              first.map({ $0.lowercased() }) == Array(header.prefix(first.count)) else { throw CSVFailure(row: 1) }
        return Array(rows.dropFirst())
    }

    static func table(_ text: String, separator: Character, maxColumns: Int, maxRecords: Int) throws -> [[String]] {
        enum State { case start, plain, quoted, closed }
        var state = State.start
        var rows: [[String]] = []
        var row: [String] = []
        var value = ""
        var input = text.drop(while: { $0 == "\u{feff}" })
        while let c = input.popFirst() {
            if state == .quoted {
                if c == "\"" { state = .closed } else { value.append(c) }
            } else if c == "\"" && state == .closed {
                value.append(c)
                state = .quoted
            } else if c == "\"" && state == .start {
                state = .quoted
            } else if c == separator || c.isNewline {
                row.append(value)
                guard row.count <= maxColumns else { throw CSVFailure(row: rows.count + 1) }
                if c.isNewline {
                    if row != [""] {
                        guard rows.count < maxRecords else { throw CSVFailure(row: rows.count + 1) }
                        rows.append(row)
                    }
                    row = []
                }
                value = ""
                state = .start
            } else {
                guard state != .closed, c != "\"" else { throw CSVFailure(row: rows.count + 1) }
                value.append(c)
                state = .plain
            }
        }
        guard state != .quoted else { throw CSVFailure(row: rows.count + 1) }
        if !row.isEmpty || !value.isEmpty { rows.append(row + [value]) }
        guard let first = rows.first, first.count <= maxColumns, rows.count > 1 else { throw CSVFailure(row: 1) }
        guard rows.count <= maxRecords else { throw CSVFailure(row: rows.count) }
        for (i, item) in rows.enumerated().dropFirst() where item.count != first.count {
            throw CSVFailure(row: i + 1)
        }
        return rows
    }
}
