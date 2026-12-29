import SwiftUI

struct QuoteDepthButton: View {
    let symbol: SymbolID
    let scheme: TickerColorScheme
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var showing = false

    var body: some View {
        if symbol.mainlandStock && !refresher.privacyHidden {
            Button {
                showing.toggle()
            } label: {
                Image(systemName: "chart.bar.xaxis").foregroundColor(.accentColor)
                    .frame(width: 20, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("live.depth"))
            .accessibilityLabel(Text(L("live.depth") + " " + symbol.code))
            .popover(isPresented: $showing) {
                if !refresher.privacyHidden, let quote = refresher.quotes[symbol] {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        QuoteDepthView(
                            quote: quote, scheme: scheme, now: tick.date,
                            estimated: refresher.snapshot.estimated(symbol) || refresher.isOffline,
                            open: refresher.openMarkets.contains(.a))
                    }
                }
            }
        }
    }
}

struct QuoteDepthView: View {
    let quote: Quote
    let scheme: TickerColorScheme
    let now: Date
    let estimated: Bool
    let open: Bool

    private var live: Bool { !estimated && open && quote.isRecent(at: now) }
    private var stamp: String {
        guard quote.timestamp > Quote.unknownTime else { return "—" }
        var clock = Date.FormatStyle().month(.twoDigits).day(.twoDigits).hour().minute().second()
        clock.timeZone = Market.a.timeZone
        return quote.timestamp.formatted(clock) + " UTC+8"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(verbatim: quote.symbol.code + (quote.name == quote.symbol.code ? "" : " " + quote.name)).lineLimit(1).font(.headline)
                Spacer()
                Text(verbatim: quote.currency.format(quote.price)).bold()
            }
            HStack {
                Text(verbatim: quote.source?.displayName ?? "—")
                Text(verbatim: stamp)
                Spacer()
                if live {
                    Text(verbatim: "\(max(0, Int(now.timeIntervalSince(quote.timestamp))))s").foregroundColor(
                        .secondary)
                } else if estimated || open {
                    Text(L("data.estimated")).foregroundColor(.orange)
                } else {
                    Text(L("live.closed")).foregroundColor(.secondary)
                }
            }.font(.caption)
            Divider()
            if let book = quote.depth {
                let maxSize = (book.bids + book.asks).map(\.size).max() ?? 1
                HStack {
                    Text(L("live.depth")).fontWeight(.medium)
                    Spacer()
                    Text(book.unit == .lots ? L("live.lots") : L("live.shares")).foregroundColor(.secondary)
                }
                levels(book.asks, maximum: maxSize, buy: false)
                HStack {
                    Text(L("live.spread"))
                    Text(verbatim: book.spread.map { quote.currency.format($0) } ?? "—")
                    Spacer()
                    Text(L("live.imbalance"))
                    Text(verbatim: book.imbalance.map { String(format: "%+.1f%%", $0 * 100) } ?? "—")
                }.font(.callout).padding(.vertical, 4)
                levels(book.bids, maximum: maxSize, buy: true)
                Text(L("live.disclaimer")).font(.caption).foregroundColor(.secondary)
            } else {
                Text(L("live.noDepth")).font(.callout).foregroundColor(.secondary)
            }
        }
        .monospacedDigit().padding(14).frame(width: 338).fixedSize(horizontal: false, vertical: true)
    }

    private func levels(_ levels: [MainlandDepth.Level], maximum: Decimal, buy: Bool) -> some View {
        let color = buy ? SemanticColors.up(scheme: scheme) : SemanticColors.down(scheme: scheme)
        return VStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { row in
                let index = buy ? row : 4 - row
                let level = levels[safe: index]
                let fraction = CGFloat(NSDecimalNumber(decimal: (level?.size ?? 0) / max(1, maximum)).doubleValue)
                HStack {
                    Text(verbatim: (buy ? L("live.bid") : L("live.ask")) + " \(index + 1)")
                        .foregroundColor(color).frame(width: 45, alignment: .leading)
                    Text(verbatim: level.map { quote.currency.format($0.price) } ?? "—")
                        .frame(width: 84, alignment: .trailing)
                    Text(verbatim: level.map { $0.size.formatted() } ?? "—")
                        .padding(.trailing, 5).frame(maxWidth: .infinity, alignment: .trailing)
                        .background(
                            GeometryReader { geometry in
                                RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.15))
                                    .frame(width: geometry.size.width * fraction)
                            })
                }.font(.callout).accessibilityElement(children: .combine)
            }
        }
    }
}
