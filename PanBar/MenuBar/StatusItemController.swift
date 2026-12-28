import AppKit
import Carbon
import Combine

/// 持有 NSStatusItem 与自绘的 TickerView。
@MainActor
final class StatusItemController {
    private let statusItem: NSStatusItem
    /// 真实的 ticker 视图,类型随 displayMode 变化(滚动/轮播/固定/极简)。
    private var tickerView: MenuBarTickerView
    private let popoverController: PopoverController
    private let refresher: QuoteRefresher
    private let prefs: TickerPreferences
    private let settingsRepo: SettingsRepository
    private var renderer: TickerRenderer
    private var cancellables = Set<AnyCancellable>()
    private var contextMenu: NSMenu
    private var screenSharingMonitor: ScreenSharingMonitor?
    private var privacyHidden: Bool = false
    private var currentMode: TickerDisplayMode = .scroll
    private var lockedPopoverLength: CGFloat?

    init(
        refresher: QuoteRefresher,
        popoverController: PopoverController,
        prefs: TickerPreferences,
        settingsRepo: SettingsRepository
    ) {
        self.refresher = refresher
        self.popoverController = popoverController
        self.prefs = prefs
        self.settingsRepo = settingsRepo
        self.renderer = TickerRenderer(scheme: prefs.colorScheme)
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // autosaveName 让 macOS 持久化用户 ⌘-拖到的位置,下次启动不重置。
        // 这是「被刘海挡掉」时唯一能做的:用户挪到 notch 左边后位置就保住了。
        self.statusItem.autosaveName = "app.panbar.PanBar.statusItem"
        self.currentMode = prefs.displayMode
        self.tickerView = Self.makeView(for: prefs.displayMode, scheme: prefs.colorScheme)
        self.contextMenu = NSMenu()

        // 屏幕共享检测
        privacyHidden = settingsRepo.string(SettingsRepository.Keys.privacyManualHide) == "1"
        configureSharing(enabled: settingsRepo.string(SettingsRepository.Keys.hideOnScreenShare) != "0")
        NotificationCenter.default.publisher(for: .privacyPreferenceChanged)
            .sink { [weak self] _ in
                guard let self else { return }
                self.privacyHidden = self.settingsRepo.string(SettingsRepository.Keys.privacyManualHide) == "1"
                self.configureSharing(enabled: self.settingsRepo.string(SettingsRepository.Keys.hideOnScreenShare) != "0")
            }.store(in: &cancellables)

        configure()
        popoverController.onClose = { [weak self] in
            self?.unlockPopoverLength()
        }
        applyPrefs()
        bind()
    }

    private func applyPrefs() {
        renderer = TickerRenderer(
            scheme: prefs.colorScheme,
            showsQuoteCode: prefs.showQuoteCode,
            showsQuoteName: prefs.showQuoteName
        )
        // mode 变化:整个 view 都要换
        if prefs.displayMode != currentMode {
            swapTickerView(to: prefs.displayMode)
        }
        switch prefs.displayMode {
        case .scroll:
            tickerView.preferredTotalWidth = prefs.scrollAutoWidth ? nil : CGFloat(prefs.scrollMenuBarWidth)
        case .carousel:
            tickerView.preferredTotalWidth = prefs.carouselAutoWidth ? nil : CGFloat(prefs.carouselMenuBarWidth)
        case .compact:
            tickerView.preferredTotalWidth = prefs.compactAutoWidth ? nil : CGFloat(prefs.compactMenuBarWidth)
        case .minimal:
            tickerView.preferredTotalWidth = nil
        case .scrollNoCode:
            tickerView.preferredTotalWidth = prefs.scrollAutoWidth ? nil : CGFloat(prefs.scrollMenuBarWidth)
        }
        tickerView.showsIcon = prefs.showAppIcon
        // 各模式独立配置
        if let scroll = tickerView as? TickerView {
            scroll.pixelsPerSecond = prefs.scrollSpeed.pixelsPerSecond
            scroll.pauseOnHover = prefs.pauseOnHover
        }
        if let carousel = tickerView as? CarouselTickerView {
            carousel.pauseOnHover = prefs.pauseOnHover
            carousel.dwell = CFTimeInterval(prefs.carouselDwell)
        }
        if let compact = tickerView as? CompactTickerView {
            compact.scheme = prefs.colorScheme
            compact.showsDirectionArrow = prefs.showDirectionArrow
        }
        if let minimal = tickerView as? MinimalTickerView {
            minimal.scheme = prefs.colorScheme
        }
        tickerView.setPaused(prefs.pauseWhenClosed && refresher.allClosed)
        applyQuotes(refresher.quotes)
    }

