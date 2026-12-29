import SwiftUI

struct DataSourcesPane: View {
    @Environment(\.container) private var container

    var body: some View {
        if let prefs = container?.dataSourcePrefs {
            DataSourcesPaneContent(prefs: prefs, provider: container?.orchestrator)
        } else {
            Text(L("loading", comment: ""))
        }
    }
}

private struct DataSourcesPaneContent: View {
    @ObservedObject var prefs: DataSourcePreferences
    let provider: ProviderOrchestrator?
    @State private var health: [Market: [ProviderID: ProviderHealth]] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("settings.dataSources", comment: ""))
                    .font(.headline)
                    .padding(.bottom, 4)

                ForEach(Market.allCases, id: \.self) { market in
                    MarketProvidersSection(prefs: prefs, market: market, health: health[market] ?? [:])
                }

                Text(L("provider.healthHint")).font(.caption).foregroundColor(.secondary)
                Divider().padding(.vertical, 8)

                FinnhubKeySection(prefs: prefs)
            }
            .padding(PaneMetrics.inset)
        }
        .task {
            guard let provider else { return }
            while !Task.isCancelled {
                health = await provider.health
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

private struct MarketProvidersSection: View {
    @ObservedObject var prefs: DataSourcePreferences
    let market: Market
    let health: [ProviderID: ProviderHealth]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(market.displayName)
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(currentOrder, id: \.self) { pid in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pid.displayName)
                                .foregroundColor(enabledFor(pid) ? .primary : .secondary)
                            if let result = health[pid], enabledFor(pid) {
                                status(result)
                            }
                        }
                        Spacer(minLength: 8)
                        Toggle(pid.displayName, isOn: enabledBinding(pid))
                            .labelsHidden().fixedSize()
                        Button { moveUp(pid) } label: {
                            Image(systemName: "arrow.up")
                        }
                        .buttonStyle(.borderless)
                        .disabled(isFirst(pid)).help(L("widget.up"))
                        .accessibilityLabel(Text(pid.displayName + " " + L("widget.up")))
                        Button { moveDown(pid) } label: {
                            Image(systemName: "arrow.down")
                        }
                        .buttonStyle(.borderless)
                        .disabled(isLast(pid)).help(L("widget.down"))
                        .accessibilityLabel(Text(pid.displayName + " " + L("widget.down")))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.04))
                    if pid != currentOrder.last { Divider().opacity(0.4) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func status(_ result: ProviderHealth) -> some View {
        var warnings = [String]()
        if result.rejected > 0 { warnings.append(L("guard.rejected") + " " + String(result.rejected)) }
        if result.delayed > 0 { warnings.append(L("live.delay") + " " + String(result.delayed)) }
        if let retry = result.retryAfter, retry > Date() { warnings.append(L("provider.cooldown")) }
        return VStack(alignment: .leading, spacing: 2) {
            Text(String(format: L("provider.result"), result.received, result.requested, result.elapsedMS))
                .monospacedDigit().foregroundColor(.secondary)
                .help(result.oldestTimestamp.map {
                    L("live.oldest") + " " + $0.formatted(date: .abbreviated, time: .standard)
                } ?? "—")
            if !warnings.isEmpty {
                Text(verbatim: warnings.joined(separator: " · ")).foregroundColor(.orange).help(L("guard.help"))
            }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true)
    }

    private var currentOrder: [ProviderID] {
        prefs.preferences[market]?.order ?? ProviderPreference.defaults[market]?.order ?? ProviderID.allCases
    }

    private func enabledFor(_ pid: ProviderID) -> Bool {
        prefs.preferences[market]?.enabled[pid] ?? false
    }

    private func enabledBinding(_ pid: ProviderID) -> Binding<Bool> {
        Binding(
            get: { enabledFor(pid) },
            set: { newValue in
                var pref = prefs.preferences[market] ?? ProviderPreference.defaults[market]!
                pref.enabled[pid] = newValue
                update(pref: pref)
            }
        )
    }

    private func isFirst(_ pid: ProviderID) -> Bool { currentOrder.first == pid }
    private func isLast(_ pid: ProviderID) -> Bool { currentOrder.last == pid }

    private func moveUp(_ pid: ProviderID) {
        var pref = prefs.preferences[market] ?? ProviderPreference.defaults[market]!
        guard let idx = pref.order.firstIndex(of: pid), idx > 0 else { return }
        pref.order.swapAt(idx, idx - 1)
        update(pref: pref)
    }

    private func moveDown(_ pid: ProviderID) {
        var pref = prefs.preferences[market] ?? ProviderPreference.defaults[market]!
        guard let idx = pref.order.firstIndex(of: pid), idx < pref.order.count - 1 else { return }
        pref.order.swapAt(idx, idx + 1)
        update(pref: pref)
    }

    private func update(pref: ProviderPreference) {
        var all = prefs.preferences
        all[market] = pref
        prefs.updatePreferences(all)
    }
}

private struct FinnhubKeySection: View {
    @ObservedObject var prefs: DataSourcePreferences
    @State private var draft = ""
    @State private var revealed: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Finnhub")
                .font(.headline)
            Text(L("dataSource.finnhub.help", comment: ""))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            HStack {
                if revealed {
                    TextField(L("dataSource.finnhub.keyPlaceholder", comment: ""), text: $draft)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField(L("dataSource.finnhub.keyPlaceholder", comment: ""), text: $draft)
                        .textFieldStyle(.roundedBorder)
                }
                Button(action: { revealed.toggle() }) {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                Button(L("action.save")) { prefs.setKey(draft) }
                    .disabled(draft == prefs.finnhubKey && !prefs.credentialError)
                Link(L("dataSource.finnhub.signup", comment: ""), destination: URL(string: "https://finnhub.io/dashboard")!)
                    .font(.system(size: 11))
            }
            if prefs.credentialError { Text(L("dataSource.keyError")).foregroundColor(.red) }
        }
        .onAppear { draft = prefs.finnhubKey }
    }
}
