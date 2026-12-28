import Foundation
import AppKit
import UniformTypeIdentifiers

struct ImportSummary {
    let holdingsCount: Int
    let watchlistCount: Int
    let alertsCount: Int
    let settingsCount: Int
}

@MainActor
final class BackupService {
    private let container: DependencyContainer

    init(container: DependencyContainer) {
        self.container = container
    }

    // MARK: 导出

    func makeBundle() throws -> BackupBundle {
        try BackupStore(dbPool: container.database.dbPool).export(version: AppVersion.short)
    }

    func restore(_ bundle: BackupBundle, merge: Bool) throws -> ImportSummary {
        try bundle.validate()
        let store = BackupStore(dbPool: container.database.dbPool)
        let before = try store.export(version: AppVersion.short)
        let url = URL(fileURLWithPath: try Database.defaultPath())
            .deletingLastPathComponent().appendingPathComponent("before-import.json")
        try BackupCodec.encode(before).write(to: url, options: .atomic)
        try store.restore(bundle, merge: merge)
        container.reloadAfterRestore()
        let counts = try store.export(version: AppVersion.short)
        return ImportSummary(
            holdingsCount: counts.holdings.count,
            watchlistCount: counts.watchlist.count,
            alertsCount: counts.alerts.count,
            settingsCount: counts.settings.count
        )
    }

    // MARK: NSPanel 工具

    func presentExportPanel() {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let suggested = "panbar-backup-\(fmt.string(from: Date())).json"
        let panel = NSSavePanel()
        panel.title = L("backup.exportTitle", comment: "")
        panel.nameFieldStringValue = suggested
        if let json = UTType(filenameExtension: "json") {
            panel.allowedContentTypes = [json]
        }
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let bundle = try makeBundle()
                let data = try BackupCodec.encode(bundle)
                try data.write(to: url, options: .atomic)
                showExportDoneAlert(bundle: bundle, fileURL: url)
            } catch {
                showError(error)
            }
        }
    }

    private func showExportDoneAlert(bundle: BackupBundle, fileURL: URL) {
        let alert = NSAlert()
        alert.messageText = L("backup.exported.title", comment: "")
        alert.informativeText = String(
            format: L("backup.exported.body", comment: ""),
            bundle.holdings.count,
            bundle.watchlist.count,
            bundle.alerts.count,
            bundle.settings.count
        ) + "\n\n" + fileURL.path
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("action.ok", comment: ""))
        alert.addButton(withTitle: L("backup.revealInFinder", comment: ""))
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        }
    }

    func presentImportPanel(onSuccess: @escaping (ImportSummary) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L("backup.importTitle", comment: "")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let json = UTType(filenameExtension: "json") {
            panel.allowedContentTypes = [json]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let bundle = try BackupCodec.decode(data)
            try bundle.validate()
            // 二次确认
            let confirm = NSAlert()
            confirm.messageText = L("backup.confirmReplace.title", comment: "")
            confirm.informativeText = String(
                format: L("backup.confirmReplace.body", comment: ""),
                bundle.holdings.count, bundle.watchlist.count, bundle.alerts.count, bundle.settings.count
            )
            let local = try makeBundle()
            confirm.informativeText += "\n\n" + String(format: L("cash.counts"), bundle.cashCount, local.cashCount)
            let conflicts = try BackupStore(dbPool: container.database.dbPool).mergeConflicts(bundle)
            if !conflicts.isEmpty {
                let names = conflicts.prefix(8).map(\.description).joined(separator: ", ")
                confirm.informativeText += "\n\n" + String(format: L("backup.conflicts"), conflicts.count, names)
            }
            confirm.alertStyle = .warning
            confirm.addButton(withTitle: L("backup.confirmReplace.yes", comment: ""))
            confirm.addButton(withTitle: L("backup.merge"))
            confirm.addButton(withTitle: L("action.cancel", comment: "")).keyEquivalent = "\u{1b}"
            confirm.buttons.first?.keyEquivalent = ""
            let response = confirm.runModal()
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return }
            let summary = try restore(bundle, merge: response == .alertSecondButtonReturn)
            onSuccess(summary)
        } catch {
            showError(error)
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L("backup.error.title", comment: "")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        alert.addButton(withTitle: L("action.ok", comment: ""))
        alert.runModal()
    }
}