    /// 创建对应模式的视图实例。
    private static func makeView(for mode: TickerDisplayMode, scheme: TickerColorScheme) -> MenuBarTickerView {
        let frame = NSRect(x: 0, y: 0, width: 200, height: 22)
        switch mode {
        case .scroll, .scrollNoCode:
            return TickerView(frame: frame)
        case .carousel:
            return CarouselTickerView(frame: frame)
        case .compact:
            let v = CompactTickerView(frame: frame)
            v.scheme = scheme
            return v
        case .minimal:
            let v = MinimalTickerView(frame: frame)
            v.scheme = scheme
            return v
        }
    }

    /// 切换 ticker view 时,卸下旧的回调,接上新的。view 不挂到 button 子视图,
    /// 通过 onContentChanged 回调把渲染好的 NSImage 设给 button.image。
    private func swapTickerView(to mode: TickerDisplayMode) {
        tickerView.onContentChanged = nil
        tickerView.invalidateAnimation()
        tickerView = Self.makeView(for: mode, scheme: prefs.colorScheme)
        tickerView.privacyHidden = privacyHidden || screenSharingMonitor?.isSharing == true
        wireUpTickerView()
        currentMode = mode
    }

    /// 全局 + 本地 mouse-moved 监听器,用于判断鼠标是否悬停在状态栏 ticker 上。
    private var mouseMovedMonitors: [Any] = []

    private func configure() {
        guard let button = statusItem.button else { return }
        button.frame = NSRect(x: 0, y: 0, width: tickerView.totalWidth, height: 22)
        button.target = self
        button.action = #selector(onClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // ticker 改为离屏渲染成 NSImage 贴到 button 上后(见 cbd3831),view 不在窗口
        // 层级里,加在 button 上的 NSTrackingArea 实测收不到 mouseEntered/Exited,
        // 导致 hover 暂停失效。改用 mouse-moved 监听 + 屏幕坐标判断,可靠得多。
        startHoverTracking()

        wireUpTickerView()
        buildContextMenu()
    }

