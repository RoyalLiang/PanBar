import SwiftUI

struct CloseHistorySheet: View {
    let scope: UUID?
    let selection: ReviewSelection
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var end = Date()
    @State private var gapsOnly = false
    @State private var history: CloseHistory?
    @State private var editing: CloseHistory.Row?
    @State private var errorText: String?

    private var through: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = selection.market.timeZone
        let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: end)) ?? end
        return min(Date(), next.addingTimeInterval(-1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("history.title")).font(.title2.bold())
                Spacer()
                Button(L("history.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text((refresher.snapshot.portfolioName ?? L("portfolio.all")) + " · " +
                 selection.market.displayName + " · " + selection.benchmark).font(.subheadline)
            HStack {
                DatePicker(L("history.through"), selection: $end, in: ...Date(), displayedComponents: .date)
                    .environment(\.timeZone, selection.market.timeZone)
                Spacer()
                Toggle(L("history.only"), isOn: $gapsOnly).toggleStyle(.checkbox)
            }
            if let errorText { Text(errorText).foregroundColor(.red) }
            if let history {
                Text(String(format: L("history.count"), history.expected, history.missing, history.missingIndices))
                    .font(.headline)
                if history.rows.contains(where: { !$0.day.verified }) {
                    Label(L("history.unknown"), systemImage: "calendar.badge.exclamationmark")
                        .font(.caption).foregroundColor(.orange)
                }
                List(history.rows.filter { !gapsOnly || $0.needsReview }) { row in
                    line(row)
                }
            } else if errorText == nil { ProgressView() }
            Text(L("history.hint")).font(.caption).foregroundColor(.secondary)
        }
        .padding(20).frame(width: 610, height: 565)
        .task(id: end) { await load() }
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
        .onChange(of: refresher.snapshot.portfolioID) { _ in dismiss() }
        .sheet(item: $editing) { row in
            CloseEditor(scope: scope, selection: selection, row: row) {
                editing = nil
                refresher.historyChanged()
                Task { await load() }
            }
        }
    }

    private func line(_ row: CloseHistory.Row) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.id).monospacedDigit()
                if row.day.kind == .early { Text(L("history.early")).font(.caption) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.status).font(.callout).foregroundColor(row.needsReview ? .orange : .secondary)
                let reasons = (row.check?.reasons ?? []).map(\.message).filter { $0 != row.status }
                if !reasons.isEmpty {
                    Text(reasons.joined(separator: " · "))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Spacer()
            if let record = row.record {
                Text(record.rate.formatted(.percent.precision(.fractionLength(2)))).monospacedDigit()
            }
            if row.day.trades {
                Button(row.record == nil ? L("history.fill") : L("history.inspect")) { editing = row }
                    .buttonStyle(.bordered)
            }
        }.padding(.vertical, 3)
    }

    private func load() async {
        guard let container, !refresher.privacyHidden else { return }
        let until = through
        let days = container.clock.completedDays(selection.market, through: until, count: 31)
        history = nil
        errorText = nil
        do {
            let rows = try await container.portfolios.recentSessions(scope: scope, markets: [selection.market],
                                                                     through: until, limit: 31)
            let checks = try await container.portfolios.closeChecks(scope: scope, market: selection.market, days: days)
            guard !Task.isCancelled, !refresher.privacyHidden else { return }
            history = CloseHistory(days: days, scope: scope, selection: selection, sessions: rows, checks: checks)
        } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }
}

private struct CloseEditor: View {
    let scope: UUID?
    let selection: ReviewSelection
    let row: CloseHistory.Row
    let saved: () -> Void
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var profit = ""
    @State private var capital = ""
    @State private var index = ""
    @State private var errorText: String?
    @State private var pending: CloseCorrection?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.id + " · " + selection.market.displayName + " · " + selection.market.defaultCurrency.rawValue)
                .font(.headline)
            Text(L("history.guidance")).font(.caption).foregroundColor(.secondary)
            Form {
                TextField(L("day.earnings"), text: $profit)
                TextField(L("history.capital"), text: $capital)
                TextField(selection.benchmark + " " + L("history.rate"), text: $index)
            }
            if let savedIndex = row.record?.benchmarks[selection.benchmark] {
                LabeledContent(selection.benchmark, value: savedIndex.formatted(.percent.precision(.fractionLength(4))))
                    .font(.caption).foregroundColor(.secondary)
            }
            if let check = row.check {
                Text(check.observed.formatted() + " · " + row.status).font(.caption)
            }
            if let revisions = row.record?.revisions {
                DisclosureGroup(L("history.revisions")) {
                    ScrollView {
                        ForEach(revisions.indices.reversed(), id: \.self) { i in
                            let change = revisions[i]
                            let prior = change.priorProfit.map { String(describing: $0) } ?? "—"
                            let base = change.priorCapital.map { String(describing: $0) } ?? "—"
                            let ref = change.priorBenchmarks?[selection.benchmark]?.formatted(.percent) ?? "—"
                            Text(verbatim: change.changedAt.formatted() + " · " + prior + " / " + base + " · " + ref)
                                .font(.caption)
                        }
                    }.frame(maxHeight: 105)
                }
            }
            if let errorText { Text(errorText).foregroundColor(.red).font(.caption) }
            if let pending {
                Text(L("history.preview") + "  " + pending.replacement.rate.formatted(.percent.precision(.fractionLength(2))))
                    .font(.headline)
            }
            HStack {
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let pending {
                    Button(L("history.confirm")) { commit(pending) }.buttonStyle(.borderedProminent)
                } else {
                    Button(L("history.previewButton")) { preview() }
                }
            }
        }
        .padding(22).frame(width: 460).disabled(saving)
        .onAppear {
            if let current = row.record {
                profit = String(describing: current.profit)
                capital = String(describing: current.capital)
            }
        }
        .onChange(of: profit) { _ in pending = nil }
        .onChange(of: capital) { _ in pending = nil }
        .onChange(of: index) { _ in pending = nil }
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
    }

    private func preview() {
        guard let container else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = selection.market.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: row.id) else { return }
        do {
            pending = try CloseCorrection(scope: scope, selection: selection, date: date, now: Date(), clock: container.clock,
                                          profit: profit, capital: capital, benchmarkPercent: index, expected: row.record)
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    private func commit(_ change: CloseCorrection) {
        guard !saving, let container, !refresher.privacyHidden, refresher.snapshot.portfolioID == scope else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await container.portfolios.correctClose(change)
                saved()
            } catch { errorText = error.localizedDescription; pending = nil }
        }
    }
}
