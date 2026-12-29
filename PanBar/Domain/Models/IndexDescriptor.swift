import Foundation

/// 大盘指数描述符。每个指数自带本地化名 + EM secid + 货币。
/// 不复用 SymbolID,因为指数代码空间和股票冲突(000001 既可以是平安银行也可以是上证指数)。
struct IndexDescriptor: Codable, Identifiable, Hashable, Sendable {
    let id: String              // "SH000001"
    let nameZh: String
    let nameEn: String
    let market: Market
    let emSecid: String         // "1.000001"
    let currency: Currency

    private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }
    var displayName: String { chinese ? nameZh : nameEn }

    var shortName: String {
        switch id {
        case "SH000001": return chinese ? "沪指" : "SSE"
        case "SZ399001": return chinese ? "深成" : "SZSE"
        case "SZ399006": return chinese ? "创业板" : "ChiNext"
        case "SH000300": return chinese ? "沪深300" : "CSI300"
        case "HSI": return chinese ? "恒指" : id
        case "DJIA": return chinese ? "道指" : id
        case "NDX": return chinese ? "纳100" : id
        case "SPX": return chinese ? "标普" : id
        default: return displayName
        }
    }
}

enum IndexCatalog {
    static let all: [IndexDescriptor] = [
        IndexDescriptor(id: "SH000001", nameZh: "上证指数",   nameEn: "SSE Composite",  market: .a,  emSecid: "1.000001", currency: .cny),
        IndexDescriptor(id: "SZ399001", nameZh: "深证成指",   nameEn: "SZSE Component", market: .a,  emSecid: "0.399001", currency: .cny),
        IndexDescriptor(id: "SZ399006", nameZh: "创业板指",   nameEn: "ChiNext",        market: .a,  emSecid: "0.399006", currency: .cny),
        IndexDescriptor(id: "SH000300", nameZh: "沪深300",    nameEn: "CSI 300",        market: .a,  emSecid: "1.000300", currency: .cny),
        IndexDescriptor(id: "HSI",      nameZh: "恒生指数",   nameEn: "Hang Seng",      market: .hk, emSecid: "100.HSI",  currency: .hkd),
        IndexDescriptor(id: "DJIA",     nameZh: "道琼斯",     nameEn: "Dow Jones",      market: .us, emSecid: "100.DJIA", currency: .usd),
        IndexDescriptor(id: "NDX",      nameZh: "纳斯达克100", nameEn: "NASDAQ 100",    market: .us, emSecid: "100.NDX",  currency: .usd),
        IndexDescriptor(id: "SPX",      nameZh: "标普500",    nameEn: "S&P 500",        market: .us, emSecid: "100.SPX",  currency: .usd)
    ]
}

struct IndexQuote: Codable, Identifiable, Equatable, Sendable {
    var id: String { descriptor.id }
    let descriptor: IndexDescriptor
    let price: Decimal
    let prevClose: Decimal
    let change: Decimal
    let changePct: Double
    var fetchedAt = Date()
    var isCached = false
    var source: ProviderID?
    var quotedAt: Date? = nil
}

extension IndexDescriptor {
    // An index and a security can share digits. Never pass an index through
    // the stock prefix heuristic (000001 is a Shenzhen stock and a Shanghai index).
    var tencentCode: String? {
        switch id {
        case "SH000001", "SH000300", "SZ399001", "SZ399006": return id.lowercased()
        case "HSI": return "hkHSI"
        case "DJIA": return "us.DJI"
        case "SPX": return "us.INX"
        case "NDX": return "us.NDX"
        default: return nil
        }
    }
}

extension IndexQuote {
    func delayed(at now: Date, mainlandOpen: Bool) -> Bool {
        guard mainlandOpen, descriptor.market == .a else { return false }
        guard let quotedAt else { return true }
        return !(-5...30).contains(now.timeIntervalSince(quotedAt))
    }

    static func merge(_ updates: [Self], cached: [Self], catalog: [IndexDescriptor] = IndexCatalog.all) -> [Self] {
        var byID: [String: Self] = [:]
        for var item in cached where item.price > 0 && item.prevClose > 0 {
            item.isCached = true
            byID[item.id] = item
        }
        for item in updates where item.price > 0 && item.prevClose > 0 {
            if item.descriptor.market == .a, let old = byID[item.id]?.quotedAt, old <= item.fetchedAt,
               old > (item.quotedAt ?? .distantPast) { continue }
            byID[item.id] = item
        }
        return catalog.compactMap { byID[$0.id] }
    }
}