    /// 用全局 + 本地 mouse-moved 监听判断鼠标是否悬停在状态栏 ticker 上,写回
    /// tickerView.hovered(滚动 / 轮播据此暂停)。鼠标移动的全局监听不需要辅助功能权限。
    private func startHoverTracking() {
        let onMove: (NSEvent) -> Void = { [weak self] _ in self?.updateHoverState() }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: onMove) {
            mouseMovedMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] event in
            self?.updateHoverState()
            return event
        }) {
            mouseMovedMonitors.append(local)
        }
    }

    private func updateHoverState() {
        guard let button = statusItem.button, let window = button.window else { return }
        let rectOnScreen = window.convertToScreen(button.convert(button.bounds, to: nil))
        let isHovering = rectOnScreen.contains(NSEvent.mouseLocation)
        if tickerView.hovered != isHovering {
            tickerView.hovered = isHovering
        }
    }

    deinit {
        mouseMovedMonitors.forEach { NSEvent.removeMonitor($0) }
    }

    /// 把当前 tickerView 接到 button:订阅内容变化 → 渲染 NSImage → 写回 button.image。
    /// view 始终不挂到 button 子视图;系统对菜单栏 subview 的 vibrancy 滤镜
    /// 只对 NSView 树生效,对 NSImage 不生效,这样能避免「app 不激活时颜色变浅」。
    private func wireUpTickerView() {
        tickerView.onContentChanged = { [weak self] in
            self?.refreshButtonImage()
        }
        refreshButtonImage()
    }

    /// 把当前 tickerView 渲染到 NSImage 并设给 button。
    private func refreshButtonImage() {
        guard let button = statusItem.button else { return }
        let image = tickerView.renderImage()
        button.image = image
        button.imagePosition = .imageOnly
        let width = lockedPopoverLength ?? tickerView.totalWidth
        if statusItem.length != width { statusItem.length = width }
    }

    private func lockPopoverLength() {
        guard lockedPopoverLength == nil else { return }
        lockedPopoverLength = max(40, statusItem.length, tickerView.totalWidth)
        let width = lockedPopoverLength ?? tickerView.totalWidth
        if statusItem.length != width { statusItem.length = width }
    }

    private func unlockPopoverLength() {
        guard lockedPopoverLength != nil else { return }
        lockedPopoverLength = nil
        refreshButtonImage()
    }

    /// 各模式根据当前数据自己组装,写回到 statusItem.length。
    private func render(quotes: [SymbolID: Quote]) {
        switch currentMode {
        case .scroll, .scrollNoCode:
            guard let view = tickerView as? TickerView else { return }
            let items = buildTickerItems(quotes: quotes)
            view.update(attributed: renderer.render(items: items))
        case .carousel:
            guard let view = tickerView as? CarouselTickerView else { return }
            // 指数放在汇总和个股前面，休市暂停时仍能看到置顶指数。
            var slots: [NSAttributedString] = []
            let lineItems = buildLineItems(quotes: quotes)
            for item in lineItems { slots.append(renderer.render(items: [item])) }
            if let summary = buildCompactSummaryString() {
                slots.insert(summary, at: min(pinnedIndices.count, slots.count))
            }
            view.update(items: slots)
        case .compact:
            guard let view = tickerView as? CompactTickerView else { return }
            let snap = refresher.snapshot
            // 三个汇总开关同样适用于 compact —— 用户只想看其中一两个时,菜单栏更窄
            let visible = snap.hasCompleteValuation
            let showSummary = prefs.showTodayPnL || prefs.showAllTimePnL || prefs.showTotalAssets
            let warning = !visible ? "—" : (snap.hasEstimate ? "≈" : nil)
            let pins = pinnedIndices
            let abbreviate = pins.count > 1 || (view.preferredTotalWidth ?? 520) < 210
            view.update(slots: CompactTickerView.Slots(
                todayPnL: visible && prefs.showTodayPnL ? snap.todayPnL : nil,
                allTimePnL: visible && prefs.showAllTimePnL ? snap.allTimePnL : nil,
                totalAssets: visible && prefs.showTotalAssets ? snap.totalAssets : nil,
                baseCurrency: snap.baseCurrency,
                indexPieces: pins.map { renderer.render(items: [$0], compactIndices: abbreviate) },
                warning: showSummary ? warning : nil
            ))
        case .minimal:
            guard let view = tickerView as? MinimalTickerView else { return }
            let snap = refresher.snapshot
            view.update(content: minimalContent(snap: snap, metric: prefs.minimalMetric))
        }
        updateIndexTooltip()
    }

    private func updateIndexTooltip() {
        let pins = pinnedIndices
        statusItem.button?.toolTip = tickerView.privacyHidden || pins.isEmpty
            ? nil : pins.map { renderer.render(items: [$0]).string }.joined(separator: "\n")
    }

    private func minimalContent(snap: PortfolioSnapshot, metric: MinimalMetric) -> MinimalTickerView.Content? {
        switch metric {
        case .todayPnL:
            return MinimalTickerView.Content(
                label: L("compact.label.today", comment: ""),
                value: snap.todayPnL,
                direction: snap.todayPnL > 0 ? .up : (snap.todayPnL < 0 ? .down : .neutral),
                currency: snap.baseCurrency
            )
        case .allTimePnL:
            return MinimalTickerView.Content(
                label: L("compact.label.allTime", comment: ""),
                value: snap.allTimePnL,
                direction: snap.allTimePnL > 0 ? .up : (snap.allTimePnL < 0 ? .down : .neutral),
                currency: snap.baseCurrency
            )
        case .totalAssets:
            return MinimalTickerView.Content(
                label: L("compact.label.total", comment: ""),
                value: snap.totalAssets,
                direction: .neutral,
                currency: snap.baseCurrency
            )
        }
    }

    private func buildContextMenu() {
        contextMenu.removeAllItems()
        contextMenu.addItem(withTitle: L("menu.refresh", comment: ""), action: #selector(refresh), keyEquivalent: "r").target = self
        contextMenu.addItem(withTitle: L("menu.showPopover", comment: ""), action: #selector(showPopover), keyEquivalent: "p").target = self
        contextMenu.addItem(.separator())
        // 隐私快捷开关:跟用户自定义的全局快捷键保持一致
        let privacyItem = NSMenuItem(
            title: privacyHidden ? L("menu.privacy.show", comment: "") : L("menu.privacy.hideNow", comment: ""),
            action: #selector(togglePrivacy),
            keyEquivalent: ""
        )
        privacyItem.target = self
        if let custom = HotkeyStore.load(id: .togglePrivacy, from: settingsRepo) ?? Optional(GlobalHotkey.HotkeyID.togglePrivacy.defaultBinding),
           custom.isValid {
            // 把 Carbon keyCode + Carbon modifiers 翻译到 NSMenuItem 的格式
            privacyItem.keyEquivalent = HotkeyBinding.character(for: custom.keyCode).lowercased()
            var mask: NSEvent.ModifierFlags = []
            if custom.carbonModifiers & UInt32(cmdKey) != 0 { mask.insert(.command) }
            if custom.carbonModifiers & UInt32(shiftKey) != 0 { mask.insert(.shift) }
            if custom.carbonModifiers & UInt32(optionKey) != 0 { mask.insert(.option) }
            if custom.carbonModifiers & UInt32(controlKey) != 0 { mask.insert(.control) }
            privacyItem.keyEquivalentModifierMask = mask
        }
        contextMenu.addItem(privacyItem)
        contextMenu.addItem(.separator())
        contextMenu.addItem(withTitle: L("menu.settings", comment: ""), action: #selector(openSettings), keyEquivalent: ",").target = self
        contextMenu.addItem(withTitle: L("menu.checkForUpdates", comment: ""), action: #selector(checkForUpdates), keyEquivalent: "").target = self
        contextMenu.addItem(.separator())
        contextMenu.addItem(withTitle: L("menu.quit", comment: ""), action: #selector(quit), keyEquivalent: "q").target = self
    }

    private func bind() {
        refresher.$openMarkets
            .receive(on: DispatchQueue.main)
            .sink { [weak self] markets in
                guard let self else { return }
                self.tickerView.setPaused(self.prefs.pauseWhenClosed && markets.isEmpty)
                if self.prefs.openMarketsFirst { self.applyQuotes(self.refresher.quotes) }
            }.store(in: &cancellables)

        refresher.$quotes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] quotes in
                self?.applyQuotes(quotes)
            }
            .store(in: &cancellables)

        // 指数变动也要重渲染(否则用户勾选了大盘但 ticker 不更新)
        refresher.$indexQuotes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.applyQuotes(self.refresher.quotes)
            }
            .store(in: &cancellables)

        // 任何 ticker 偏好变化 → 立即重渲染
        prefs.objectWillChange
            .receive(on: DispatchQueue.main)
            .debounce(for: .milliseconds(15), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyPrefs() }
            .store(in: &cancellables)
    }

    private func applyQuotes(_ quotes: [SymbolID: Quote]) {
        render(quotes: quotes)
    }

    /// Carousel 模式:把启用的汇总指标拼成一条 compact 简写字符串。
    /// 没启用任何汇总时返回 nil。
    private func buildCompactSummaryString() -> NSAttributedString? {
        let snap = refresher.snapshot
        if !snap.hasCompleteValuation { return nil }
        let font = NSFont.menuBarFont(ofSize: 0)
        var pieces: [NSAttributedString] = []

        let labelAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: font.pointSize - 1, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.55),
            .kern: 0.3
        ]
        func valueAttr(_ dir: TickerDirection) -> [NSAttributedString.Key: Any] {
            let color: NSColor
            switch dir {
            case .up:      color = SemanticColors.upNS(scheme: prefs.colorScheme)
            case .down:    color = SemanticColors.downNS(scheme: prefs.colorScheme)
            case .neutral: color = NSColor.white.withAlphaComponent(0.92)
            }
            return [
                .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold),
                .foregroundColor: color
            ]
        }

        func appendPiece(label: String, value: Decimal, direction: TickerDirection) {
            let s = NSMutableAttributedString()
            s.append(NSAttributedString(string: label + " ", attributes: labelAttr))
            let text: String
            if direction == .neutral {
                text = NumberAbbreviation.formatCurrency(value, currency: snap.baseCurrency)
            } else {
                let sign = value < 0 ? "-" : "+"
                text = sign + snap.baseCurrency.symbol +
                       NumberAbbreviation.format(value, currency: snap.baseCurrency)
            }
            s.append(NSAttributedString(string: text, attributes: valueAttr(direction)))
            pieces.append(s)
        }

        if snap.hasCompleteValuation && prefs.showTodayPnL {
            let dir: TickerDirection = snap.todayPnL > 0 ? .up : (snap.todayPnL < 0 ? .down : .neutral)
            appendPiece(label: L("compact.label.today", comment: ""), value: snap.todayPnL, direction: dir)
        }
        if snap.hasCompleteValuation && prefs.showAllTimePnL {
            let dir: TickerDirection = snap.allTimePnL > 0 ? .up : (snap.allTimePnL < 0 ? .down : .neutral)
            appendPiece(label: L("compact.label.allTime", comment: ""), value: snap.allTimePnL, direction: dir)
        }
        if prefs.showTotalAssets, snap.totalAssets > 0 {
            appendPiece(label: L("compact.label.total", comment: ""), value: snap.totalAssets, direction: .neutral)
        }

        guard !pieces.isEmpty else { return nil }
        let out = NSMutableAttributedString()
        if snap.hasEstimate { out.append(NSAttributedString(string: "≈ ", attributes: labelAttr)) }
        let separator = NSAttributedString(string: "  ", attributes: labelAttr)
        for (i, p) in pieces.enumerated() {
            if i > 0 { out.append(separator) }
            out.append(p)
        }
        return out
    }

    /// 取 quotes / 指数那一类的 ticker item(不包含 summary),供 carousel 用。
    private func buildLineItems(quotes: [SymbolID: Quote]) -> [TickerItem] {
        return buildTickerItems(quotes: quotes).filter { item in
            switch item {
            case .summary: return false
            case .quote, .index, .missingIndex: return true
            }
        }
    }

    /// 把 quotes / snapshot / 偏好聚合成 [TickerItem],scroll / carousel 共用。
    /// compact / minimal 直接从 snapshot 拿数字,不走这里。
    private func buildTickerItems(quotes: [SymbolID: Quote]) -> [TickerItem] {
        var items: [TickerItem] = []
        let snap = refresher.snapshot
        let prefix = snap.hasEstimate ? "≈" : ""
        if !snap.hasCompleteValuation && (prefs.showTodayPnL || prefs.showAllTimePnL || prefs.showTotalAssets) {
            items.append(.summary(label: L("data.unavailable"), value: "—", direction: .neutral))
        }

        if snap.hasCompleteValuation && prefs.showTodayPnL {
            let dir: TickerDirection = snap.todayPnL > 0 ? .up : (snap.todayPnL < 0 ? .down : .neutral)
            let sign = snap.todayPnL >= 0 ? "+" : "-"
            let value = prefix + sign + snap.baseCurrency.format(snap.todayPnL.magnitude) +
                String(format: " (%+.2f%%)", snap.todayPnLPct * 100)
            items.append(.summary(label: L("summary.today", comment: ""), value: value, direction: dir))
        }
        if snap.hasCompleteValuation && prefs.showAllTimePnL {
            let dir: TickerDirection = snap.allTimePnL > 0 ? .up : (snap.allTimePnL < 0 ? .down : .neutral)
            let sign = snap.allTimePnL >= 0 ? "+" : "-"
            let value = prefix + sign + snap.baseCurrency.format(snap.allTimePnL.magnitude) +
                String(format: " (%+.2f%%)", snap.allTimePnLPct * 100)
            items.append(.summary(label: L("summary.allTime", comment: ""), value: value, direction: dir))
        }
        if snap.hasCompleteValuation && prefs.showTotalAssets {
            items.append(.summary(
                label: L("summary.totalAssets", comment: ""),
                value: prefix + snap.baseCurrency.format(snap.totalAssets),
                direction: .neutral
            ))
        }

        items.insert(contentsOf: pinnedIndices, at: 0)
        let symbols = snap.positions.filter { $0.holding.inTicker }.map { $0.holding.symbol }
            + snap.watchlist.filter(\.inTicker).map(\.symbol)
        let visible = selection.stocks(symbols.filter { quotes[$0] != nil }, limit: prefs.maxItems)
        return items + visible.compactMap { symbol in
            quotes[symbol].map { TickerItem.quote($0, cached: snap.estimated(symbol)) }
        }
    }

    private var selection: TickerSelection {
        TickerSelection(openMarkets: prefs.openMarketsFirst ? refresher.openMarkets : [])
    }

    private var pinnedIndices: [TickerItem] {
        let rows = refresher.indexQuotes
        return selection.indices(prefs.tickerIndexIDs).map { index in
            if let quote = rows.first(where: { $0.id == index.id }) { return .index(quote) }
            return .missingIndex(index)
        }
    }

    private func configureSharing(enabled: Bool) {
        screenSharingMonitor?.stop()
        screenSharingMonitor = nil
        if enabled {
            let monitor = ScreenSharingMonitor()
            monitor.onChange = { [weak self] value in self?.updateTickerVisibility(autoSharing: value) }
            screenSharingMonitor = monitor
            monitor.start()
        }
        updateTickerVisibility(autoSharing: screenSharingMonitor?.isSharing == true)
    }

    @objc private func onClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        statusItem.menu = contextMenu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popoverController.isShown {
            popoverController.close()
        } else {
            lockPopoverLength()
            popoverController.show(relativeTo: button)
        }
    }

    /// 由全局快捷键调用。
    func toggleViaHotkey() {
        togglePopover()
    }

    /// 由全局快捷键 ⌘⌃M 调用,切换隐私模式。
    func togglePrivacyViaHotkey() {
        togglePrivacy()
    }

    @objc private func refresh() {
        refresher.refreshNow()
    }

    @objc private func showPopover() {
        guard let button = statusItem.button else { return }
        lockPopoverLength()
        popoverController.show(relativeTo: button)
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func checkForUpdates() {
        Updater.shared.checkForUpdates()
    }

    @objc private func togglePrivacy() {
        privacyHidden.toggle()
        try? settingsRepo.set(SettingsRepository.Keys.privacyManualHide, privacyHidden ? "1" : "0")
        buildContextMenu()
        updateTickerVisibility(autoSharing: screenSharingMonitor?.isSharing ?? false)
    }

    /// 综合手动 + 自动判断,决定 ticker 是显示还是显示为 "P •••" 占位。
    private func updateTickerVisibility(autoSharing: Bool) {
        let shouldHide = privacyHidden || autoSharing
        refresher.setPrivacy(shouldHide)
        NotificationService.shared.privacyHidden = shouldHide
        tickerView.privacyHidden = shouldHide
        updateIndexTooltip()
        refreshButtonImage()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

extension Notification.Name {
    static let privacyPreferenceChanged = Notification.Name("PanBar.privacyChanged")
}
