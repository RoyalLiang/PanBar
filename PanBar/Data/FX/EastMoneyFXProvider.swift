import Foundation

/// 货币对方向:`from → to`,持有 from 1 单位可换 to 多少。
struct FXRate: Equatable, Codable, Sendable {
    let from: Currency
    let to: Currency
    let rate: Decimal
    let asOf: Date
}

protocol FXProvider: Sendable {
    func fetch(pairs: [(Currency, Currency)]) async throws -> [FXRate]
}

/// 东方财富外汇接口。
///
/// 只拉 2 个基础对:
///   - USDCNY:`120.USDCNYC`(美元人民币中间价)
///   - HKDCNY:`120.HKDCNYC`(港币人民币中间价)
///
/// 其他所有方向(USD→HKD / CNY→USD / CNY→HKD / HKD→USD 等)
/// 在 FXService 里用 CNY 作枢轴换算。
struct EastMoneyFXProvider: FXProvider {
    let http: HTTPClient

    init(http: HTTPClient = HTTPClient(defaultHeaders: ["Referer": "https://quote.eastmoney.com/"])) {
        self.http = http
    }

    func fetch(pairs: [(Currency, Currency)]) async throws -> [FXRate] {
        let requested = Set(pairs.compactMap { from, to in to == .cny ? from : nil })
        return await withTaskGroup(of: FXRate?.self) { group in
            for currency in requested where currency == .usd || currency == .hkd {
                group.addTask {
                    try? await fetchSecid("120." + currency.rawValue + "CNYC", from: currency, to: .cny)
                }
            }
            var rates: [FXRate] = []
            for await rate in group { if let rate { rates.append(rate) } }
            return rates
        }
    }

    private func fetchSecid(_ secid: String, from: Currency, to: Currency) async throws -> FXRate? {
        var comps = URLComponents(string: "https://push2.eastmoney.com/api/qt/stock/get")!
        comps.queryItems = [
            URLQueryItem(name: "fltt", value: "2"),
            URLQueryItem(name: "invt", value: "2"),
            URLQueryItem(name: "fields", value: "f43,f57,f58"),
            URLQueryItem(name: "secid", value: secid)
        ]
        guard let url = comps.url else { return nil }
        let data = try await http.fetchData(url: url)

        return try parse(data, from: from, to: to)
    }

    func parse(_ data: Data, from: Currency, to: Currency, now: Date = Date()) throws -> FXRate? {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let row = root?["data"] as? [String: Any],
              let price = EastMoneyRow(fields: row).number("f43"), price > 0 else { return nil }
        return FXRate(from: from, to: to, rate: price, asOf: now)
    }
}
