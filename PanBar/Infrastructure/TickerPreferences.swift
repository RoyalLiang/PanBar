import Foundation
import Combine

/// 用户可配置的滚动相关偏好。读取自 SettingsRepository,变更时同步落库,并通过 @Published 通知视图。
@MainActor
final class TickerPreferences: ObservableObject {
    @Published var colorScheme: TickerColorScheme {
        didSet {
            if oldValue != colorScheme {
                try? repo.setColorScheme(colorScheme)
            }
        }
    }
    @Published var scrollSpeed: ScrollSpeed {
        didSet { if oldValue != scrollSpeed { try? repo.set(SettingsRepository.Keys.tickerSpeed, scrollSpeed.rawValue) } }
    }
    @Published var pauseOnHover: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.pauseOnHover, pauseOnHover ? "1" : "0") }
    }
    @Published var pauseWhenClosed: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.pauseWhenClosed, pauseWhenClosed ? "1" : "0") }
    }
    @Published var maxItems: Int {
        didSet { try? repo.set(SettingsRepository.Keys.maxTickerItems, "\(maxItems)") }
    }
    @Published var showTotalAssets: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowTotalAssets, showTotalAssets ? "1" : "0") }
    }
    @Published var showTodayPnL: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowTodayPnL, showTodayPnL ? "1" : "0") }
    }
    @Published var showAllTimePnL: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowAllTimePnL, showAllTimePnL ? "1" : "0") }
    }
    @Published var showAppIcon: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowAppIcon, showAppIcon ? "1" : "0") }
    }
    @Published var showQuoteCode: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowQuoteCode, showQuoteCode ? "1" : "0") }
    }
    @Published var showQuoteName: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowQuoteName, showQuoteName ? "1" : "0") }
    }
    @Published var menuBarWidth: Int {
        didSet {
            let clamped = Self.clampMenuBarWidth(menuBarWidth)
            if clamped != menuBarWidth {
                menuBarWidth = clamped
            } else {
                try? repo.set(SettingsRepository.Keys.tickerMenuBarWidth, "\(menuBarWidth)")
            }
        }
    }
    @Published var scrollMenuBarWidth: Int {
        didSet {
            let clamped = Self.clampScrollMenuBarWidth(scrollMenuBarWidth)
            if clamped != scrollMenuBarWidth {
                scrollMenuBarWidth = clamped
            } else {
                try? repo.set(SettingsRepository.Keys.tickerScrollMenuBarWidth, "\(scrollMenuBarWidth)")
            }
        }
    }
    @Published var carouselMenuBarWidth: Int {
        didSet {
            let clamped = Self.clampCarouselMenuBarWidth(carouselMenuBarWidth)
            if clamped != carouselMenuBarWidth {
                carouselMenuBarWidth = clamped
            } else {
                try? repo.set(SettingsRepository.Keys.tickerCarouselMenuBarWidth, "\(carouselMenuBarWidth)")
            }
        }
    }
    @Published var compactMenuBarWidth: Int {
        didSet {
            let clamped = Self.clampCompactMenuBarWidth(compactMenuBarWidth)
            if clamped != compactMenuBarWidth {
                compactMenuBarWidth = clamped
            } else {
                try? repo.set(SettingsRepository.Keys.tickerCompactMenuBarWidth, "\(compactMenuBarWidth)")
            }
        }
    }
    @Published var scrollAutoWidth: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerScrollAutoWidth, scrollAutoWidth ? "1" : "0") }
    }
    @Published var carouselAutoWidth: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerCarouselAutoWidth, carouselAutoWidth ? "1" : "0") }
    }
    @Published var compactAutoWidth: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerCompactAutoWidth, compactAutoWidth ? "1" : "0") }
    }
    @Published var openMarketsFirst: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.openMarketsFirst, openMarketsFirst ? "1" : "0") }
    }
    /// 哪些大盘指数显示在菜单栏中(存 IndexDescriptor.id 集合)。
    @Published var tickerIndexIDs: Set<String> {
        didSet {
            if let data = try? JSONEncoder().encode(Array(tickerIndexIDs).sorted()),
               let json = String(data: data, encoding: .utf8) {
                try? repo.set(SettingsRepository.Keys.tickerIndexIDs, json)
            }
        }
    }
    /// 菜单栏展现形式。
    @Published var displayMode: TickerDisplayMode {
        didSet { try? repo.set(SettingsRepository.Keys.tickerDisplayMode, displayMode.rawValue) }
    }
    /// 极简模式下显示哪个汇总指标(today / total / allTime)。
    @Published var minimalMetric: MinimalMetric {
        didSet { try? repo.set(SettingsRepository.Keys.tickerMinimalMetric, minimalMetric.rawValue) }
    }
    /// 轮播每条停留秒数(2/3/4/6/10),只对 carousel 模式生效。
    @Published var carouselDwell: Int {
        didSet { try? repo.set(SettingsRepository.Keys.tickerCarouselDwell, "\(carouselDwell)") }
    }
    @Published var showDirectionArrow: Bool {
        didSet { try? repo.set(SettingsRepository.Keys.tickerShowDirectionArrow, showDirectionArrow ? "1" : "0") }
    }

    struct Layout: Codable, Identifiable {
        var id = UUID()
        let name: String
        let mode: TickerDisplayMode
        let order: [MenuWidget]
        let enabled: Set<MenuWidget>
        let pins: Set<String>
        let maxItems: Int
        let priority: Bool
        let arrow: Bool
        let stocks: Bool
        let speed: ScrollSpeed
        let dwell: Int
        let showCode: Bool
        let showName: Bool
    }

    @Published var widgetOrder: [MenuWidget] = MenuWidget.allCases {
        didSet { persist(widgetOrder, key: "menuWidgetOrder") }
    }
    @Published var showSession = true {
        didSet { try? repo.set("menuSession", showSession ? "1" : "0") }
    }
    @Published var showStocks = true {
        didSet { try? repo.set("menuStocks", showStocks ? "1" : "0") }
    }
    @Published private(set) var layouts: [Layout] = [] {
        didSet { persist(layouts, key: "menuLayouts") }
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            try? repo.set(key, String(decoding: data, as: UTF8.self))
        }
    }

    func enabled(_ widget: MenuWidget) -> Bool {
        switch widget {
        case .session: return showSession
        case .sinceClose: return showTodayPnL
        case .unrealized: return showAllTimePnL
        case .value: return showTotalAssets
        }
    }

    func set(_ widget: MenuWidget, enabled: Bool) {
        switch widget {
        case .session: showSession = enabled
        case .sinceClose: showTodayPnL = enabled
        case .unrealized: showAllTimePnL = enabled
        case .value: showTotalAssets = enabled
        }
    }

    func move(_ widget: MenuWidget, by offset: Int) {
        guard let index = widgetOrder.firstIndex(of: widget), widgetOrder.indices.contains(index + offset) else { return }
        widgetOrder.swapAt(index, index + offset)
    }

    func saveLayout(name: String) {
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(36))
        guard !title.isEmpty, !layouts.contains(where: { $0.name == title }) else { return }
        layouts.append(Layout(name: title, mode: displayMode, order: widgetOrder,
                              enabled: Set(widgetOrder.filter(enabled)), pins: tickerIndexIDs,
                              maxItems: maxItems, priority: openMarketsFirst, arrow: showDirectionArrow,
                              stocks: showStocks, speed: scrollSpeed, dwell: carouselDwell,
                              showCode: showQuoteCode, showName: showQuoteName))
    }

    func applyLayout(_ layout: Layout) {
        displayMode = layout.mode == .minimal ? .compact : layout.mode
        widgetOrder = MenuWidget.normalized(layout.order)
        for widget in widgetOrder { set(widget, enabled: layout.enabled.contains(widget)) }
        tickerIndexIDs = layout.pins.intersection(IndexCatalog.all.map(\.id))
        maxItems = max(1, min(50, layout.maxItems))
        openMarketsFirst = layout.priority
        showDirectionArrow = layout.arrow
        showStocks = layout.stocks
        scrollSpeed = layout.speed
        carouselDwell = min(10, max(2, layout.dwell))
        showQuoteCode = layout.showCode
        showQuoteName = layout.showName
    }

    func removeLayout(_ layout: Layout) { layouts.removeAll { $0.id == layout.id } }

    private let repo: SettingsRepository

    private static func clampMenuBarWidth(_ value: Int) -> Int {
        min(520, max(80, value))
    }

    private static func clampScrollMenuBarWidth(_ value: Int) -> Int {
        min(720, max(160, value))
    }

    private static func clampCarouselMenuBarWidth(_ value: Int) -> Int {
        min(360, max(100, value))
    }

    private static func clampCompactMenuBarWidth(_ value: Int) -> Int {
        min(360, max(60, value))
    }

    init(repo: SettingsRepository) {
        self.repo = repo
        let decoder = JSONDecoder()
        if let text = repo.string("menuWidgetOrder"),
           let order = try? decoder.decode([MenuWidget].self, from: Data(text.utf8)) {
            widgetOrder = MenuWidget.normalized(order)
        }
        if let text = repo.string("menuLayouts"),
           let saved = try? decoder.decode([Layout].self, from: Data(text.utf8)) { layouts = saved }
        showSession = repo.string("menuSession") == "1"
        showStocks = repo.string("menuStocks") != "0"
        self.colorScheme = repo.colorScheme
        self.scrollSpeed = ScrollSpeed(rawValue: repo.string(SettingsRepository.Keys.tickerSpeed) ?? "") ?? .medium
        self.pauseOnHover = repo.string(SettingsRepository.Keys.pauseOnHover) != "0"
        self.pauseWhenClosed = repo.string(SettingsRepository.Keys.pauseWhenClosed) != "0"
        self.openMarketsFirst = repo.string(SettingsRepository.Keys.openMarketsFirst) == "1"
        self.maxItems = min(50, max(1, Int(repo.string(SettingsRepository.Keys.maxTickerItems) ?? "") ?? 10))
        // Summary 三项默认不显示(避免菜单栏一启动就长),用户主动开启
        self.showTotalAssets = repo.string(SettingsRepository.Keys.tickerShowTotalAssets) == "1"
        self.showTodayPnL = repo.string(SettingsRepository.Keys.tickerShowTodayPnL) == "1"
        self.showAllTimePnL = repo.string(SettingsRepository.Keys.tickerShowAllTimePnL) == "1"
        if let json = repo.string(SettingsRepository.Keys.tickerIndexIDs),
           let data = json.data(using: .utf8),
           let arr = try? JSONDecoder().decode([String].self, from: data) {
            self.tickerIndexIDs = Set(arr)
        } else {
            self.tickerIndexIDs = []
        }
        let storedDisplayMode = TickerDisplayMode(rawValue: repo.string(SettingsRepository.Keys.tickerDisplayMode) ?? "") ?? .scroll
        let migratesScrollNoCode = storedDisplayMode == .scrollNoCode
        self.displayMode = migratesScrollNoCode ? .scroll : storedDisplayMode
        if migratesScrollNoCode {
            try? repo.set(SettingsRepository.Keys.tickerDisplayMode, TickerDisplayMode.scroll.rawValue)
        }
        self.minimalMetric = MinimalMetric(rawValue: repo.string(SettingsRepository.Keys.tickerMinimalMetric) ?? "") ?? .todayPnL
        self.carouselDwell = min(60, max(1, Int(repo.string(SettingsRepository.Keys.tickerCarouselDwell) ?? "") ?? 4))
        self.showAppIcon = repo.string(SettingsRepository.Keys.tickerShowAppIcon) != "0"
        self.showQuoteCode = migratesScrollNoCode ? false : repo.string(SettingsRepository.Keys.tickerShowQuoteCode) != "0"
        if migratesScrollNoCode {
            try? repo.set(SettingsRepository.Keys.tickerShowQuoteCode, "0")
        }
        self.showQuoteName = repo.string(SettingsRepository.Keys.tickerShowQuoteName) != "0"
        let rawLegacyWidth = Int(repo.string(SettingsRepository.Keys.tickerMenuBarWidth) ?? "") ?? 280
        let legacyWidth = Self.clampMenuBarWidth(rawLegacyWidth)
        self.menuBarWidth = legacyWidth
        try? repo.set(SettingsRepository.Keys.tickerMenuBarWidth, "\(legacyWidth)")
        let scrollWidth = Self.clampScrollMenuBarWidth(Int(repo.string(SettingsRepository.Keys.tickerScrollMenuBarWidth) ?? "") ?? max(160, legacyWidth))
        let carouselWidth = Self.clampCarouselMenuBarWidth(Int(repo.string(SettingsRepository.Keys.tickerCarouselMenuBarWidth) ?? "") ?? min(360, max(160, legacyWidth)))
        let compactWidth = Self.clampCompactMenuBarWidth(Int(repo.string(SettingsRepository.Keys.tickerCompactMenuBarWidth) ?? "") ?? 160)
        self.scrollMenuBarWidth = scrollWidth
        self.carouselMenuBarWidth = carouselWidth
        self.compactMenuBarWidth = compactWidth
        try? repo.set(SettingsRepository.Keys.tickerScrollMenuBarWidth, "\(scrollWidth)")
        try? repo.set(SettingsRepository.Keys.tickerCarouselMenuBarWidth, "\(carouselWidth)")
        try? repo.set(SettingsRepository.Keys.tickerCompactMenuBarWidth, "\(compactWidth)")
        self.scrollAutoWidth = repo.string(SettingsRepository.Keys.tickerScrollAutoWidth) == "1"
        self.carouselAutoWidth = repo.string(SettingsRepository.Keys.tickerCarouselAutoWidth) == "1"
        self.compactAutoWidth = repo.string(SettingsRepository.Keys.tickerCompactAutoWidth) != "0"
        self.showDirectionArrow = repo.string(SettingsRepository.Keys.tickerShowDirectionArrow) == "1"
        migrateMinimalModeIfNeeded()
    }

    func reload() {
        let next = TickerPreferences(repo: repo)
        layouts = next.layouts
        widgetOrder = next.widgetOrder
        showSession = next.showSession
        showStocks = next.showStocks
        colorScheme = next.colorScheme
        scrollSpeed = next.scrollSpeed
        pauseOnHover = next.pauseOnHover
        pauseWhenClosed = next.pauseWhenClosed
        openMarketsFirst = next.openMarketsFirst
        maxItems = next.maxItems
        showTotalAssets = next.showTotalAssets
        showTodayPnL = next.showTodayPnL
        showAllTimePnL = next.showAllTimePnL
        showAppIcon = next.showAppIcon
        showQuoteCode = next.showQuoteCode
        showQuoteName = next.showQuoteName
        menuBarWidth = next.menuBarWidth
        scrollMenuBarWidth = next.scrollMenuBarWidth
        carouselMenuBarWidth = next.carouselMenuBarWidth
        compactMenuBarWidth = next.compactMenuBarWidth
        scrollAutoWidth = next.scrollAutoWidth
        carouselAutoWidth = next.carouselAutoWidth
        compactAutoWidth = next.compactAutoWidth
        tickerIndexIDs = next.tickerIndexIDs
        displayMode = next.displayMode
        minimalMetric = next.minimalMetric
        carouselDwell = next.carouselDwell
        showDirectionArrow = next.showDirectionArrow
    }

    /// Presets never modify a holding, watchlist entry or privacy setting.
    func apply(_ preset: Preset) {
        displayMode = preset == .markets ? .carousel : .compact
        tickerIndexIDs = preset == .markets ? Set(IndexCatalog.all.filter { $0.market == .a }.map(\.id)) : []
        showSession = preset != .markets
        showStocks = preset != .markets
        showTodayPnL = false
        showAllTimePnL = preset == .overview
        showTotalAssets = preset == .overview
        showDirectionArrow = preset == .focus
        if preset == .markets {
            carouselAutoWidth = true
            pauseWhenClosed = false
        } else {
            compactAutoWidth = true
        }
    }

    enum Preset { case focus, markets, overview }

    private func migrateMinimalModeIfNeeded() {
        guard displayMode == .minimal else { return }

        let migratedShowTotalAssets = minimalMetric == .totalAssets
        let migratedShowTodayPnL = minimalMetric == .todayPnL
        let migratedShowAllTimePnL = minimalMetric == .allTimePnL
        showTotalAssets = migratedShowTotalAssets
        showTodayPnL = migratedShowTodayPnL
        showAllTimePnL = migratedShowAllTimePnL
        displayMode = .compact
        showDirectionArrow = true

        try? repo.set(SettingsRepository.Keys.tickerShowTotalAssets, migratedShowTotalAssets ? "1" : "0")
        try? repo.set(SettingsRepository.Keys.tickerShowTodayPnL, migratedShowTodayPnL ? "1" : "0")
        try? repo.set(SettingsRepository.Keys.tickerShowAllTimePnL, migratedShowAllTimePnL ? "1" : "0")
        try? repo.set(SettingsRepository.Keys.tickerDisplayMode, TickerDisplayMode.compact.rawValue)
        try? repo.set(SettingsRepository.Keys.tickerShowDirectionArrow, "1")
    }
}

