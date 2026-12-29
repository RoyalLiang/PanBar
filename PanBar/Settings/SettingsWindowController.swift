import AppKit
import SwiftUI

/// 设置窗口的导航状态。用 ObservableObject 而不是 @State,是为了让 popover
/// 后续多次发起「跳到某 pane」请求时,已存在的窗口能正确切过去 —— @State 初值
/// 只算一次,旧 bug 就是这个。
@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var selectedPane: SettingsRootView.Pane = .general
    @Published var researchTarget: SymbolID?
    @Published var openPlans = false
    @Published var assistantTab = 0
    @Published var noteSeed: DecisionNote?
    @Published var reviewSelection = ReviewSelection()
    @Published var analysisTopic: InsightTopic = .profit
    @Published var pendingAction: SettingsWindowController.PendingAction?
}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    let navigation = SettingsNavigation()
    private var window: NSWindow?

    /// 由 popover 触发的"快速添加 / 编辑":打开设置 + 自动跳到目标 pane + 自动弹对应 sheet。
    /// PortfolioPane / WatchlistPane / AlertsPane 启动时会读这个标记并消费。
    enum PendingAction: Equatable {
        case addHolding
        case addWatch
        case addAlert
        case editHolding(UUID)
    }

    /// 兼容旧 API:目标 pane 想用静态属性时仍可写,但 navigation.selectedPane 是真相源。
    static var preferredPane: SettingsRootView.Pane? {
        get { nil }
        set {
            if let pane = newValue {
                shared.navigation.selectedPane = pane
            }
        }
    }

    /// 兼容旧 API:Pane 启动时读 pendingAction 并清空。
    static var pendingAction: PendingAction? {
        get { shared.navigation.pendingAction }
        set { shared.navigation.pendingAction = newValue }
    }

    private init() {}

    func show(initialAction: PendingAction? = nil) {
        navigation.pendingAction = initialAction
        if let initialAction = initialAction {
            navigation.selectedPane = pane(for: initialAction)
        }
        showWindow()
    }

    func show() {
        showWindow()
    }

    func show(pane: SettingsRootView.Pane) {
        navigation.selectedPane = pane
        showWindow()
    }

    private func pane(for action: PendingAction) -> SettingsRootView.Pane {
        switch action {
        case .addHolding, .editHolding: return .portfolio
        case .addWatch:                 return .watchlist
        case .addAlert:                 return .alerts
        }
    }

    private func showWindow() {
        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let container = DependencyContainer.shared else { return }
        let view = SettingsRootView()
            .environmentObject(container.refresher)
            .environmentObject(navigation)
            .environment(\.container, container)
            .frame(minWidth: 600, minHeight: 480)

        let hosting = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: hosting)
        w.identifier = NSUserInterfaceItemIdentifier("PanBar.Settings")
        w.title = L("settings.title", comment: "")
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 720, height: 640))
        w.contentMinSize = NSSize(width: 600, height: 480)
        w.center()
        w.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }
}

private struct ContainerKey: EnvironmentKey {
    static let defaultValue: DependencyContainer? = nil
}

extension EnvironmentValues {
    var container: DependencyContainer? {
        get { self[ContainerKey.self] }
        set { self[ContainerKey.self] = newValue }
    }
}

