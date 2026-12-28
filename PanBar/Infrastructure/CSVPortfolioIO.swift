import Foundation
import AppKit
import UniformTypeIdentifiers
extension CSVPortfolioIO {
    // MARK: File panels (NSOpenPanel / NSSavePanel)

    @MainActor
    static func presentExportPanel(suggestedName: String, content: String) {
        let panel = NSSavePanel()
        panel.title = L("csv.exportTitle", comment: "")
        panel.nameFieldStringValue = suggestedName
        if let csv = UTType(filenameExtension: "csv") {
            panel.allowedContentTypes = [csv]
        }
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @MainActor
    static func presentImportPanel(completion: @escaping (String?) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L("csv.importTitle", comment: "")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let csv = UTType(filenameExtension: "csv") {
            panel.allowedContentTypes = [csv]
        }
        if panel.runModal() == .OK, let url = panel.url {
            do { completion(try String(contentsOf: url, encoding: .utf8)) }
            catch { NSAlert(error: error).runModal() }
        } else {
            completion(nil)
        }
    }

    @MainActor
    static func confirm(count: Int, preview: [String]) -> Bool {
        let panel = NSAlert()
        panel.messageText = String(format: L("csv.confirm"), count)
        panel.informativeText = preview.prefix(6).joined(separator: "\n")
        panel.addButton(withTitle: L("action.importCSV"))
        panel.addButton(withTitle: L("action.cancel"))
        return panel.runModal() == .alertFirstButtonReturn
    }
}
