import Foundation

protocol IndexProviding: Sendable {
    func fetch(_ indices: [IndexDescriptor]) async throws -> [IndexQuote]
}

/// Independent of holdings, the stock search filter and the market clock.
/// A bad row, a partial response or a failed provider must not erase the rest.
actor IndexService {
    private let providers: [IndexProviding]

    init(providers: [IndexProviding] = [EastMoneyIndices(), TencentIndices()]) {
        self.providers = providers
    }

    func fetchAll(_ indices: [IndexDescriptor] = IndexCatalog.all,
                  mainlandSession: Date? = nil) async throws -> [IndexQuote] {
        var pending = indices
        var found: [String: IndexQuote] = [:]
        for provider in providers where !pending.isEmpty {
            try Task.checkCancellation()
            let batch = (try? await provider.fetch(pending)) ?? []
            let requested = Set(pending.map(\.id))
            for row in batch where row.price > 0 && row.prevClose > 0 && requested.contains(row.id) {
                if let mainlandSession, row.descriptor.market == .a, let time = row.quotedAt,
                    time.timeIntervalSince(mainlandSession) > 5 { continue }
                if let previous = found[row.id], (previous.quotedAt ?? .distantPast) >= (row.quotedAt ?? .distantPast) {
                    continue
                }
                found[row.id] = row
            }
            pending.removeAll { index in
                guard let row = found[index.id] else { return false }
                guard let mainlandSession else { return true }
                return !row.delayed(at: mainlandSession, mainlandOpen: true)
            }
        }
        try Task.checkCancellation()
        if found.isEmpty && !indices.isEmpty { throw ProviderError.empty }
        return indices.compactMap { found[$0.id] }
    }
}

struct EastMoneyIndices: IndexProviding {
    var http = HTTPClient(defaultHeaders: ["Referer": "https://quote.eastmoney.com/"])

    func fetch(_ indices: [IndexDescriptor]) async throws -> [IndexQuote] {
        let url = try EastMoneyRow.request(secids: indices.map(\.emSecid))
        let data = try await http.fetchData(url: url, timeout: 5)
        return try parse(data, indices: indices)
    }

    func parse(_ data: Data, indices: [IndexDescriptor] = IndexCatalog.all) throws -> [IndexQuote] {
        let lookup = Dictionary(indices.map { ($0.emSecid, $0) }, uniquingKeysWith: { first, _ in first })
        return try EastMoneyRow.decode(data).compactMap { row in
            guard let key = row.secid, let desc = lookup[key], let prices = row.prices else { return nil }
            let change = prices.current - prices.previous
            let ratio = row.number("f3").map { $0 / 100 } ?? (change / prices.previous)
            return IndexQuote(descriptor: desc, price: prices.current, prevClose: prices.previous,
                              change: change, changePct: NSDecimalNumber(decimal: ratio).doubleValue, source: .eastmoney,
                              quotedAt: row.number("f124").map { Date(timeIntervalSince1970: NSDecimalNumber(decimal: $0).doubleValue) })
        }
    }
}

struct TencentIndices: IndexProviding {
    var http = HTTPClient(defaultHeaders: ["Referer": "https://gu.qq.com/"])

    func fetch(_ indices: [IndexDescriptor]) async throws -> [IndexQuote] {
        let codes = indices.compactMap(\.tencentCode)
        guard !codes.isEmpty, let url = URL(string: "https://qt.gtimg.cn/?q=" + codes.joined(separator: ",")) else { return [] }
        let data = try await http.fetchData(url: url, timeout: 5)
        // Index names come from the catalog. Only ASCII fields are required.
        return parse(String(decoding: data, as: UTF8.self), indices: indices)
    }

    func parse(_ text: String, indices: [IndexDescriptor] = IndexCatalog.all) -> [IndexQuote] {
        text.split(whereSeparator: { $0 == ";" || $0.isNewline }).compactMap { line in
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { return nil }
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let desc = indices.first(where: { index in
                guard let code = index.tencentCode?.uppercased() else { return false }
                let expected = "V_" + code
                return key == expected || (index.market == .us && key == expected.replacingOccurrences(of: ".", with: ""))
            }) else { return nil }
            let fields = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                .split(separator: "~", omittingEmptySubsequences: false)
            guard fields.count >= 5,
                  let price = MarketNumber.parse(String(fields[3])), price > 0,
                  let prev = MarketNumber.parse(String(fields[4])), prev > 0 else { return nil }
            let change = price - prev
            return IndexQuote(descriptor: desc, price: price, prevClose: prev, change: change,
                              changePct: NSDecimalNumber(decimal: change / prev).doubleValue, source: .tencent,
                              quotedAt: TencentProvider().parseTencentTime(fields.count > 30 ? String(fields[30]) : nil, market: desc.market))
        }
    }
}