struct SettingsRootView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, ticker, assistant, portfolio, accounts, assets, performance, risk, notes, research, analysis, watchlist, alerts, dataSources, fx, markets, sync, about
        #if DEBUG
        case debug
        #endif

        var id: String { rawValue }
        var title: String {
            switch self {
            case .assistant:   return L("watch.title")
            case .general:     return L("settings.general", comment: "")
            case .ticker:      return L("settings.ticker", comment: "")
            case .research:    return L("lab.title")
            case .analysis:    return L("ai.title")
            case .sync:        return L("sync.title")
            case .notes:       return L("notes.title")
            case .risk:        return L("risk.title")
            case .performance: return L("performance.title")
            case .assets:      return L("assets.title")
            case .accounts:    return L("portfolio.accounts")
            case .portfolio:   return L("settings.portfolio", comment: "")
            case .watchlist:   return L("settings.watchlist", comment: "")
            case .alerts:      return L("settings.alerts", comment: "")
            case .dataSources: return L("settings.dataSources", comment: "")
            case .fx:          return L("settings.fx", comment: "")
            case .markets:     return L("settings.markets", comment: "")
            case .about:       return L("settings.about", comment: "")
            #if DEBUG
            case .debug:       return "Debug"
            #endif
            }
        }
        var icon: String {
            switch self {
            case .assistant:   return "waveform.path.ecg"
            case .general:     return "gear"
            case .ticker:      return "text.line.first.and.arrowtriangle.forward"
            case .research:    return "chart.xyaxis.line"
            case .analysis:    return "sparkles"
            case .sync:        return "arrow.triangle.2.circlepath"
            case .notes:       return "note.text"
            case .risk:        return "shield.lefthalf.filled"
            case .performance: return "chart.line.uptrend.xyaxis"
            case .assets:      return "chart.pie"
            case .accounts:    return "folder"
            case .portfolio:   return "briefcase"
            case .watchlist:   return "star"
            case .alerts:      return "bell"
            case .dataSources: return "antenna.radiowaves.left.and.right"
            case .fx:          return "dollarsign.arrow.circlepath"
            case .markets:     return "clock"
            case .about:       return "info.circle"
            #if DEBUG
            case .debug:       return "ladybug"
            #endif
            }
        }
    }

    @EnvironmentObject private var navigation: SettingsNavigation
    @EnvironmentObject private var refresher: QuoteRefresher

    var body: some View {
        HSplitView {
            ScrollViewReader { reader in
                List(Pane.allCases, selection: $navigation.selectedPane) { pane in
                    HStack(spacing: 8) {
                        Image(systemName: pane.icon)
                            .foregroundStyle(navigation.selectedPane == pane ? Color.accentColor : Color.secondary)
                            .frame(width: 19).accessibilityHidden(true)
                        Text(pane.title).lineLimit(1)
                    }
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .listRowSeparator(.hidden)
                    .tag(pane)
                    .id(pane)
                    .help(pane.title)
                }
                .listStyle(.inset)
                .environment(\.defaultMinListRowHeight, 30)
                .scrollContentBackground(.hidden)
                .background(Color(nsColor: .windowBackgroundColor))
                .onAppear { reader.scrollTo(navigation.selectedPane) }
                .onChange(of: navigation.selectedPane) { reader.scrollTo($0) }
            }
            .frame(minWidth: 156, idealWidth: 174, maxWidth: 200)
            VStack(spacing: 0) {
                if refresher.privacyHidden && privatePanes.contains(navigation.selectedPane) {
                    Label(L("privacy.hidden"), systemImage: "eye.slash")
                } else {
                    paneContent
                        .panBarControls()
                        .frame(maxWidth: PaneMetrics.maxWidth, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: refresher.privacyHidden) { if $0 { navigation.noteSeed = nil } }
    }

    private let privatePanes: Set<Pane> = [
        .assistant, .accounts, .assets, .research, .analysis, .notes, .sync, .risk,
        .performance, .portfolio, .watchlist, .alerts, .ticker, .dataSources,
    ]

    @ViewBuilder
    private var paneContent: some View {
        switch navigation.selectedPane {
        case .assistant:   WatchDesk(assistant: refresher.watchAssistant, tab: navigation.assistantTab)
                .onAppear { navigation.assistantTab = 0 }
        case .general:     GeneralPane()
        case .ticker:      TickerPane()
        case .portfolio:   PortfolioPane()
        case .accounts:    AccountsPane()
        case .assets:      AssetsPane().id((refresher.snapshot.portfolioID?.uuidString ?? "all") + refresher.snapshot.baseCurrency.rawValue)
        case .notes:       NotesPane().id(refresher.snapshot.portfolioID)
        case .risk:        RiskPane().id(refresher.snapshot.portfolioID)
        case .research:    ResearchPane().id(refresher.snapshot.portfolioID)
        case .performance: PerformancePane()
        case .analysis:    AnalysisPane()
        case .sync:        SyncPane()
        case .watchlist:   WatchlistPane()
        case .alerts:      AlertsPane()
        case .dataSources: DataSourcesPane()
        case .fx:          FXPane()
        case .markets:     MarketsPane()
        case .about:       AboutPane()
        #if DEBUG
        case .debug:       DebugPane()
        #endif
        }
    }
}
