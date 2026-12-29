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

    @State var showPrints = false
    @State var sample: IntradayTape? = nil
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
                Text(verbatim: quote.symbol.code + (quote.name == quote.symbol.code ? "" : " " + quote.name))
                    .lineLimit(1).font(.headline)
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
            Picker("", selection: $showPrints) {
                Text(L("live.depth")).tag(false)
                Text(L("prints.title")).tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if showPrints {
                IntradayTapePanel(quote: quote, now: now, live: live, sample: $sample)
            } else if let book = quote.depth {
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

private struct IntradayTapePanel: View {
    let quote: Quote
    let now: Date
    let live: Bool
    @Binding var sample: IntradayTape?
    @State private var task: Task<Void, Never>?
    @State private var error: String?
    @State private var retry: [ProviderID: Date] = [:]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L("prints.source")).font(.callout)
                ForEach([ProviderID.sina, .eastmoney], id: \.self) { source in
                    Button(source.displayName) { load(source) }
                        .disabled(!live || task != nil || now < (retry[source] ?? .distantPast))
                }
                if task != nil { ProgressView().controlSize(.small) }
            }
            Text(L("prints.hint")).foregroundColor(.secondary).font(.caption).fixedSize(
                horizontal: false, vertical: true)
            if !live {
                Text(L("prints.ready")).foregroundColor(.secondary)
            } else if let error {
                Text(verbatim: error).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let sample, sample.symbol == quote.symbol {
                Divider()
                HStack {
                    Text(verbatim: sample.source.displayName)
                    Spacer()
                    Text(L("prints.total") + "  " + String(sample.rows.count))
                }
                if !live || now.timeIntervalSince(sample.latest) > 90 {
                    Text(L("prints.stale")).foregroundColor(.orange)
                } else {
                    HStack {
                        Text(L("prints.time")).frame(width: 80, alignment: .leading)
                        Spacer()
                        Text(L("prints.price"))
                        if sample.source == .sina { Text(L("block.side")).frame(width: 46) }
                        Text(sample.source == .sina ? L("prints.shares") : L("prints.raw")).frame(
                            width: 88, alignment: .trailing)
                    }.foregroundColor(.secondary).font(.caption)
                    ForEach(0..<min(7, sample.rows.count), id: \.self) { idx in
                        let row = sample.rows[idx]
                        HStack {
                            Text(verbatim: row.time).frame(width: 80, alignment: .leading)
                            Spacer()
                            Text(verbatim: quote.currency.format(row.price))
                            if sample.source == .sina {
                                Text(row.label == .buy ? L("block.up") : (row.label == .sell ? L("block.down") : "—"))
                                    .frame(width: 46)
                            }
                            Text(verbatim: row.quantity.formatted()).frame(width: 88, alignment: .trailing)
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
        }.font(.callout)
            .onDisappear {
                task?.cancel()
                task = nil
            }
            .onChange(of: live) {
                if !$0 {
                    task?.cancel()
                    task = nil
                    sample = nil
                }
            }
    }

    private func load(_ source: ProviderID) {
        error = nil
        retry[source] = now.addingTimeInterval(5)
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil } }
            do {
                let tick = try await IntradayTape.fetch(source, quote: quote)
                guard !Task.isCancelled else { return }
                sample = tick
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? FeedIssue {
                case .limited:
                    self.error = L("prints.paused")
                    retry[source] = Date().addingTimeInterval(300)
                case .delayed: self.error = L("prints.range")
                default: self.error = (error as? FeedIssue ?? .network).localizedDescription
                }
            }
        }
    }
}
