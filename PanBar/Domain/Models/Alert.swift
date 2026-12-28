import Foundation

enum AlertCondition: String, Codable, CaseIterable, Sendable {
    case priceAbove          // 价格 ≥ 阈值
    case priceBelow          // 价格 ≤ 阈值
    case changePctAbove      // 日涨跌幅 ≥ 阈值(小数 0.05 = 5%)
    case changePctBelow
    case returnAbove, returnBelow
    case pnlAbove, pnlBelow
    case weightAbove

    var displayName: String {
        switch self {
        case .priceAbove:     return L("alert.cond.priceAbove", comment: "")
        case .priceBelow:     return L("alert.cond.priceBelow", comment: "")
        case .changePctAbove: return L("alert.cond.changePctAbove", comment: "")
        case .changePctBelow: return L("alert.cond.changePctBelow", comment: "")
        case .returnAbove: return L("alert.cond.returnAbove")
        case .returnBelow: return L("alert.cond.returnBelow")
        case .pnlAbove: return L("alert.cond.pnlAbove")
        case .pnlBelow: return L("alert.cond.pnlBelow")
        case .weightAbove: return L("alert.cond.weightAbove")
        }
    }

    var isPercent: Bool {
        switch self {
        case .changePctAbove, .changePctBelow, .returnAbove, .returnBelow, .weightAbove: return true
        case .priceAbove, .priceBelow, .pnlAbove, .pnlBelow: return false
        }
    }

    var needsPosition: Bool {
        switch self {
        case .returnAbove, .returnBelow, .pnlAbove, .pnlBelow, .weightAbove: return true
        default: return false
        }
    }

    func accepts(_ value: Decimal) -> Bool {
        switch self {
        case .weightAbove: return (0...1).contains(value)
        case .priceAbove, .priceBelow: return value > 0
        default: return !value.isNaN
        }
    }
}

enum ConditionLogic: String, Codable, CaseIterable, Sendable {
    case and, or
    var displayName: String {
        switch self {
        case .and: return L("alert.logic.and", comment: "")
        case .or:  return L("alert.logic.or", comment: "")
        }
    }
}

struct Alert: Equatable, Codable, Sendable, Identifiable {
    let id: UUID
    var symbol: SymbolID
    var name: String

    // 主条件
    var condition: AlertCondition
    var threshold: Decimal

    // 可选副条件
    var secondaryCondition: AlertCondition?
    var secondaryThreshold: Decimal?
    var conditionLogic: ConditionLogic

    var crossingOnly: Bool? = nil
    var isActive: Bool
    var lastTriggeredAt: Date?
    var cooldownSeconds: Int

    // 频率 + 时间窗口
    var maxTriggersPerDay: Int?            // nil = 无限
    var triggerCountToday: Int
    var lastTriggerDay: String?            // "YYYY-MM-DD",每过新一天重置 count
    var tradingHoursOnly: Bool
    var weekdaysOnly: Bool

    var createdAt: Date

    init(
        id: UUID = UUID(),
        symbol: SymbolID,
        name: String,
        condition: AlertCondition,
        threshold: Decimal,
        secondaryCondition: AlertCondition? = nil,
        secondaryThreshold: Decimal? = nil,
        conditionLogic: ConditionLogic = .and,
        isActive: Bool = true,
        lastTriggeredAt: Date? = nil,
        cooldownSeconds: Int = 300,
        maxTriggersPerDay: Int? = nil,
        triggerCountToday: Int = 0,
        lastTriggerDay: String? = nil,
        tradingHoursOnly: Bool = false,
        weekdaysOnly: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.symbol = symbol
        self.name = name
        self.condition = condition
        self.threshold = threshold
        self.secondaryCondition = secondaryCondition
        self.secondaryThreshold = secondaryThreshold
        self.conditionLogic = conditionLogic
        self.isActive = isActive
        self.lastTriggeredAt = lastTriggeredAt
        self.cooldownSeconds = cooldownSeconds
        self.maxTriggersPerDay = maxTriggersPerDay
        self.triggerCountToday = triggerCountToday
        self.lastTriggerDay = lastTriggerDay
        self.tradingHoursOnly = tradingHoursOnly
        self.weekdaysOnly = weekdaysOnly
        self.createdAt = createdAt
    }

    func inCooldown(at date: Date = Date()) -> Bool {
        guard let last = lastTriggeredAt else { return false }
        return date.timeIntervalSince(last) < TimeInterval(cooldownSeconds)
    }

    func dayKey(at date: Date = Date()) -> String {
        MarketClock.dateString(date, tz: symbol.market.timeZone)
    }
}
