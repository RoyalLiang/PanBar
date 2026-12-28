import SwiftUI

private enum ReviewItem: Identifiable {
    case alert(AlertEvent), activity(MarketActivity)
    var id: String {
        switch self {
        case .alert(let event): return event.id.uuidString
        case .activity(let event): return event.id
        }
    }
    var date: Date {
        switch self {
        case .alert(let event): return event.date
        case .activity(let event): return event.date
        }
    }
}

struct ActivityFeed: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var items: [ReviewItem] = []
    @State private var since: Date?
    @State private var onlyNew = false
    @State private var error: String?

    let scope: UUID?
    private var key: String { "activity.last." + (scope?.uuidString ?? "all") }
    private var filtered: [ReviewItem] {
        onlyNew ? items.filter { $0.date > (since ?? .distantPast) } : items
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                Toggle(L("activity.since"), isOn: $onlyNew).toggleStyle(.switch)
                Text(L("activity.note")).font(.caption).foregroundColor(.secondary)
                if let error { Text(error).foregroundColor(.red) }
                if filtered.isEmpty { Text(L("activity.empty")).foregroundColor(.secondary) }
                ForEach(filtered) { item in
                    Divider()
                    Text(item.date.formatted(date: .abbreviated, time: .standard))
                        .font(.caption2).foregroundColor(.secondary)
                    switch item {
                    case .alert(let event):
                        Label(L("activity.alert") + " · " + event.symbol.code, systemImage: "bell.fill")
                        Text(event.evidence?.reason ?? L("activity.unknown")).font(.caption)
                    case .activity(let event):
                        details(event)
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: refresher.activityRevision) {
            guard let repo = container?.portfolios else { return }
            do {
                let activity = try await repo.activities(for: scope)
                let alerts = try await repo.latestAlerts().filter {
                    $0.evidence?.portfolioID == nil || $0.evidence?.portfolioID == scope
                }
                try Task.checkCancellation()
                if since == nil {
                    since = (UserDefaults.standard.object(forKey: key) as? Date) ?? .distantPast
                }
                items = (activity.map(ReviewItem.activity) + alerts.map(ReviewItem.alert)).sorted { $0.date > $1.date }
                self.error = nil
                if let newest = items.first?.date { UserDefaults.standard.set(newest, forKey: key) }
            } catch is CancellationError { return }
            catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func details(_ event: MarketActivity) -> some View {
        switch event.kind {
        case .move:
            if let symbol = event.symbol, let start = event.previous, let end = event.price,
               let delta = event.movePercent {
                Label(symbol.code + "  " + String(format: "%+.2f%%", delta), systemImage: "waveform.path.ecg")
                let currency = symbol.market.defaultCurrency
                let feed: String = event.source?.displayName ?? symbol.market.displayName
                let movement: String = "\(currency.format(start)) → \(currency.format(end)) · \(feed)"
                Text(verbatim: movement).font(.caption)
            }
        case .close:
            if let market = event.market, let amount = event.price {
                Label(L("activity.close") + " · " + market.displayName, systemImage: "sunset")
                let session: String = event.session ?? ""
                let profit: String = market.defaultCurrency.format(amount)
                let recap: String = "\(session) · \(L("day.earnings")) \(profit)"
                Text(verbatim: recap).monospacedDigit()
            }
        case .gap:
            Label(L("activity.gap"), systemImage: "pause.circle")
            if let from = event.from {
                Text(from.formatted() + " → " + event.date.formatted()).font(.caption)
            }
        }
    }
}
