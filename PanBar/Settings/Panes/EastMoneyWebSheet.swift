import SwiftUI
import WebKit
import Combine

private struct TradingPage: NSViewRepresentable {
    let browser: WKWebView
    func makeNSView(context: Context) -> WKWebView { browser }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

struct EastMoneyWebSheet: View {
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @StateObject private var session = EastMoneyWebSession()
    @State private var confirmed: Bool?
    let changed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PaneToolbar(L("web.title") + "  ·  " + EastMoneyWeb.host) {
                Button(L("web.browser")) { NSWorkspace.shared.open(EastMoneyWeb.login.url) }
                    .help(L("web.separate"))
                Button(L("web.close")) { finish() }
            }
            if !refresher.privacyHidden {
                navigation
                if let warning = session.warning {
                    Text(warning).font(.callout).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if session.opened {
                    ZStack {
                        TradingPage(browser: session.browser)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(session.preview == nil ? 1 : 0)
                            .allowsHitTesting(session.preview == nil)
                            .accessibilityHidden(session.preview != nil)
                        if let preview = session.preview {
                            WebPositionReview(preview: preview, busy: session.busy,
                                              cancel: { session.stop() }, apply: { confirmed = $0 })
                        }
                    }
                    Text(L("web.tradeHint")).font(.caption).foregroundColor(.secondary)
                } else {
                    welcome
                }
            }
        }
        .padding(18)
        .frame(width: min(1120, (NSScreen.main?.visibleFrame.width ?? 1180) - 60),
               height: min(730, (NSScreen.main?.visibleFrame.height ?? 830) - 100))
        .panBarControls()
        .onAppear {
            if let container { session.connect(container, changed: changed) }
        }
        .onDisappear { session.close() }
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { finish() } }
        .onChange(of: refresher.snapshot.portfolioID) { _ in finish() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in finish() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in session.tick() }
        .confirmationDialog(L("ordinary.confirm"), isPresented: Binding<Bool>(
            get: { confirmed != nil }, set: { if !$0 { confirmed = nil } }
        ), titleVisibility: .visible, presenting: confirmed) { continuous in
            Button(continuous ? L("web.auto") : L("web.once")) {
                session.read(.apply(continuous: continuous))
            }
            Button(L("action.cancel"), role: .cancel) {}
        } message: { continuous in
            Text(verbatim: confirmationMessage(continuous))
        }
    }

    private func confirmationMessage(_ continuous: Bool) -> String {
        let accountName: String = session.preview?.review.account.name ?? ""
        let rules: String = continuous ? L("web.rules") : L("ordinary.warning")
        return [accountName, rules, L("ordinary.privacy")].joined(separator: "\n")
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveActions {
                ForEach(EastMoneyWeb.allCases, id: \.self) { page in
                    Button(page.title) { session.open(page) }
                        .disabled(session.busy || session.preview != nil || session.syncing)
                }
                Divider().frame(height: 16)
                if session.syncing {
                    Button(L("web.stop"), role: .destructive) { session.stop(L("web.stopped")) }
                } else {
                    Button(L("web.inspect")) { session.read(.inspect) }
                        .disabled(!session.onPositions || session.busy || session.preview != nil ||
                                  refresher.snapshot.portfolioID == nil || refresher.snapshot.baseCurrency != .cny)
                }
                if session.busy { ProgressView().controlSize(.small) }
            }
            HStack {
                if session.syncing {
                    Label(L("web.running"), systemImage: "arrow.triangle.2.circlepath").foregroundColor(.green)
                }
                if let message = session.message { Text(message) }
                if refresher.snapshot.portfolioID == nil || refresher.snapshot.baseCurrency != .cny {
                    Text(L("ordinary.portfolio"))
                } else if let name = refresher.snapshot.portfolioName {
                    Text(L("ordinary.target") + " · " + name).lineLimit(1).truncationMode(.middle).help(name)
                }
            }.font(.caption).foregroundColor(.secondary)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(L("web.welcome"), systemImage: "lock.shield").font(.title2.bold())
            Text(L("web.access"))
            Divider()
            Label(L("web.positions"), systemImage: "list.bullet.rectangle").font(.headline)
            Text(L("web.rules"))
            Label(L("web.manual"), systemImage: "hand.raised").font(.headline)
            Text(L("web.tradeHint"))
            Text(L("web.separate")).foregroundColor(.secondary).font(.callout)
            Button(L("web.login")) { session.open(.login) }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: 670, alignment: .leading)
        .padding(28)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 15))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finish() {
        session.close()
        dismiss()
    }
}

struct WebPositionReview: View {
    let preview: EastMoneyWebSession.Preview
    let busy: Bool
    let cancel: () -> Void
    let apply: (Bool) -> Void

    private var accountLabel: String {
        let marker = preview.snapshot.mask ?? L("web.noMask")
        let account = preview.review.account
        return "\(marker)  →  \(account.name) · \(account.id.uuidString.prefix(8))"
    }

    var body: some View {
        let plan = preview.review
        VStack(alignment: .leading, spacing: 12) {
            Text(L("web.compare")).font(.title3.bold())
            Text(verbatim: accountLabel).font(.headline)
            Text(preview.snapshot.mask == nil ? L("web.noAuto") : L("web.rules"))
                .foregroundColor(.secondary).font(.callout)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.changes) { change in
                        HStack {
                            Text(change.id.code + "  " + change.row.name).frame(width: 170, alignment: .leading)
                            if let old = change.before {
                                Text(verbatim: "\(old.quantity) × ¥\(old.costPrice)")
                            } else { Text(L("ordinary.new")) }
                            Image(systemName: "arrow.right")
                            Text(verbatim: "\(change.row.shares) × ¥\(change.row.cost)")
                            Spacer()
                            if let free = change.row.sellable { Text(String(format: L("ordinary.available"), free)) }
                            Text(change.changed ? L("ordinary.change") : L("ordinary.same")).foregroundColor(.secondary)
                        }.monospacedDigit()
                        Divider()
                    }
                    ForEach(plan.omitted) { item in
                        Text(item.symbol.code + " · " + item.name + " · " + L("ordinary.keep")).foregroundColor(.secondary)
                    }
                }.padding(.trailing, 8)
            }
            Text(L("ordinary.warning")).foregroundColor(.secondary).font(.callout)
            HStack {
                Text(String(format: L("ordinary.count"), plan.changeCount))
                Spacer()
                Button(L("action.cancel"), action: cancel)
                Button(L("web.once")) { apply(false) }.disabled(busy || plan.changeCount == 0)
                Button(L("web.auto")) { apply(true) }.disabled(busy || preview.snapshot.mask == nil)
            }
        }
        .padding(20).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}
