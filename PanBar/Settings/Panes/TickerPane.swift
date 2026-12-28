import SwiftUI

struct TickerPane: View {
    @Environment(\.container) private var container

    var body: some View {
        if let container = container {
            TickerPaneContent(container: container, prefs: container.tickerPrefs)
        } else {
            Text(L("loading", comment: ""))
        }
    }
}

private struct TickerPaneContent: View {
    let container: DependencyContainer
    @ObservedObject var prefs: TickerPreferences

    @State private var holdings: [Holding] = []
    @State private var accounts: [UUID: String] = [:]
    @State private var watchlist: [WatchItem] = []

    var body: some View {
        Form {
            Section(header: Text(L("settings.ticker", comment: "")).font(.title3)) {
                Menu(L("ticker.presets")) {
                    Button(L("ticker.focus")) { prefs.apply(.focus) }
                    Button(L("ticker.overview")) { prefs.apply(.overview) }
                    Button(L("ticker.markets")) {
                        prefs.apply(.markets)
                        container.refresher.refreshIndices()
                    }
                }
                Text(L("ticker.presetsHint")).font(.caption).foregroundColor(.secondary)
                Toggle(L("ticker.openMarketsFirst"), isOn: $prefs.openMarketsFirst)
                Picker(L("ticker.displayMode", comment: ""), selection: $prefs.displayMode) {
                    ForEach(TickerDisplayMode.allCases.filter { $0 != .minimal }) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                Text(displayModeHint)
                    .font(.caption)
                    .foregroundColor(.secondary)

                if prefs.displayMode == .scroll {
                    Picker(L("settings.scrollSpeed", comment: ""), selection: $prefs.scrollSpeed) {
                        ForEach(ScrollSpeed.allCases) { s in
                            Text(s.displayName).tag(s)
                        }
                    }
                    Toggle(L("settings.pauseOnHover", comment: ""), isOn: $prefs.pauseOnHover)
                }
                if prefs.displayMode == .carousel {
                    Toggle(L("settings.pauseOnHover", comment: ""), isOn: $prefs.pauseOnHover)
                    Picker(L("ticker.carouselDwell", comment: ""), selection: $prefs.carouselDwell) {
                        Text(L("ticker.dwell.2s", comment: "")).tag(2)
                        Text(L("ticker.dwell.3s", comment: "")).tag(3)
                        Text(L("ticker.dwell.4s", comment: "")).tag(4)
                        Text(L("ticker.dwell.6s", comment: "")).tag(6)
                        Text(L("ticker.dwell.10s", comment: "")).tag(10)
                    }
                }
                if prefs.displayMode == .minimal {
                    Picker(L("ticker.minimalMetric", comment: ""), selection: $prefs.minimalMetric) {
                        ForEach(MinimalMetric.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                }
                Toggle(L("settings.pauseWhenClosed", comment: ""), isOn: $prefs.pauseWhenClosed)
                if prefs.displayMode == .scroll || prefs.displayMode == .carousel {
                    Stepper(value: $prefs.maxItems, in: 1...50) {
                        Text(String(format: L("settings.maxItems", comment: ""), prefs.maxItems))
                    }
                }
                if prefs.displayMode == .scroll {
                    Toggle(L("ticker.autoMenuBarWidth", comment: ""), isOn: $prefs.scrollAutoWidth)
                    if !prefs.scrollAutoWidth {
                        Stepper(value: $prefs.scrollMenuBarWidth, in: 160...720, step: 20) {
                            Text(String(format: L("ticker.menuBarWidth", comment: ""), prefs.scrollMenuBarWidth))
                        }
                    }
                }
                if prefs.displayMode == .carousel {
                    Toggle(L("ticker.autoMenuBarWidth", comment: ""), isOn: $prefs.carouselAutoWidth)
                    if !prefs.carouselAutoWidth {
                        Stepper(value: $prefs.carouselMenuBarWidth, in: 100...360, step: 20) {
                            Text(String(format: L("ticker.menuBarWidth", comment: ""), prefs.carouselMenuBarWidth))
                        }
                    }
                }
                if prefs.displayMode == .compact {
                    Toggle(L("ticker.autoMenuBarWidth", comment: ""), isOn: $prefs.compactAutoWidth)
                    if !prefs.compactAutoWidth {
                        Stepper(value: $prefs.compactMenuBarWidth, in: 60...360, step: 20) {
                            Text(String(format: L("ticker.menuBarWidth", comment: ""), prefs.compactMenuBarWidth))
                        }
                    }
                }
            }

            WidgetLayouts(prefs: prefs)

            Section(header: Text(L("ticker.contentSection", comment: "")).font(.headline)) {
                Toggle(L("ticker.showAppIcon", comment: ""), isOn: $prefs.showAppIcon)
                if showsQuoteContentControls {
                    Toggle(L("ticker.showQuoteCode", comment: ""), isOn: $prefs.showQuoteCode)
                    Toggle(L("ticker.showQuoteName", comment: ""), isOn: $prefs.showQuoteName)
                }
            }

            Section(header: Text(L("ticker.summarySection", comment: "")).font(.headline)) {
                ForEach(prefs.widgetOrder) { widget in
                    HStack {
                        Toggle(widget.title, isOn: Binding(get: { prefs.enabled(widget) },
                                                            set: { prefs.set(widget, enabled: $0) }))
                        Spacer()
                        Button { prefs.move(widget, by: -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(widget == prefs.widgetOrder.first).help(L("widget.up"))
                        Button { prefs.move(widget, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(widget == prefs.widgetOrder.last).help(L("widget.down"))
                    }
                }
                if prefs.displayMode == .scroll || prefs.displayMode == .carousel {
                    Toggle(L("widget.stocks"), isOn: $prefs.showStocks)
                }
                if prefs.displayMode == .compact || prefs.displayMode == .minimal {
                    Toggle(L("ticker.showDirectionArrow", comment: ""), isOn: $prefs.showDirectionArrow)
                }
                Text(L("ticker.summaryHint", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text(L("ticker.indicesSection", comment: "")).font(.headline)) {
                ForEach(IndexCatalog.all) { desc in
                    Toggle(isOn: Binding(
                        get: { prefs.tickerIndexIDs.contains(desc.id) },
                        set: { newValue in
                            var s = prefs.tickerIndexIDs
                            if newValue { s.insert(desc.id) } else { s.remove(desc.id) }
                            prefs.tickerIndexIDs = s
                            if newValue { container.refresher.refreshIndices() }
                        }
                    )) {
                        HStack {
                            Text(desc.displayName)
                            marketBadge(desc.market)
                        }
                    }
                }
                Text(L("ticker.indicesHint", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text(L("ticker.holdingsSection", comment: "")).font(.headline)) {
                if holdings.isEmpty {
                    Text(L("holdings.empty", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(holdings) { h in
                        Toggle(isOn: bindingFor(holding: h)) {
                            HStack {
                                Text(h.symbol.market == .us ? h.symbol.code.uppercased() : h.symbol.code)
                                    .monospacedDigit()
                                Text(h.name)
                                    .foregroundColor(.secondary)
                                if accounts.count > 1 { Text(accounts[h.account] ?? "").font(.caption) }
                                marketBadge(h.symbol.market)
                            }
                        }
                    }
                }
            }

            Section(header: Text(L("ticker.watchlistSection", comment: "")).font(.headline)) {
                if watchlist.isEmpty {
                    Text(L("watchlist.empty", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(watchlist) { w in
                        Toggle(isOn: bindingFor(watch: w)) {
                            HStack {
                                Text(w.symbol.market == .us ? w.symbol.code.uppercased() : w.symbol.code)
                                Text(w.name)
                                    .foregroundColor(.secondary)
                                marketBadge(w.symbol.market)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(20)
        .onAppear(perform: reload)
    }

    private var displayModeHint: String {
        switch prefs.displayMode {
        case .scroll:   return L("displayMode.scroll.hint", comment: "")
        case .scrollNoCode: return L("displayMode.scroll.hint", comment: "")
        case .carousel: return L("displayMode.carousel.hint", comment: "")
        case .compact:  return L("displayMode.compact.hint", comment: "")
        case .minimal:  return L("displayMode.minimal.hint", comment: "")
        }
    }

    private var showsQuoteContentControls: Bool {
        prefs.displayMode == .scroll || prefs.displayMode == .scrollNoCode || prefs.displayMode == .carousel
    }

    private func marketBadge(_ m: Market) -> some View {
        Text(m.displayName)
            .font(.system(size: 10))
            .foregroundColor(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private func reload() {
        do {
            accounts = Dictionary(uniqueKeysWithValues: try container.portfolios.accounts().map { ($0.id, $0.name) })
            holdings = try container.holdingsRepo.all()
            watchlist = try container.watchlistRepo.all()
        } catch { NSAlert(error: error).runModal() }
    }

    private func bindingFor(holding: Holding) -> Binding<Bool> {
        Binding(
            get: { holding.inTicker },
            set: { newValue in
                do {
                    try container.holdingsRepo.setInTicker(newValue, id: holding.id)
                    container.refresher.revalue()
                } catch { NSAlert(error: error).runModal() }
                reload()
            }
        )
    }

    private func bindingFor(watch: WatchItem) -> Binding<Bool> {
        Binding(
            get: { watch.inTicker },
            set: { newValue in
                do {
                    try container.watchlistRepo.setInTicker(newValue, id: watch.id)
                    container.refresher.revalue()
                } catch { NSAlert(error: error).runModal() }
                reload()
            }
        )
    }
}

private struct WidgetLayouts: View {
    @ObservedObject var prefs: TickerPreferences
    @State private var name = ""

    var body: some View {
        Section(L("widget.order")) {
            HStack {
                TextField(L("widget.name"), text: $name)
                Button(L("widget.save")) { prefs.saveLayout(name: name); name = "" }
                    .disabled(trimmed.isEmpty || prefs.layouts.contains { $0.name == trimmed })
            }
            ForEach(prefs.layouts) { layout in
                HStack {
                    Text(layout.name).lineLimit(1)
                    Spacer()
                    Button(L("widget.apply")) { prefs.applyLayout(layout) }
                    Button(role: .destructive) { prefs.removeLayout(layout) } label: { Image(systemName: "trash") }
                        .help(L("action.delete"))
                }
            }
        }
    }

    private var trimmed: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(36)) }
}
