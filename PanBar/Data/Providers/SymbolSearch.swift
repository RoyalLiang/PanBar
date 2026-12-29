import Foundation

/// 搜索结果的一条匹配。
struct SymbolSearchResult: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let symbol: SymbolID
    let name: String

    init(symbol: SymbolID, name: String) {
        self.id = symbol.description
        self.symbol = symbol
        self.name = name
    }
}

/// 用腾讯 smartbox 做股票搜索(代码 / 名称 / 拼音)。
/// 接口:`https://smartbox.gtimg.cn/s3/?v=2&q={query}&t=all&c=1`
///
/// 返回(GBK):
///   `v_hint="us~aapl.oq~\u82f9\u679c~pg~GP^hk~00700~\u817e\u8baf\u63a7\u80a1~txkg~GP^...";`
///
/// 格式说明:
///   - items 用 `^` 分隔
///   - 每个 item 5 字段用 `~` 分隔:
///       [0] market = sh / sz / hk / us
///       [1] code   = 数字 / "aapl.oq"
///       [2] name   = JSON \uXXXX 转义的中文
///       [3] pinyin abbrev
///       [4] type   = GP / GP-A(股票)/ ZS(指数)/ QZ(权证)/ JJ(基金)
///
///   - 空结果:`v_hint="N";`
protocol SearchProvider: Sendable {
    func search(_ query: String) async throws -> [SymbolSearchResult]
}

final class SymbolSearch: SearchProvider {
    let http: HTTPClient

    /// 允许的「非股票」类型:基金 / ETF / LOF / 可转债。
    private static let allowedFundTypes: Set<String> = ["ETF", "LOF", "JJ", "ZQ"]

    /// 是否保留该 type。
    /// 股票类用 "GP" 前缀匹配:腾讯对不同板块返回不同后缀(主板 / 创业板 GP-A、
    /// B 股 GP-B、科创板 GP-A-KCB 等),写死全集会漏掉子类型 —— 科创板的
    /// GP-A-KCB 此前就不在白名单里,导致寒武纪(688256)等整个科创板搜不到。
    /// 过滤掉 ZS(指数,大盘里展示)/ QZ(权证)/ KJ(场外基金,无实时行情)等。
    private static func isAllowedType(_ type: String) -> Bool {
        type.hasPrefix("GP") || allowedFundTypes.contains(type)
    }

    init(http: HTTPClient = HTTPClient(defaultHeaders: ["Referer": "https://gu.qq.com/"])) {
        self.http = http
    }

    static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = trimmed.lowercased()
        for exchange in ["sh", "sz", "ss"] {
            let code: String
            if token.hasPrefix(exchange) { code = String(token.dropFirst(2)) }
            else if token.hasSuffix("." + exchange) { code = String(token.dropLast(3)) }
            else { continue }
            if code.utf8.count == 6 && code.utf8.allSatisfy({ (48...57).contains($0) }) { return code }
        }
        return trimmed
    }

    static func matches(_ query: String, symbol: SymbolID, name: String) -> Bool {
        let key = normalized(query)
        if key.isEmpty || symbol.description.localizedCaseInsensitiveContains(key)
            || name.localizedCaseInsensitiveContains(key) { return true }
        guard key.utf8.allSatisfy({ $0 < 128 }),
              let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)
        else { return false }
        let words = latin.split(whereSeparator: \.isWhitespace)
        let initials = String(words.compactMap(\.first))
        return initials.localizedCaseInsensitiveContains(key) || words.joined().localizedCaseInsensitiveContains(key)
    }

    static func request(_ query: String) -> URL? {
        let key = normalized(query)
        guard !key.isEmpty, key.count <= 128 else { return nil }
        var parts = URLComponents(string: "https://smartbox.gtimg.cn/s3/")
        parts?.queryItems = [URLQueryItem(name: "v", value: "2"), URLQueryItem(name: "q", value: key),
                            URLQueryItem(name: "t", value: "all"), URLQueryItem(name: "c", value: "1")]
        return parts?.url
    }

    func search(_ query: String) async throws -> [SymbolSearchResult] {
        guard let url = Self.request(query) else { return [] }
        let text = try await http.fetchString(url: url, encoding: GBKDecoder.encoding, timeout: 5)
        try Task.checkCancellation()
        guard text.contains("v_hint=") else { throw HTTPError.decoding }
        return parse(text)
    }

    func parse(_ raw: String) -> [SymbolSearchResult] {
        guard let eqIdx = raw.firstIndex(of: "=") else { return [] }
        let after = raw[raw.index(after: eqIdx)...]
        let stripped = after.trimmingCharacters(in: CharacterSet(charactersIn: " ;\"\n\r"))
        // 空结果用 "N" 标识
        if stripped.isEmpty || stripped == "N" { return [] }

        let items = stripped.split(separator: "^").map(String.init)
        var seen = Set<String>()
        var out: [SymbolSearchResult] = []

        for item in items {
            let fields = item.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5 else { continue }
            let marketStr = fields[0]
            let rawCode = fields[1]
            let nameRaw = fields[2]
            let type = fields[4]

            guard Self.isAllowedType(type) else { continue }
            guard let sid = decodeSymbol(market: marketStr, rawCode: rawCode) else { continue }
            if !sid.isValid || !seen.insert(sid.storageKey).inserted { continue }

            let name = decodeJSONString(nameRaw)
            out.append(SymbolSearchResult(symbol: sid, name: name.isEmpty ? sid.code : name))
            if out.count >= 30 { break }
        }
        return out
    }

    private func decodeSymbol(market: String, rawCode: String) -> SymbolID? {
        let m = market.lowercased()
        let code = rawCode.trimmingCharacters(in: .whitespaces)
        switch m {
        case "sh", "sz":
            return SymbolID(code: code, market: .a)
        case "hk":
            // HK 5 位数,前导补零(腾讯可能返回 "00700" 或 "700")
            let padded = code.leftPadded(toLength: 5, withPad: "0")
            return SymbolID(code: padded, market: .hk)
        case "us":
            // Only remove a feed suffix, preserving share classes such as BRK.B.
            let suffixes = [".oq", ".n", ".ps"]
            let suffix = suffixes.first { code.lowercased().hasSuffix($0) } ?? ""
            let body = String(code.dropLast(suffix.count))
            guard !body.isEmpty else { return nil }
            return SymbolID(code: body.uppercased(), market: .us)
        default:
            return nil
        }
    }

    /// 解码 JSON 风格的 \uXXXX 转义。
    /// 包一层引号丢给 JSONDecoder 是最稳的做法。
    private func decodeJSONString(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\"", with: "\\\"")
        let wrapped = "\"\(escaped)\""
        guard let data = wrapped.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(String.self, from: data) else {
            return s
        }
        return decoded
    }
}
