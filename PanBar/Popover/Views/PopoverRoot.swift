import SwiftUI

struct PopoverRoot: View {
    @EnvironmentObject var vm: PopoverViewModel
    @EnvironmentObject var refresher: QuoteRefresher
    @Environment(\.container) private var container

    /// 每 30 秒强制重算市场状态(开市/午休/休市切换);用 timer trigger 让 @State 变化触发重渲染
    @State private var statusTick: Date = Date()
    private let statusTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            if refresher.privacyHidden {
                Spacer()
                Label(L("privacy.hidden"), systemImage: "eye.slash")
                    .foregroundColor(.secondary)
                Spacer()
            } else {
                SummaryCards(snapshot: refresher.snapshot)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                tabs
                Divider()
                content
            }
            Divider()
            footer
        }
        .onReceive(statusTimer) { statusTick = $0 }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.7)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 28, height: 28)
                Text("P")
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(refresher.privacyHidden ? "PanBar" : (refresher.snapshot.portfolioName ?? "PanBar"))
                        .lineLimit(1)
                        .font(.system(size: 14, weight: .semibold))
                    if let updated = refresher.lastUpdated, isLive(updated) {
                        Text("Live")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.85))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                }
                marketStatusRow
            }
            Spacer()
            if !refresher.privacyHidden, let container {
                PortfolioSelector(container: container)
            }
            Button(action: openSettings) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help(L("menu.settings", comment: ""))
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    /// 三个市场的实时状态:绿点=开盘 / 黄=午休 / 灰=休市
    /// 末尾的 ? 图标:hover 出 tooltip 显示完整时段,点击跳设置 → 市场
    @ViewBuilder
    private var marketStatusRow: some View {
        if let clock = container?.clock {
            HStack(spacing: 8) {
                ForEach(Market.allCases, id: \.self) { market in
                    let status = clock.status(market, at: statusTick)
                    HStack(spacing: 3) {
                        Circle()
                            .fill(statusColor(status))
                            .frame(width: 5, height: 5)
                        Text(marketShortName(market))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.secondary)
                        Text(statusLabel(status))
                            .font(.system(size: 9))
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                }
                Button(action: openMarketSettings) {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help(marketHoursTooltip)
            }
        }
    }

    private var marketHoursTooltip: String {
        // 一行一个市场,SwiftUI tooltip 支持多行 \n
        return [
            L("market.hours.a", comment: ""),
            L("market.hours.hk", comment: ""),
            L("market.hours.us", comment: ""),
            "",
            L("market.tooltip.openSettings", comment: "")
        ].joined(separator: "\n")
    }

    private func openMarketSettings() {
        SettingsWindowController.preferredPane = .markets
        SettingsWindowController.shared.show()
    }

    private func marketShortName(_ m: Market) -> String {
        switch m {
        case .a: return "A"
        case .hk: return "HK"
        case .us: return "US"
        }
    }

    private func statusColor(_ s: MarketStatus) -> Color {
        switch s {
        case .open: return .green
        case .lunchBreak: return .yellow
        case .closed: return .secondary.opacity(0.5)
        }
    }

    private func statusLabel(_ s: MarketStatus) -> String {
        switch s {
        case .open:       return L("market.status.open", comment: "")
        case .lunchBreak: return L("market.status.lunch", comment: "")
        case .closed:     return L("market.status.closed", comment: "")
        }
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(PopoverViewModel.Tab.allCases) { tab in
                Button(action: { vm.currentTab = tab }) {
                    Text(tab.title)
                        .font(.system(size: 11, weight: vm.currentTab == tab ? .semibold : .regular))
                        .foregroundColor(vm.currentTab == tab ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(vm.currentTab == tab ? Color.primary.opacity(0.08) : .clear)
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        switch vm.currentTab {
        case .holdings:  HoldingsTab()
        case .watchlist: WatchlistTab()
        case .indices:   IndicesTab()
        case .alerts:    AlertsTab()
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(action: { refresher.refreshNow() }) {
                HStack(spacing: 5) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.55)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: footerIcon)
                            .foregroundColor(footerIconColor)
                    }
                    Text(footerStatus)
                        .foregroundColor(.secondary)
                }
                .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .disabled(isBusy)

            Spacer()
            Button(action: openGitHub) {
                Image("GitHubMark")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 14, height: 14)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("footer.github.tooltip", comment: ""))

            Button(action: openDonate) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.pink.opacity(0.85))
            }
            .buttonStyle(.plain)
            .help(L("footer.donate.tooltip", comment: ""))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func openGitHub() {
        NSWorkspace.shared.open(AppVersion.homepage)
    }

    private func openDonate() {
        let isChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        let urlString = isChinese
            ? "https://github.com/TNT-Likely/BeeCount/blob/main/docs/donate/README_ZH.md"
            : "https://github.com/TNT-Likely/BeeCount/blob/main/docs/donate/README_EN.md"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    private var isBusy: Bool {
        vm.currentTab == .indices ? refresher.isRefreshingIndices : refresher.isRefreshing
    }

    private func isLive(_ date: Date) -> Bool {
        guard !refresher.privacyHidden, !refresher.isOffline, !refresher.allClosed,
              vm.currentTab != .indices, !refresher.snapshot.isPartial, !refresher.snapshot.freshSymbols.isEmpty,
              !hasQuoteError, Date().timeIntervalSince(date) < 15 else { return false }
        return refresher.quotes.values.contains { $0.isRecent(at: Date()) }
    }

    private var footerStatus: String {
        if refresher.privacyHidden { return L("menu.refresh") }
        if vm.currentTab == .indices {
            if refresher.isOffline { return L("footer.offline") }
            if isBusy { return L("footer.refreshing") }
            let count = refresher.indexQuotes.filter { !$0.isCached }.count
            if count < IndexCatalog.all.count {
                return String(format: L("indices.retry"), count, IndexCatalog.all.count)
            }
            if let date = refresher.indexLastUpdated {
                return String(format: L("footer.updated"), Int(Date().timeIntervalSince(date)))
            }
            return L("menu.refresh")
        }
        if refresher.isOffline {
            return L("footer.offline", comment: "")
        }
        if refresher.storageError != nil { return L("store.failed") }
        let snap = refresher.snapshot
        if !snap.missingCurrencies.isEmpty {
            return L("data.fx") + " " + snap.missingCurrencies.map(\.rawValue).sorted().joined(separator: ", ")
        }
        if snap.staleFX { return L("data.fxStale") }
        if snap.isPartial {
            return String(format: L("data.partial"), snap.cachedSymbols.union(snap.delayedSymbols).count, snap.missingSymbols.count)
        }
        if hasQuoteError {
            return L("footer.quoteFailed", comment: "")
        }
        // 还没拿到任何 fresh 数据,但有磁盘 seed 进来的旧数据
        if refresher.snapshotIsFromCache {
            return L("footer.cached", comment: "")
        }
        if refresher.isRefreshing && refresher.lastUpdated == nil {
            return L("footer.refreshing", comment: "")
        }
        if let t = refresher.lastUpdated {
            let interval = Int(Date().timeIntervalSince(t))
            return String(format: L("footer.updated", comment: ""), interval)
        }
        return L("menu.refresh")
    }

    /// 文字统一用 .secondary 灰色保证两个模式下都清晰可读,状态用图标颜色区分:
    ///   - 离线:橙色 wifi.slash
    ///   - 行情失败:橙色感叹号
    ///   - cached:橙色 clock(让用户知道在看的不是最新值,但不刺眼)
    ///   - 正常:灰色刷新箭头
    private var footerIcon: String {
        if refresher.isOffline { return "wifi.slash" }
        if hasQuoteError { return "exclamationmark.triangle" }
        if refresher.snapshotIsFromCache { return "clock.arrow.circlepath" }
        return "arrow.clockwise"
    }

    private var footerIconColor: Color {
        if refresher.isOffline || hasQuoteError { return .orange }
        if refresher.snapshotIsFromCache { return .orange }
        return .secondary
    }

    private var hasQuoteError: Bool {
        if vm.currentTab == .indices {
            return refresher.indexQuotes.filter { !$0.isCached }.count < IndexCatalog.all.count
        }
        if refresher.storageError != nil || refresher.snapshot.isPartial { return true }
        if let err = refresher.lastError {
            return !err.isEmpty
        }
        return false
    }

    private func openSettings() {
        SettingsWindowController.shared.show()
    }
}
