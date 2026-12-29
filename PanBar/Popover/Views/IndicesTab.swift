import SwiftUI

struct IndicesTab: View {
    @EnvironmentObject var refresher: QuoteRefresher
    @EnvironmentObject var prefs: TickerPreferences
    @EnvironmentObject var vm: PopoverViewModel

    var body: some View {
        let rows = Dictionary(refresher.indexQuotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(IndexCatalog.all) { index in
                    let quote = rows[index.id]
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(index.displayName).font(.system(size: 13, weight: .semibold))
                            HStack(spacing: 6) {
                                Text(index.market.displayName)
                                if let quote {
                                    if quote.isCached { Text(L("data.cached")).foregroundColor(.orange) }
                                    if let source = quote.source { Text(source.displayName) }
                                    if !quote.isCached && quote.delayed(at: Date(), mainlandOpen: refresher.openMarkets.contains(.a)) {
                                        Text(L("live.delay")).foregroundColor(.orange)
                                    }
                                    let time = quote.quotedAt ?? quote.fetchedAt
                                    if Calendar.current.isDateInToday(time) {
                                        Text(time.formatted(date: .omitted, time: .standard)).monospacedDigit()
                                    } else {
                                        Text(time, style: .date)
                                    }
                                }
                            }
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        }
                        Spacer()
                        if let quote {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(quote.price.formatted(.number.precision(.fractionLength(2))))
                                    .font(.system(size: 13, weight: .semibold))
                                Text(String(format: "%+.2f   %+.2f%%", NSDecimalNumber(decimal: quote.change).doubleValue, quote.changePct * 100))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(quote.change == 0 ? .secondary :
                                        (quote.change > 0 ? SemanticColors.up(scheme: prefs.colorScheme) : SemanticColors.down(scheme: prefs.colorScheme)))
                            }
                            .monospacedDigit()
                        } else {
                            Text(refresher.isRefreshingIndices ? L("loading") : L("data.unavailable"))
                                .foregroundColor(.secondary).font(.caption)
                        }
                        Button {
                            if prefs.tickerIndexIDs.contains(index.id) { prefs.tickerIndexIDs.remove(index.id) }
                            else {
                                prefs.tickerIndexIDs.insert(index.id)
                                if quote?.isCached != false { refresher.refreshIndices() }
                            }
                        } label: {
                            Image(systemName: prefs.tickerIndexIDs.contains(index.id) ? "pin.fill" : "pin")
                        }
                        .buttonStyle(.plain).help(L("indices.pin"))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .contextMenu { Button(L("action.openInBrowser")) { openInBrowser(index) } }
                    .onTapGesture(count: 2) { openInBrowser(index) }
                    Divider().opacity(0.4)
                }
            }
        }
        .frame(maxHeight: 320)
        .accessibilityIdentifier("indices.list")
        .onAppear {
            if Date().timeIntervalSince(refresher.indexLastUpdated ?? .distantPast) > 15 {
                refresher.refreshIndices()
            }
        }
    }

    private func openInBrowser(_ index: IndexDescriptor) {
        let template = vm.settingsRepo.string(BrowserURLBuilder.templateKey) ?? BrowserURLBuilder.Template.xueqiu.rawValue
        if let url = BrowserURLBuilder.url(template: template, index: index) { NSWorkspace.shared.open(url) }
    }
}
