import SwiftUI
import AppKit

struct SyncPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @AppStorage("panbar.sync.directory") private var directory = ""
    @AppStorage("panbar.sync.deviceID") private var identity = ""
    @State private var peers: [DeviceSnapshot] = []
    @State private var busy = false
    @State private var message: String?
    @State private var problem: String?

    var body: some View {
        Form {
            Section(L("sync.title")) {
                Text(L("sync.hint"))
                Label(L("sync.warning"), systemImage: "lock.open").font(.caption).foregroundColor(.secondary)
                Text(L("cash.exchange")).font(.caption).foregroundColor(.secondary)
                LabeledContent(L("sync.device"), value: String(identity.prefix(8)))
                if !directory.isEmpty { Text(directory).font(.caption).textSelection(.enabled) }
                HStack {
                    Button(L("sync.choose")) { chooseDirectory() }
                    if !directory.isEmpty {
                        Button(L("sync.disconnect")) { directory = ""; peers = []; message = nil; problem = nil }
                    }
                }
            }
            if !directory.isEmpty {
                Section {
                    HStack {
                        Button(L("sync.publish")) { perform(.send) }
                        Button(L("sync.refresh")) { perform(.refresh) }
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let problem { Text(problem).foregroundColor(.red) }
                    if let message { Text(message).foregroundColor(.secondary) }
                    ForEach(peers, id: \.deviceID) { peer in
                        HStack {
                            Text(String(peer.deviceID.uuidString.prefix(8))).monospaced()
                            Text(peer.payload.exportedAt.formatted()).font(.caption)
                            Spacer()
                            Button(L("sync.preview")) { perform(.preview(peer)) }
                        }
                    }
                }
            }
        }.formStyle(.grouped).disabled(busy)
        .onAppear {
            if UUID(uuidString: identity) == nil { identity = UUID().uuidString }
            if !directory.isEmpty { perform(.refresh) }
        }
    }

    private enum Action { case refresh, send, preview(DeviceSnapshot) }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            peers = []
            directory = url.path
            perform(.refresh)
        }
    }

    private func perform(_ action: Action) {
        guard let container, let device = UUID(uuidString: identity), !busy else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        guard !directory.isEmpty, FileManager.default.fileExists(atPath: directory) else {
            problem = L("sync.missing")
            return
        }
        let folder = SyncFolder(directory: url, deviceID: device)
        busy = true
        message = nil
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                guard !refresher.privacyHidden else { return }
                let backup = BackupService(container: container)
                switch action {
                case .send:
                    try await folder.publish(backup.makeBundle())
                    message = L("sync.sent")
                case .refresh:
                    peers = try await folder.peers()
                    if peers.isEmpty { message = L("sync.empty") }
                case .preview(let peer):
                    let snapshot = try await folder.read(peer.deviceID, expecting: peer.revision)
                    guard !refresher.privacyHidden else { return }
                    let current = try backup.makeBundle()
                    let incoming = snapshot.localizing(to: current.settings)
                    let conflicts = try BackupStore(dbPool: container.database.dbPool).mergeConflicts(incoming)
                    guard let merge = ask(snapshot, local: current, conflicts: conflicts),
                          !refresher.privacyHidden else { return }
                    // The confirmation dialog may have been open through several sync cycles.
                    _ = try await folder.read(peer.deviceID, expecting: snapshot.revision)
                    guard !refresher.privacyHidden else { return }
                    _ = try backup.restore(incoming, merge: merge)
                    message = L("sync.done")
                }
            } catch { problem = error.localizedDescription }
        }
    }

    private func ask(_ peer: DeviceSnapshot, local: BackupBundle, conflicts: [SymbolID]) -> Bool? {
        let diff = peer.changes(from: local)
        let alert = NSAlert()
        alert.messageText = L("sync.preview") + " · " + String(peer.deviceID.uuidString.prefix(8))
        var lines = [
            String(format: L("sync.stats"), diff.added, diff.localOnly, diff.changed, diff.newTrades, diff.localTrades),
            String(format: L("sync.counts"), peer.payload.portfolios?.count ?? 0, peer.payload.watchlist.count, peer.payload.alerts.count),
            String(format: L("cash.counts"), peer.payload.cashCount, local.cashCount),
            L("sync.choice")
        ]
        if !conflicts.isEmpty {
            lines.append(String(format: L("backup.conflicts"), conflicts.count,
                                conflicts.prefix(8).map(\.description).joined(separator: ", ")))
        }
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.addButton(withTitle: L("action.cancel"))
        alert.addButton(withTitle: L("backup.merge"))
        alert.addButton(withTitle: L("sync.take"))
        switch alert.runModal() {
        case .alertSecondButtonReturn: return true
        case .alertThirdButtonReturn:
            let replace = NSAlert()
            replace.messageText = L("sync.confirm")
            replace.alertStyle = .warning
            replace.addButton(withTitle: L("action.cancel"))
            replace.addButton(withTitle: L("backup.confirmReplace.yes"))
            return replace.runModal() == .alertSecondButtonReturn ? false : nil
        default: return nil
        }
    }
}
