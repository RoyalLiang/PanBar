import SwiftUI

struct BrokerMappingView: View {
    let table: BrokerTable
    let ledger: CashLedger
    let account: String
    @State var mapping: BrokerTable.Mapping
    let save: (CashImport) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var preview: CashImport?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("broker.title") + " · " + account + " · " + ledger.currency.rawValue).font(.headline)
            Text(L("broker.instructions")).font(.caption)
            Form {
                ForEach(BrokerTable.Field.allCases, id: \.self) { field in
                    if mapping.gross || (field != .fee && field != .tax) { column(field) }
                }
                Toggle(L("broker.gross"), isOn: $mapping.gross)
                Toggle(L("broker.filter"), isOn: $mapping.filterCurrency)
            }.disabled(busy)
            Text(L("broker.charges")).font(.caption).foregroundColor(.secondary)
            if let problem { Text(problem).foregroundColor(.red) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("history.previewButton")) { prepare() }.disabled(busy)
            }
        }.padding(20).frame(width: 550)
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
        .sheet(item: $preview) { item in
            CashPreview(item: item, account: account) {
                preview = nil
                save(item)
            }
        }
    }

    private func column(_ field: BrokerTable.Field) -> some View {
        Picker(field.title, selection: Binding(get: { mapping.columns[field] ?? -1 }, set: {
            mapping.columns[field] = $0 < 0 ? nil : $0
        })) {
            Text("—").tag(-1)
            ForEach(table.headers.indices, id: \.self) { index in
                let name = table.headers[index]
                let value = String(table.rows[0][index].prefix(28))
                Text(verbatim: "\(index + 1) · \(name) · \(value)").tag(index)
            }
        }
    }

    private func prepare() {
        let table = table, snapshot = mapping, ledger = ledger
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let item = try await Task.detached { try table.preview(snapshot, ledger: ledger) }.value
                if !refresher.privacyHidden { preview = item }
            } catch { problem = error.localizedDescription }
        }
    }
}