/// 菜单栏 ticker 的展现形式。
enum TickerDisplayMode: String, CaseIterable, Identifiable, Codable {
    case scroll    // 经典左右滚动(默认)
    case scrollNoCode // 旧版本兼容:现在用 showQuoteCode 控制
    case carousel  // 一条一条上下淡入轮播
    case compact   // 三个简写卡片(今日 / 总盈亏 / 总市值)
    case minimal   // 只显示一个用户选定的数字

    static let allCases: [TickerDisplayMode] = [.scroll, .carousel, .compact, .minimal]

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .scroll:   return L("displayMode.scroll", comment: "")
        case .scrollNoCode: return L("displayMode.scroll", comment: "")
        case .carousel: return L("displayMode.carousel", comment: "")
        case .compact:  return L("displayMode.compact", comment: "")
        case .minimal:  return L("displayMode.minimal", comment: "")
        }
    }
}

/// 极简模式下显示哪个汇总指标。
enum MinimalMetric: String, CaseIterable, Identifiable, Codable {
    case todayPnL
    case allTimePnL
    case totalAssets

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .todayPnL:    return L("summary.today", comment: "")
        case .allTimePnL:  return L("summary.allTime", comment: "")
        case .totalAssets: return L("summary.totalAssets", comment: "")
        }
    }
}

enum ScrollSpeed: String, CaseIterable, Codable, Identifiable {
    case slow, medium, fast
    var id: String { rawValue }
    var pixelsPerSecond: CGFloat {
        switch self {
        case .slow:   return 18
        case .medium: return 30
        case .fast:   return 48
        }
    }
    var displayName: String {
        switch self {
        case .slow:   return L("speed.slow", comment: "")
        case .medium: return L("speed.medium", comment: "")
        case .fast:   return L("speed.fast", comment: "")
        }
    }
}
