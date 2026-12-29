import SwiftUI
import UserNotifications

struct WatchDesk: View {
    @ObservedObject var assistant: WatchAssistant
    @ObservedObject private var notifications = NotificationService.shared
    @EnvironmentObject private var navigation: SettingsNavigation
    @EnvironmentObject private var refresher: QuoteRefresher
    @Environment(\.container) private var container
    @State private var draft: WatchSettings
    @State private var tab: Int
    @State private var message: String?
    @State private var query = ""
    @State private var desk = false

    @MainActor init(assistant: WatchAssistant, tab: Int = 0, initial: WatchSettings? = nil) {
        self.assistant = assistant
        _tab = State(initialValue: tab)
        _draft = State(initialValue: initial ?? assistant.settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let container { PortfolioSelector(container: container) }
                Spacer()
                Button {
                    navigation.openPlans = true
                    navigation.selectedPane = .research
                } label: {
                    Label(L("agent.title"), systemImage: "calendar.badge.plus")
                }
                Button {
                    notifications.sendTest()
                } label: {
                    Image(systemName: "bell.badge")
                }
                .help(L("alerts.testNotification")).accessibilityLabel(Text(L("alerts.testNotification")))
            }.padding(.horizontal, PaneMetrics.inset).padding(.top, 16)
            Picker(L("watch.title"), selection: $tab) {
                Text(L("watch.brief")).tag(0)
                Text(L("watch.schedule")).tag(1)
                Text(L("watch.monitor")).tag(2)
                Text(L("auto.title")).tag(3)
            }.adaptiveSegments().labelsHidden().padding(.horizontal, PaneMetrics.inset).padding(.vertical, 12)
            Divider()
            Form {
                if notifications.authorizationStatus == .denied {
                    Section {
                        Text(L("alerts.permission.denied.title")).foregroundColor(.orange)
                        Button(L("notification.openSettings")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                switch tab {
                case 1: schedule
                case 2: monitor
                case 3:
                    RemoteAgentPane(assistant: assistant).id(refresher.snapshot.portfolioID)
                default: dashboard
                }
            }.formStyle(.grouped)
            if tab == 1 || tab == 2 || draft != assistant.settings {
                Divider()
                HStack {
                    if !draft.largeTrades.valid {
                        Text(L("block.invalid")).foregroundColor(.orange)
                    } else if !draft.valid {
                        Text(L("watch.invalid")).foregroundColor(.orange)
                    } else if let message {
                        Text(verbatim: message)
                    } else {
                        Text(L("watch.localTime") + " · " + TimeZone.current.identifier)
                    }
                    Spacer()
                    Button(L("action.cancel")) { draft = assistant.settings }
                        .disabled(draft == assistant.settings)
                    Button(L("action.save")) {
                        do {
                            try assistant.save(draft)
                            message = L("review.saved")
                        } catch { message = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(!draft.valid || draft == assistant.settings)
                }.font(.caption).padding(.horizontal, PaneMetrics.inset).padding(.vertical, 12)
            }
        }.sheet(isPresented: $desk) {
            PortfolioDesk(assistant: assistant)
        }.onChange(of: draft) { _ in message = nil }
            .onAppear { assistant.loadReports(for: refresher) }
    }

    @ViewBuilder private var dashboard: some View {
        Section {
            HStack {
                Label(L("watch.monitor"), systemImage: "waveform.path.ecg")
                Spacer()
                Text(
                    !assistant.settings.monitoring
                        ? L("watch.off")
                        : (refresher.privacyHidden || refresher.isOffline || refresher.allClosed
                            ? L("watch.paused") : L("watch.active"))
                )
                .foregroundColor(.secondary)
                Button(L("watch.configure")) { tab = 2 }.controlSize(.small)
            }
            if let next = assistant.reminders.first {
                HStack {
                    Text(next.topic.title)
                    Spacer()
                    Text(next.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                    Button(L("watch.schedule")) { tab = 1 }.controlSize(.small)
                }
            } else {
                Button(L("watch.configureTimes")) { tab = 1 }
            }
            if assistant.failed || assistant.reportError { Text(L("watch.failed")).foregroundColor(.orange) }
            ForEach(assistant.events.prefix(8)) { item in
                HStack {
                    Image(systemName: "bolt.fill").foregroundColor(.orange)
                    Text(verbatim: item.title)
                    Spacer()
                    Text(item.at.formatted(date: .numeric, time: .shortened)).font(.caption).monospacedDigit()
                }
                if let text = assistant.checks[item.id] {
                    Text(verbatim: text).font(.caption).foregroundColor(.secondary)
                }
            }
        }
        Section {
            HStack {
                Label(L("desk.title"), systemImage: "chart.xyaxis.line").font(.headline)
                Spacer()
                Button(L("desk.open")) { desk = true }.buttonStyle(.borderedProminent)
            }
            Text(L("desk.note")).font(.caption).foregroundColor(.secondary)
        }
        if assistant.settings.monitoring && assistant.settings.largeTrades.enabled && !refresher.privacyHidden {
            LargeTradeBrief(
                events: assistant.largeTrades, last: assistant.lastTradeCheck, issue: assistant.tradeIssue)
        }
        AgentReports(assistant: assistant) { tab = 3 }
        Section(L("watch.report")) {
            ReviewRunStatus()
            if assistant.reports.isEmpty {
                Text(L("watch.empty")).font(.callout).foregroundColor(.secondary)
                Button(L("agent.shortcut")) { navigation.selectedPane = .research }
            } else {
                SearchBox(title: L("control.filter"), text: $query)
                let filtered = assistant.reports.filter {
                    SymbolSearch.matches(query, symbol: $0.symbol, name: refresher.snapshot.instrumentName($0.symbol))
                }
                if filtered.isEmpty { Text(L("search.noResults")).foregroundColor(.secondary) }
                ForEach(filtered) { report in reportRow(report) }
            }
            Text(L("watch.caution")).font(.caption).foregroundColor(.secondary)
        }
    }

    private func reportRow(_ item: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: item.symbol.code + " " + refresher.snapshot.instrumentName(item.symbol))
                    .font(.headline).lineLimit(1)
                Spacer()
                Text(verbatim: item.day).font(.caption).monospacedDigit()
                Button(L("lab.title")) {
                    navigation.researchTarget = item.symbol
                    navigation.selectedPane = .research
                }.controlSize(.small)
            }
            if !item.complete {
                Text(L("feed.needsReview")).font(.caption).foregroundColor(.orange)
            }
            Text(verbatim: item.headline).fontWeight(.medium)
            ForEach(Array(item.lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).font(.callout).foregroundColor(.secondary)
            }
            Text(verbatim: item.model ?? L("agent.rules")).font(.caption).foregroundColor(.secondary)
        }.padding(.vertical, 4).textSelection(.enabled)
    }

    @ViewBuilder private var schedule: some View {
        Section {
            Picker(L("watch.repeat"), selection: $draft.days) {
                ForEach(WatchSettings.Days.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TimeSlots(topic: .profit, times: $draft.profit)
            TimeSlots(topic: .focus, times: $draft.focus)
            Text(L("watch.timingHelp")).font(.caption).foregroundColor(.secondary)
        }
        Section {
            Toggle(L("watch.details"), isOn: $draft.details)
            Toggle(L("watch.sound"), isOn: $draft.sound)
            Text(L("watch.detailsHelp")).font(.caption).foregroundColor(.secondary)
            if assistant.failed { Text(L("watch.failed")).foregroundColor(.orange) }
            ForEach(WatchTopic.allCases, id: \.self) { topic in
                if let next = assistant.reminders.first(where: { $0.topic == topic }) {
                    LabeledContent(topic.title, value: next.date.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
    }

    @ViewBuilder private var monitor: some View {
        Section {
            Toggle(L("watch.monitor"), isOn: $draft.monitoring)
            Toggle(L("watch.include"), isOn: $draft.includeWatchlist)
            Text(L("watch.monitorHelp")).font(.caption).foregroundColor(.secondary)
        }
        LargeTradeControls(draft: $draft)
        ContinuousControls(assistant: assistant, draft: $draft)
        Section(L("watch.signals")) {
            Toggle(L("watch.signalToggle"), isOn: $draft.signals)
            Toggle(L("watch.riskToggle"), isOn: $draft.risk)
            Stepper("\(L("watch.move"))  \(draft.move)%", value: $draft.move, in: 1...20)
            Stepper("\(L("watch.drop"))  \(draft.drawdown)%", value: $draft.drawdown, in: 1...20)
                .disabled(!draft.risk)
            Toggle(L("watch.review"), isOn: $draft.reviewMoves)
            if draft.reviewMoves { Text(L("watch.reviewHelp")).font(.caption).foregroundColor(.secondary) }
            Text(L("watch.levelHelp")).font(.caption).foregroundColor(.secondary)
        }.disabled(!draft.monitoring)
        Section {
            Button(L("risk.title")) { navigation.selectedPane = .risk }
            Text(L("watch.caution")).font(.caption).foregroundColor(.secondary)
        }
    }
}

private struct TimeSlots: View {
    let topic: WatchTopic
    @Binding var times: WatchTimes
    var body: some View {
        // A grouped macOS Form flattens sibling ForEach indices. Keep each
        // topic in its own row so index zero always writes the correct plan.
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(topic.title).fontWeight(.medium)
                Spacer()
                Toggle(topic.title, isOn: $times.enabled).labelsHidden()
            }
            if times.enabled {
                ForEach(times.minutes.indices, id: \.self) { index in
                    HStack {
                        DatePicker(
                            topic.title + " \(index + 1)", selection: binding(index),
                            displayedComponents: .hourAndMinute
                        )
                        .datePickerStyle(.field)
                        .accessibilityIdentifier("watch.\(topic.rawValue).\(index)")
                        Spacer()
                        Button {
                            if times.minutes.indices.contains(index) { times.minutes.remove(at: index) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).disabled(times.minutes.count == 1)
                        .accessibilityLabel(Text(L("watch.remove") + " · " + topic.title + " \(index + 1)"))
                    }
                }
                if times.minutes.count < 3 {
                    Button {
                        var minute = (times.minutes.last ?? 0) + 60
                        while times.minutes.contains(minute % 1440) { minute += 60 }
                        times.minutes.append(minute % 1440)
                    } label: {
                        Label(L("watch.add"), systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                }
            }
        }.id(topic).padding(.vertical, 3)
    }

    private func binding(_ index: Int) -> Binding<Date> {
        Binding(
            get: {
                let minute = times.minutes[safe: index] ?? 0
                return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date())
                    ?? Date()
            },
            set: { date in
                guard times.minutes.indices.contains(index) else { return }
                let fields = Calendar.current.dateComponents([.hour, .minute], from: date)
                times.minutes[index] = (fields.hour ?? 0) * 60 + (fields.minute ?? 0)
            })
    }
}

struct LargeTradeControls: View {
    @Binding var draft: WatchSettings
    var body: some View {
        Section(L("block.title")) {
            Toggle(L("block.buy"), isOn: $draft.largeTrades.buys)
            Toggle(L("block.sell"), isOn: $draft.largeTrades.sells)
            Text(L("block.help")).foregroundColor(.secondary).font(.caption).fixedSize(
                horizontal: false, vertical: true)
            if draft.largeTrades.enabled {
                SettingsControlRow(L("block.threshold")) {
                    TextField(
                        L("block.threshold"), value: $draft.largeTrades.minimum, format: .number.grouping(.never)
                    )
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 84)
                    Stepper(L("block.threshold"), value: $draft.largeTrades.minimum, in: 1...10000).labelsHidden()
                }
                Picker(L("block.cooldown"), selection: $draft.largeTrades.cooldown) {
                    ForEach(LargeTradePolicy.intervals, id: \.self) { minutes in
                        Text(String(minutes) + " " + L("block.minutes")).tag(minutes)
                    }
                }
                Text(L("block.window")).foregroundColor(.secondary).font(.caption).fixedSize(
                    horizontal: false, vertical: true)
            }
        }.disabled(!draft.monitoring)
            .onChange(of: draft.largeTrades.enabled) { enabled in
                if !enabled && !draft.largeTrades.valid { draft.blockPolicy = nil }
            }
    }
}

struct LargeTradeBrief: View {
    let events: [LargeTradeEvent]
    let last: Date?
    let issue: FeedIssue?
    var body: some View {
        Section(L("block.vendor")) {
            if let last {
                LabeledContent(L("block.checked"), value: last.formatted(date: .abbreviated, time: .standard))
            }
            if let issue { Text(verbatim: issue.localizedDescription).font(.caption).foregroundColor(.orange) }
            if events.isEmpty { Text(L("block.empty")).foregroundColor(.secondary) }
            ForEach(events.prefix(8)) { event in
                HStack {
                    Label(
                        event.title,
                        systemImage: event.side == .buy ? "arrow.down.left.circle" : "arrow.up.right.circle")
                    Spacer()
                    Text(verbatim: event.detail).font(.callout).monospacedDigit()
                }
            }
        }
    }
}
