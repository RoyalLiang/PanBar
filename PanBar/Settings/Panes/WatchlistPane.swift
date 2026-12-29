import SwiftUI

struct WatchlistPane: View {
    @Environment(\.container) private var container
    @State private var items: [WatchItem] = []
    @State private var showAdd: Bool = false
    @State private var editing: WatchItem?
    @State private var deleting: WatchItem?
    @State private var selectedID: UUID?
    @State private var dropTargetID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaneToolbar(L("settings.watchlist", comment: "")) {
                Button(action: importCSV) {
                    Label(L("action.importCSV", comment: ""), systemImage: "square.and.arrow.down")
                }
                Button(action: exportCSV) {
                    Label(L("action.exportCSV", comment: ""), systemImage: "square.and.arrow.up")
                }
                .disabled(items.isEmpty)
                Button(action: { showAdd = true }) {
                    Label(L("action.add", comment: ""), systemImage: "plus")
                }
            }
            watchlistList
            .overlay {
                if items.isEmpty {
                    Text(L("watchlist.empty", comment: ""))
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
            if SettingsWindowController.pendingAction == .addWatch {
                SettingsWindowController.pendingAction = nil
                showAdd = true
            }
        }
        .sheet(isPresented: $showAdd) {
            WatchEditorSheet(initial: nil, onSaved: {
                showAdd = false
                reload()
                container?.refresher.portfolioDidChange()
            }, onCancel: { showAdd = false })
        }
        .sheet(item: $editing) { existing in
            WatchEditorSheet(initial: existing, onSaved: {
                editing = nil
                reload()
                container?.refresher.portfolioDidChange()
            }, onCancel: { editing = nil })
        }
        .alert(
            String(format: L("delete.confirm.title", comment: ""), deleting?.name ?? ""),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button(L("action.cancel", comment: ""), role: .cancel) { deleting = nil }
            Button(L("action.delete", comment: ""), role: .destructive) {
                if let w = deleting {
                    do { try container?.watchlistRepo.delete(id: w.id) }
                    catch { NSAlert(error: error).runModal(); return }
                    reload()
                    container?.refresher.portfolioDidChange()
                }
                deleting = nil
            }
        } message: {
            Text(L("delete.confirm.body", comment: ""))
        }
    }

    private func reload() {
        items = (try? container?.watchlistRepo.all()) ?? []
    }

