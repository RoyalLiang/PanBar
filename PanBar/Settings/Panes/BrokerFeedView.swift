import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The selected URL and grant belong to this sheet. No bookmark or background
/// service survives closing, revocation, privacy mode or changing portfolios.
struct BrokerFeedView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    let broker: BrokerSimulation.Broker
    var practice: (BrokerSimulation) -> Void
    @State private var selected: URL?
    @State private var feed: BrokerFeed?
    @State private var problem: String?
    @State private var generation = UUID()
    @State private var busy = false

    init(broker: BrokerSimulation.Broker, preview: BrokerFeed? = nil, practice: @escaping (BrokerSimulation) -> Void) {
        self.broker = broker
        self.practice = practice
        _feed = State(initialValue: preview)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaneToolbar(broker.title + " · " + L("link.title")) {
                if feed != nil { Button(L("link.revoke")) { clear() } }
                Button(L("history.done")) { clear(); dismiss() }
            }
            Text(L("link.disclaimer")).font(.callout).foregroundColor(.secondary)
            if let problem { Text(problem).foregroundColor(.red) }
            if !refresher.privacyHidden {
                if let feed {
                    balance(feed)
                    details(feed)
                } else {
                    Button(L("link.select"), action: select).disabled(busy)
                    if busy { ProgressView() }
                    Text(L("link.instructions")).foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
        .padding(20).frame(width: 596, height: 510).panBarControls()
        .task(id: generation) { await poll(generation) }
        .onChange(of: refresher.privacyHidden) { if $0 { clear(); dismiss() } }
        .onChange(of: refresher.snapshot.portfolioID) { _ in clear(); dismiss() }
        .onDisappear { clear() }
    }

    @ViewBuilder private func balance(_ value: BrokerFeed) -> some View {
        let item = value.current
        HStack {
            Text(item.source.uppercased() + " · " + String(item.connection.uuidString.prefix(8))).font(.headline)
            Spacer()
            Text(BrokerTime.display(item.capturedAt)).monospacedDigit()
        }
        HStack {
            Text(L("paper.cash") + " " + Currency.cny.format(item.cash)).monospacedDigit()
            Spacer()
            Text(String(format: L("link.count"), item.positions.count, item.fills.count))
        }
        if value.authorized {
            AdaptiveActions {
                Label(L("link.on"), systemImage: "arrow.triangle.2.circlepath")
                Button(L("link.practice")) {
                    let copy = item.simulation
                    clear()
                    dismiss()
                    practice(copy)
                }
            }
        } else if problem == nil {
            Button(L("link.grant")) {
                do {
                    try feed?.authorize(at: Date())
                    generation = UUID()
                } catch { problem = error.localizedDescription }
            }.buttonStyle(.borderedProminent)
        }
    }

    private func details(_ value: BrokerFeed) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                if let check = value.result {
                    Text(check.matches ? L("link.match") : L("link.difference")).font(.headline)
                        .foregroundColor(check.matches ? .primary : .orange)
                    Text(String(format: L("link.delta"), check.added, check.missingFees))
                    LabeledContent(L("link.actual"), value: Currency.cny.format(check.cashMovement))
                    LabeledContent(L("link.expected"), value: Currency.cny.format(check.tradeMovement))
                    LabeledContent(L("link.residual"), value: Currency.cny.format(check.residual))
                    ForEach(check.differences.keys.sorted(), id: \.self) { code in
                        LabeledContent(L("link.shares") + " · " + code, value: String(check.differences[code] ?? 0))
                    }
                    Text(L("link.note")).font(.caption).foregroundColor(.secondary)
                } else {
                    Text(L("link.baseline")).font(.callout).foregroundColor(.secondary)
                }
                Divider()
                ForEach(value.current.positions.keys.sorted(), id: \.self) { code in
                    if let p = value.current.positions[code] {
                        LabeledContent(code, value: String(format: L("paper.position"), p.total, p.sellable))
                    }
                }
                Divider()
                ForEach(value.current.fills.values.sorted { $0.time > $1.time }, id: \.reference) { fill in
                    HStack {
                        Text(BrokerTime.display(fill.time, timeOnly: true))
                        Text(fill.code)
                        Text(fill.side == "buy" ? L("trade.buy") : L("trade.sell"))
                        Spacer()
                        Text("\(fill.shares) × ¥\(fill.price)")
                        Text(L("trade.fee") + " " + (fill.fee ?? "—"))
                    }.monospacedDigit()
                }
            }
        }
    }

    private func clear() {
        feed?.revoke()
        selected = nil
        feed = nil
        problem = nil
        busy = false
        generation = UUID()
    }

    private func select() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, !refresher.privacyHidden else { return }
        clear()
        selected = url
        busy = true
    }

    private func poll(_ token: UUID) async {
        guard let url = selected else { return }
        while !Task.isCancelled && !refresher.privacyHidden && generation == token {
            do {
                let selectedBroker = broker
                let previous = feed
                let update = try await Task.detached { () throws -> BrokerFeed in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard meta.isRegularFile == true, meta.isSymbolicLink != true else { throw BrokerFeed.Failure.format }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let data = try file.read(upToCount: CashImport.limit + 1) ?? Data()
                    if var next = previous {
                        try next.refresh(data, now: Date())
                        return next
                    }
                    let now = Date()
                    let preview = try BrokerFeed.Snapshot(data, broker: selectedBroker, now: now)
                    guard preview.isCurrent(at: now) else { throw BrokerFeed.Failure.stale }
                    return BrokerFeed(preview: preview)
                }.value
                guard !Task.isCancelled, generation == token, !refresher.privacyHidden else { return }
                feed = update
                busy = false
                guard update.authorized else { return }
                try await Task.sleep(nanoseconds: 10_000_000_000)
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                feed?.revoke()
                selected = nil
                busy = false
                problem = (error as? BrokerFeed.Failure)?.localizedDescription ?? L("link.invalid")
                return
            }
        }
    }
}

enum BrokerTime {
    // ISO-like local display for timestamps already validated by the importer.
    static func display(_ stamp: String, timeOnly: Bool = false) -> String {
        guard stamp.count == 14 else { return "—" }
        let clock = [stamp.dropFirst(8).prefix(2), stamp.dropFirst(10).prefix(2), stamp.suffix(2)]
            .joined(separator: ":")
        if timeOnly { return clock }
        let day = [stamp.prefix(4), stamp.dropFirst(4).prefix(2), stamp.dropFirst(6).prefix(2)]
            .joined(separator: "-")
        return day + " " + clock + " UTC+8"
    }
}
