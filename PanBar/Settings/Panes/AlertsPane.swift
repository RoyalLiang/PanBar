import SwiftUI

struct AlertsPane: View {
    @Environment(\.container) private var container
    @ObservedObject private var notificationService = NotificationService.shared
    @State private var alerts: [Alert] = []
    @State private var showHistory = false
    @State private var showAdd: Bool = false
    @State private var editing: Alert?
    @State private var selection: Set<Alert.ID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaneToolbar(L("settings.alerts", comment: "")) {
                Button { showHistory = true } label: {
                    Label(L("alerts.history"), systemImage: "clock")
                }
                Button(action: testNotification) {
                    Label(L("alerts.testNotification", comment: ""), systemImage: "bell.badge")
                }
                Button(action: { showAdd = true }) {
                    Label(L("action.add", comment: ""), systemImage: "plus")
                }
            }

            Button {
                SettingsWindowController.shared.navigation.assistantTab = 1
                SettingsWindowController.shared.show(pane: .assistant)
            } label: { Label(L("watch.configureTimes"), systemImage: "clock.badge") }
                .buttonStyle(.link)
            permissionBanner

            GeometryReader { bounds in
                if bounds.size.width < 460 {
                    compactList
                } else {
                    alertTable
                }
            }
            .overlay {
                if alerts.isEmpty {
                    Text(L("alerts.empty", comment: ""))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(PaneMetrics.inset)
        .onAppear {
            reload()
            if SettingsWindowController.pendingAction == .addAlert {
                SettingsWindowController.pendingAction = nil
                showAdd = true
            }
        }
        .task {
            guard let observations = container?.alertsRepo.observeAll() else { return }
            for await rows in observations { alerts = rows }
        }
        .sheet(isPresented: $showHistory) { AlertHistoryView() }
        .sheet(isPresented: $showAdd) {
            AlertEditorSheet(initial: nil) {
                showAdd = false
                reload()
            } onCancel: {
                showAdd = false
            }
        }
        .sheet(item: $editing) { existing in
            AlertEditorSheet(initial: existing) {
                editing = nil
                reload()
            } onCancel: { editing = nil }
        }
    }

    private var alertTable: some View {
        Table(alerts, selection: $selection) {
            TableColumn(L("col.symbol", comment: "")) { (a: Alert) in
                Text(a.symbol.market == .us ? a.symbol.code.uppercased() : a.symbol.code)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editing = a }
            }.width(min: 60, ideal: 78, max: 108)
            TableColumn(L("col.condition", comment: "")) { (a: Alert) in
                Text(conditionText(a)).lineLimit(1).help(conditionText(a))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editing = a }
            }.width(min: 84, ideal: 138)
            TableColumn(L("alerts.col.todayCount", comment: "")) { (a: Alert) in
                Text(todayCount(a))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { editing = a }
            }.width(min: 60, ideal: 78, max: 92)
            TableColumn(L("col.active", comment: "")) { (a: Alert) in
                activeSwitch(a)
            }.width(50)
            TableColumn("") { (a: Alert) in
                actions(a)
            }.width(54)
        }
    }

    /// Keep the trigger count, toggle and row actions reachable without
    /// scrolling the table sideways when the settings sidebar is expanded.
    private var compactList: some View {
        List(alerts, selection: $selection) { item in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: item.symbol.code.uppercased()).fontWeight(.medium)
                        Text(L("alerts.col.todayCount") + " " + todayCount(item))
                            .font(.caption).foregroundColor(.secondary)
                    }.monospacedDigit()
                    Text(conditionText(item)).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { editing = item }
                activeSwitch(item).fixedSize()
                actions(item).fixedSize()
            }
            .padding(.vertical, 5)
            .tag(item.id)
        }
        .listStyle(.inset)
    }

    private func todayCount(_ alert: Alert) -> String {
        let cap = alert.maxTriggersPerDay.map { "/\($0)" } ?? ""
        let count = alert.lastTriggerDay == alert.dayKey() ? alert.triggerCountToday : 0
        return "\(count)\(cap)"
    }

    private func activeSwitch(_ a: Alert) -> some View {
        Toggle(L("col.active"), isOn: Binding(
            get: { a.isActive },
            set: { newValue in
                do {
                    try container?.alertsRepo.setActive(newValue, id: a.id)
                    container?.alertEngine.reset(id: a.id)
                    container?.refresher.portfolioDidChange()
                } catch { NSAlert(error: error).runModal() }
            }
        ))
        .labelsHidden().controlSize(.small)
    }

    private func actions(_ a: Alert) -> some View {
        HStack(spacing: 8) {
            Button { editing = a } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless).accessibilityLabel(L("action.edit"))
            Button(role: .destructive) {
                do {
                    try container?.alertsRepo.delete(id: a.id)
                    container?.refresher.portfolioDidChange()
                } catch { NSAlert(error: error).runModal() }
            } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).accessibilityLabel(L("action.delete"))
        }
    }

    private func reload() {
        alerts = (try? container?.alertsRepo.all()) ?? []
    }

    private func testNotification() {
        NotificationService.shared.sendTest()
    }

    private func conditionText(_ a: Alert) -> String {
        var s = describe(cond: a.condition, threshold: a.threshold, market: a.symbol.market)
        if let sc = a.secondaryCondition, let st = a.secondaryThreshold {
            s += " " + (a.conditionLogic == .and ? "&" : "|") + " "
            s += describe(cond: sc, threshold: st, market: a.symbol.market)
        }
        return s
    }

    private func describe(cond: AlertCondition, threshold: Decimal, market: Market) -> String {
        let v: String
        if cond.isPercent {
            v = String(format: "%+.2f%%", (threshold as NSDecimalNumber).doubleValue * 100)
        } else {
            v = market.defaultCurrency.format(threshold)
        }
        return "\(cond.displayName) \(v)"
    }

    @ViewBuilder
    private var permissionBanner: some View {
        let status = notificationService.authorizationStatus
        if status == .denied {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("alerts.permission.denied.title", comment: ""))
                        .font(.system(size: 12, weight: .semibold))
                    Text(L("alerts.permission.denied.body", comment: ""))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Button(L("notification.openSettings", comment: "")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(10)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if status == .notDetermined {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundColor(.accentColor)
                Text(L("alerts.permission.notDetermined", comment: ""))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                Button(L("alerts.permission.request", comment: "")) {
                    NotificationService.shared.requestAuthorizationIfNeeded()
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct AlertHistoryView: View {
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var events: [AlertEvent] = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(L("alerts.history")).font(.headline)
                Spacer()
                Button(L("action.ok")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if refresher.privacyHidden {
                Text(L("privacy.hidden"))
            } else if let errorMessage {
                Text(errorMessage).foregroundColor(.red)
            } else if events.isEmpty {
                Text(L("alerts.noHistory")).foregroundColor(.secondary)
            } else {
                List(events) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                        Text(event.symbol.code).bold()
                        Text(event.symbol.market.defaultCurrency.format(event.price))
                        Text(String(format: "%+.2f%%", event.changePct * 100))
                        Spacer()
                        Text(event.date.formatted(date: .abbreviated, time: .standard))
                            .foregroundColor(.secondary)
                        }.monospacedDigit()
                        if let evidence = event.evidence {
                            Text(evidence.reason).font(.caption)
                            Text((evidence.provider?.displayName ?? event.symbol.market.displayName) + " · " +
                                evidence.quoteDate.formatted(date: .abbreviated, time: .standard))
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
            }
            Spacer()
        }
        .padding().frame(width: 520, height: 360)
        .task {
            guard let store = container?.portfolios else { return }
            do { events = try await store.latestAlerts() }
            catch { errorMessage = error.localizedDescription }
        }
    }
}

// MARK: - 编辑 sheet

struct AlertEditorSheet: View {
    @Environment(\.container) private var container
    let initial: Alert?
    var onSaved: () -> Void
    var onCancel: () -> Void

    @State private var market: Market = .a
    @State private var code: String = ""
    @State private var name: String = ""
    @State private var condition: AlertCondition = .priceAbove
    @State private var thresholdText: String = ""

    // 副条件
    @State private var hasSecondary: Bool = false
    @State private var secondaryCondition: AlertCondition = .changePctAbove
    @State private var secondaryThresholdText: String = ""
    @State private var conditionLogic: ConditionLogic = .and

    // 频率 / 时间
    @State private var cooldownText: String = "300"
    @State private var hasDailyCap: Bool = false
    @State private var dailyCapText: String = "3"
    @State private var crossingOnly = false
    @State private var tradingHoursOnly: Bool = false
    @State private var weekdaysOnly: Bool = false
    @State var showAdvanced = false

    @State private var error: String?
    @StateObject private var searchVM = SymbolSearchViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(initial == nil ? L("alerts.addTitle") : L("alerts.editTitle"))
                .font(.title3.bold())
                .padding(.horizontal, PaneMetrics.inset).padding(.vertical, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SymbolSearchField(vm: searchVM, onPick: { result in
                        market = result.symbol.market
                        code = result.symbol.code
                        name = result.name
                    })
                    basicSection
                    primaryConditionSection
                    secondaryConditionSection
                    if condition.needsPosition || (hasSecondary && secondaryCondition.needsPosition) {
                        Text(L("alerts.positionHint")).font(.caption).foregroundColor(.secondary)
                    }
                    advancedDisclosure
                }
                .padding(PaneMetrics.inset)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let error { Text(error).foregroundColor(.red).font(.caption) }
                EditorActions(cancel: onCancel, save: save)
            }
            .padding(.horizontal, PaneMetrics.inset).padding(.vertical, 14)
        }
        .panBarControls()
        .frame(width: 520, height: 580)
        .onAppear {
            prefill()
            searchVM.bind(container?.symbolSearch)
        }
    }

    private var basicSection: some View {
        GroupBox {
            Form {
                Picker(L("col.market", comment: ""), selection: $market) {
                    ForEach(Market.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                TextField(L("col.symbol", comment: ""), text: $code).textFieldStyle(.roundedBorder)
                TextField(L("col.name", comment: ""), text: $name).textFieldStyle(.roundedBorder)
            }
            .padding(6)
        }
    }

    private var primaryConditionSection: some View {
        GroupBox(label: Text(L("alerts.primary", comment: "")).font(.system(size: 12, weight: .semibold))) {
            Form {
                Picker(L("col.condition", comment: ""), selection: $condition) {
                    ForEach(AlertCondition.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                TextField(thresholdLabel(condition), text: $thresholdText).textFieldStyle(.roundedBorder)
            }
            .padding(6)
        }
    }

    private var secondaryConditionSection: some View {
        GroupBox(label:
            HStack {
                Text(L("alerts.secondary", comment: "")).font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle(L("alerts.secondary.enable", comment: ""), isOn: $hasSecondary)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        ) {
            if hasSecondary {
                Form {
                    Picker(L("alerts.logic", comment: ""), selection: $conditionLogic) {
                        ForEach(ConditionLogic.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker(L("col.condition", comment: ""), selection: $secondaryCondition) {
                        ForEach(AlertCondition.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    TextField(thresholdLabel(secondaryCondition), text: $secondaryThresholdText).textFieldStyle(.roundedBorder)
                }
                .padding(6)
            } else {
                Text(L("alerts.secondary.disabled", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
        }
    }

    private var advancedDisclosure: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsControlRow(L("alerts.cooldown")) {
                        TextField(L("alerts.cooldown"), text: $cooldownText)
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                    }
                    HStack {
                        Toggle(L("alerts.dailyCap", comment: ""), isOn: $hasDailyCap)
                        Spacer()
                        TextField(L("alerts.dailyCap"), text: $dailyCapText)
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                            .disabled(!hasDailyCap)
                    }
                    Toggle(L("alerts.crossing"), isOn: $crossingOnly)
                    Toggle(L("alerts.tradingHoursOnly", comment: ""), isOn: $tradingHoursOnly)
                    Toggle(L("alerts.weekdaysOnly", comment: ""), isOn: $weekdaysOnly)
                    Text(L("alerts.advanced.hint", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(6)
            }
        } label: {
            Text(L("alerts.advanced")).font(.system(size: 12, weight: .semibold))
        }
    }

    private func thresholdLabel(_ cond: AlertCondition) -> String {
        if cond.isPercent { return L("alerts.thresholdPct") }
        return cond.needsPosition ? L("alerts.thresholdAmount") : L("alerts.thresholdPrice")
    }

    private func prefill() {
        guard let a = initial else { return }
        market = a.symbol.market
        code = a.symbol.code
        name = a.name
        condition = a.condition
        thresholdText = decimalToText(a.threshold, isPercent: a.condition.isPercent)

        if let sc = a.secondaryCondition, let st = a.secondaryThreshold {
            hasSecondary = true
            secondaryCondition = sc
            secondaryThresholdText = decimalToText(st, isPercent: sc.isPercent)
        }
        conditionLogic = a.conditionLogic

        cooldownText = "\(a.cooldownSeconds)"
        if let cap = a.maxTriggersPerDay {
            hasDailyCap = true
            dailyCapText = "\(cap)"
        }
        crossingOnly = a.crossingOnly == true
        tradingHoursOnly = a.tradingHoursOnly
        weekdaysOnly = a.weekdaysOnly
    }

    private func decimalToText(_ d: Decimal, isPercent: Bool) -> String {
        if isPercent {
            return String(format: "%.2f", (d as NSDecimalNumber).doubleValue * 100)
        }
        return "\(d)"
    }

    private func parseThreshold(_ text: String, isPercent: Bool) -> Decimal? {
        guard let raw = MarketNumber.parse(text) else { return nil }
        return isPercent ? raw / 100 : raw
    }

    private func save() {
        guard !code.isEmpty else { error = L("error.codeRequired", comment: ""); return }
        guard let primaryTh = parseThreshold(thresholdText, isPercent: condition.isPercent), condition.accepts(primaryTh) else {
            error = L("error.thresholdInvalid", comment: ""); return
        }
        var secCond: AlertCondition? = nil
        var secTh: Decimal? = nil
        if hasSecondary {
            guard let th = parseThreshold(secondaryThresholdText, isPercent: secondaryCondition.isPercent), secondaryCondition.accepts(th) else {
                error = L("error.thresholdInvalid", comment: ""); return
            }
            secCond = secondaryCondition
            secTh = th
        }
        guard let cooldown = Int(cooldownText) else { error = L("store.invalid"); return }
        let cap: Int? = hasDailyCap ? Int(dailyCapText) : nil

        let symbol = SymbolID(code: code.trimmingCharacters(in: .whitespaces), market: market)
        var alert: Alert
        if let initial = initial {
            alert = initial
            alert.symbol = symbol
            alert.name = name.isEmpty ? code : name
            alert.condition = condition
            alert.threshold = primaryTh
            alert.secondaryCondition = secCond
            alert.secondaryThreshold = secTh
            alert.conditionLogic = conditionLogic
            alert.cooldownSeconds = cooldown
            alert.maxTriggersPerDay = cap
            alert.tradingHoursOnly = tradingHoursOnly
            alert.weekdaysOnly = weekdaysOnly
        } else {
            alert = Alert(
                symbol: symbol,
                name: name.isEmpty ? code : name,
                condition: condition,
                threshold: primaryTh,
                secondaryCondition: secCond,
                secondaryThreshold: secTh,
                conditionLogic: conditionLogic,
                cooldownSeconds: cooldown,
                maxTriggersPerDay: cap,
                tradingHoursOnly: tradingHoursOnly,
                weekdaysOnly: weekdaysOnly
            )
        }

        do {
            guard symbol.isValid, cooldown >= 0, !hasDailyCap || (cap ?? 0) > 0 else {
                error = L("store.invalid")
                return
            }
            alert.crossingOnly = crossingOnly
            try container?.alertsRepo.saveRule(alert, editing: initial != nil)
            container?.alertEngine.reset(id: alert.id)
            container?.refresher.portfolioDidChange()
            onSaved()
        } catch {
            self.error = "\(error)"
        }
    }
}