    /// 同 PortfolioPane:抛弃 List(macOS 上选中态 + onMove 互相打架),改用
    /// ScrollView + LazyVStack 手撸 + .draggable/.dropDestination。
    private var watchlistList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("").frame(width: 18)
                Text(L("col.symbol", comment: "")).frame(width: 80, alignment: .leading)
                Text(L("col.name", comment: "")).frame(minWidth: 52, maxWidth: .infinity, alignment: .leading)
                Text(L("col.market", comment: "")).frame(width: 56, alignment: .leading)
                Spacer().frame(width: 56)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08))

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, w in
                        watchRow(w, index: index, isAlternate: index.isMultiple(of: 2))
                    }
                }
            }
            .background(Color(NSColor.controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func watchRow(_ w: WatchItem, index: Int, isAlternate: Bool) -> some View {
        let isSelected = selectedID == w.id
        let isDropTarget = dropTargetID == w.id

        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundColor(.secondary.opacity(0.55))
                .frame(width: 18)
                .help(L("action.dragToReorder", comment: ""))
            Text(w.symbol.market == .us ? w.symbol.code.uppercased() : w.symbol.code)
                .monospacedDigit().lineLimit(1).help(w.symbol.code)
                .frame(width: 80, alignment: .leading)
            Text(w.name).help(w.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 52, maxWidth: .infinity, alignment: .leading)
            Text(w.symbol.market.displayName)
                .frame(width: 56, alignment: .leading)
                .foregroundColor(.secondary)
            HStack(spacing: 4) {
                Button { editing = w } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help(L("action.edit", comment: ""))
                Button(role: .destructive) {
                    deleting = w
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            .frame(width: 56)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(rowBackground(isSelected: isSelected, isAlternate: isAlternate))
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { editing = w }
        .onTapGesture { selectedID = w.id }
        .draggable(w.id.uuidString) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                Text(w.name).bold()
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: String.self) { droppedIDs, _ in
            handleDrop(droppedIDs: droppedIDs, ontoIndex: index)
        } isTargeted: { hovering in
            dropTargetID = hovering ? w.id : (dropTargetID == w.id ? nil : dropTargetID)
        }
    }

    private func rowBackground(isSelected: Bool, isAlternate: Bool) -> Color {
        if isSelected { return Color.accentColor.opacity(0.20) }
        return isAlternate ? Color.secondary.opacity(0.05) : Color.clear
    }

    private func handleDrop(droppedIDs: [String], ontoIndex target: Int) -> Bool {
        guard let firstStr = droppedIDs.first,
              let firstID = UUID(uuidString: firstStr),
              let sourceIndex = items.firstIndex(where: { $0.id == firstID }),
              sourceIndex != target else { return false }
        let item = items.remove(at: sourceIndex)
        let insertAt = sourceIndex < target ? target - 1 : target
        items.insert(item, at: insertAt)
        let ids = items.map { $0.id }
        do {
            try container?.watchlistRepo.reorder(ids: ids)
            container?.refresher.revalue()
        } catch {
            reload()
            NSAlert(error: error).runModal()
            return false
        }
        return true
    }

    private func exportCSV() {
        let csv = CSVPortfolioIO.exportWatchlist(items)
        CSVPortfolioIO.presentExportPanel(suggestedName: "panbar-watchlist.csv", content: csv)
    }

    private func importCSV() {
        CSVPortfolioIO.presentImportPanel { text in
            guard let text, let container else { return }
            do {
                let imported = try CSVPortfolioIO.importWatchlist(text)
                guard CSVPortfolioIO.confirm(count: imported.count, preview: imported.map {
                    $0.symbol.description + "  " + $0.name
                }) else { return }
                try container.portfolios.append(watchlist: imported)
                reload()
                container.refresher.portfolioDidChange()
            } catch { NSAlert(error: error).runModal() }
        }
    }
}

private struct WatchEditorSheet: View {
    @Environment(\.container) private var container
    let initial: WatchItem?
    var onSaved: () -> Void
    var onCancel: () -> Void

    @State private var market: Market = .a
    @State private var code: String = ""
    @State private var name: String = ""
    @State private var error: String?

    @StateObject private var searchVM = SymbolSearchViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(initial == nil ? L("watchlist.addTitle", comment: "") : L("watchlist.editTitle", comment: ""))
                .font(.title3)

            SymbolSearchField(vm: searchVM, onPick: { result in
                market = result.symbol.market
                code = result.symbol.code
                name = result.name
            })

            Form {
                Picker(L("col.market", comment: ""), selection: $market) {
                    ForEach(Market.allCases, id: \.self) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                TextField(L("col.symbol", comment: ""), text: $code)
                    .textFieldStyle(.roundedBorder)
                TextField(L("col.name", comment: ""), text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            if let error = error {
                Text(error).foregroundColor(.red).font(.caption)
            }
            HStack {
                Spacer()
                Button(L("action.cancel", comment: ""), action: onCancel)
                Button(L("action.save", comment: ""), action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            prefill()
            searchVM.bind(container?.symbolSearch)
        }
    }

    private func prefill() {
        guard let w = initial else { return }
        market = w.symbol.market
        code = w.symbol.code
        name = w.name
    }

    private func save() {
        guard !code.isEmpty else { error = L("error.codeRequired", comment: ""); return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let sid = SymbolID(code: code, market: market)
        guard sid.isValid else { error = L("store.invalid"); return }
        let item: WatchItem
        if var existing = initial {
            existing.symbol = sid
            existing.name = name.isEmpty ? trimmed : name
            item = existing
        } else {
            item = WatchItem(symbol: sid, name: name.isEmpty ? trimmed : name)
        }
        do {
            try container?.watchlistRepo.upsert(item)
            onSaved()
        } catch {
            self.error = "\(error)"
        }
    }
}
