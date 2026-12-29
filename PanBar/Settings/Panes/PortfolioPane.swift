import SwiftUI

struct PortfolioColumnWidths {
    let compact: Bool
    let horizontalPadding: CGFloat = 10
    let spacing: CGFloat = 8
    let drag: CGFloat = 18
    let symbol: CGFloat = 62
    let market: CGFloat = 34
    let actions: CGFloat = 44
    let name: CGFloat
    let quantity: CGFloat
    let cost: CGFloat
    let contentWidth: CGFloat

    init(totalWidth: CGFloat, holdings: [Holding], nameHeader: String) {
        let quantityBase: CGFloat = 48
        let costBase: CGFloat = 76
        let flexibleBase = quantityBase + costBase
        let shared = horizontalPadding * 2 + spacing * 4 + drag + actions
        let separate = symbol + market + spacing * 2
        let minimumName: CGFloat = 88
        // Preserve room for actions and numbers before allocating space to names.
        compact = totalWidth < shared + separate + minimumName + flexibleBase
        let controls = shared + (compact ? 0 : separate)
        let available = max(minimumName, totalWidth - controls - flexibleBase)
        if compact {
            name = available
        } else {
            let measured = ([nameHeader] + holdings.map(\.name))
                .map(Self.measuredNameWidth).max() ?? minimumName
            name = min(available, max(minimumName, min(180, totalWidth * 0.32, measured)))
        }
        let fixedWidth = controls + name
        let extraWidth = max(0, totalWidth - fixedWidth - flexibleBase)

        quantity = quantityBase + extraWidth / 2
        cost = costBase + extraWidth / 2
        contentWidth = fixedWidth + flexibleBase + extraWidth
    }

    private static func measuredNameWidth(_ value: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let width = (value as NSString).size(withAttributes: [.font: font]).width
        return ceil(width) + 8
    }
}

struct PortfolioPane: View {
    @Environment(\.container) private var container
    @State private var holdings: [Holding] = []
    @State private var accountNames: [UUID: String] = [:]
    @State private var showAdd: Bool = false
    @State private var editing: Holding?
    @State private var deleting: Holding?
    @State private var selectedID: UUID?
    @State private var dropTargetID: UUID?    // 当前正在被拖入的行 id,用于画 drop indicator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaneToolbar(L("settings.portfolio", comment: "")) {
                Button { SettingsWindowController.shared.show(pane: .accounts) } label: {
                    Image(systemName: "folder.badge.gearshape")
                }.help(L("portfolio.accounts"))
                Button(action: importCSV) {
                    Label(L("action.importCSV", comment: ""), systemImage: "square.and.arrow.down")
                }
                Button(action: exportCSV) {
                    Label(L("action.exportCSV", comment: ""), systemImage: "square.and.arrow.up")
                }
                .disabled(holdings.isEmpty)
                Button(action: { showAdd = true }) {
                    Label(L("action.add", comment: ""), systemImage: "plus")
                }
            }

            holdingsList
                .overlay {
                    if holdings.isEmpty {
                        Text(L("holdings.empty", comment: ""))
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
            switch SettingsWindowController.pendingAction {
            case .addHolding:
                SettingsWindowController.pendingAction = nil
                showAdd = true
            case .editHolding(let id):
                SettingsWindowController.pendingAction = nil
                if let h = holdings.first(where: { $0.id == id }) {
                    editing = h
                }
            default:
                break
            }
        }
        .sheet(isPresented: $showAdd) {
            HoldingEditorSheet(initial: nil, onSaved: {
                showAdd = false
                reload()
                container?.refresher.portfolioDidChange()
            }, onCancel: { showAdd = false })
        }
        .sheet(item: $editing) { existing in
            HoldingEditorSheet(initial: existing, onSaved: {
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
                if let h = deleting {
                    do { try container?.holdingsRepo.delete(id: h.id) }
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
        guard let container else { return }
        do {
            holdings = try container.holdingsRepo.all()
            accountNames = Dictionary(uniqueKeysWithValues: try container.portfolios.accounts().map { ($0.id, $0.name) })
        } catch { NSAlert(error: error).runModal() }
    }

    /// 之前用 SwiftUI List + .onMove + selection 在 macOS 反复踩 bug(选中不高亮、
    /// 第二次拖不动)。改成 ScrollView + LazyVStack 手撸,行为完全自己控制。
    /// 拖拽:.draggable(行 ID)+ .dropDestination(整行作为放置目标)。
    /// 选中:单击置 selectedID,改背景色。
    private var holdingsList: some View {
        GeometryReader { proxy in
            let nameHeader = L("col.name", comment: "")
            let columns = PortfolioColumnWidths(totalWidth: proxy.size.width, holdings: holdings, nameHeader: nameHeader)

            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: columns.spacing) {
                        Text("").frame(width: columns.drag)
                        if columns.compact {
                            Text(L("col.symbol") + " · " + nameHeader)
                                .lineLimit(1).frame(width: columns.name, alignment: .leading)
                        } else {
                            Text(L("col.symbol", comment: "")).frame(width: columns.symbol, alignment: .leading)
                            Text(nameHeader).frame(width: columns.name, alignment: .leading)
                            Text(L("col.market", comment: "")).frame(width: columns.market, alignment: .leading)
                        }
                        Text(L("col.qty", comment: "")).frame(width: columns.quantity, alignment: .trailing)
                        Text(L("col.cost", comment: "")).frame(width: columns.cost, alignment: .trailing)
                        Text("").frame(width: columns.actions)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, columns.horizontalPadding)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.08))

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(holdings.enumerated()), id: \.element.id) { index, h in
                                holdingRow(h, index: index, isAlternate: index.isMultiple(of: 2), columns: columns)
                            }
                        }
                    }
                    .background(Color(NSColor.controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
                }
                .frame(width: columns.contentWidth, height: proxy.size.height, alignment: .topLeading)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .frame(minHeight: 260)
    }

    @ViewBuilder
    private func holdingRow(_ h: Holding, index: Int, isAlternate: Bool, columns: PortfolioColumnWidths) -> some View {
        let code = h.symbol.market == .us ? h.symbol.code.uppercased() : h.symbol.code
        let isSelected = selectedID == h.id
        let isDropTarget = dropTargetID == h.id

        HStack(spacing: columns.spacing) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundColor(.secondary.opacity(0.55))
                .frame(width: columns.drag)
                .help(L("action.dragToReorder", comment: ""))
            if !columns.compact {
                Text(verbatim: code).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.85).help(code)
                    .frame(width: columns.symbol, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 2) {
                if columns.compact {
                    Text(verbatim: code + " · " + h.symbol.market.displayName)
                        .font(.caption).monospacedDigit().foregroundColor(.secondary)
                        .lineLimit(1).help(code)
                }
                Text(verbatim: h.name).help(h.name).lineLimit(1)
                if accountNames.count > 1, let account = accountNames[h.account] {
                    Text(verbatim: account).help(account).font(.caption2)
                        .foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(width: columns.name, alignment: .leading)
            if !columns.compact {
                Text(h.symbol.market.displayName)
                    .lineLimit(1)
                    .frame(width: columns.market, alignment: .leading)
                    .foregroundColor(.secondary)
            }
            Text(quantityText(h.quantity)).help(quantityText(h.quantity))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: columns.quantity, alignment: .trailing)
            Text(h.currency.format(h.costPrice, fractionDigits: 3))
                .help(h.currency.format(h.costPrice, fractionDigits: 3))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: columns.cost, alignment: .trailing)
            HStack(spacing: 4) {
                Button { editing = h } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help(L("action.edit", comment: ""))
                Button(role: .destructive) {
                    deleting = h
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
            .frame(width: columns.actions)
        }
        .padding(.horizontal, columns.horizontalPadding)
        .padding(.vertical, 6)
        .background(rowBackground(isSelected: isSelected, isAlternate: isAlternate))
        .overlay(alignment: .top) {
            if isDropTarget {
                // 拖拽时在目标行顶部画一条蓝色横线作 drop indicator
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { editing = h }
        .onTapGesture { selectedID = h.id }
        .draggable(h.id.uuidString) {
            // 拖拽时的预览(浮起来的那个小卡片)
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                Text(h.name).bold()
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: String.self) { droppedIDs, _ in
            handleDrop(droppedIDs: droppedIDs, ontoIndex: index)
        } isTargeted: { hovering in
            dropTargetID = hovering ? h.id : (dropTargetID == h.id ? nil : dropTargetID)
        }
    }

    private func rowBackground(isSelected: Bool, isAlternate: Bool) -> Color {
        if isSelected { return Color.accentColor.opacity(0.20) }
        return isAlternate ? Color.secondary.opacity(0.05) : Color.clear
    }

    private func quantityText(_ value: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 6
        return formatter.string(from: NSDecimalNumber(decimal: value)) ?? NSDecimalNumber(decimal: value).stringValue
    }

    /// 把 droppedIDs(UUID string)对应的行移到 ontoIndex 位置,持久化新 sortOrder。
    private func handleDrop(droppedIDs: [String], ontoIndex target: Int) -> Bool {
        guard let firstStr = droppedIDs.first,
              let firstID = UUID(uuidString: firstStr),
              let sourceIndex = holdings.firstIndex(where: { $0.id == firstID }),
              sourceIndex != target else { return false }
        let item = holdings.remove(at: sourceIndex)
        // 移除后,target 索引可能因为前面少了一个元素需要回退一位
        let insertAt = sourceIndex < target ? target - 1 : target
        holdings.insert(item, at: insertAt)
        let ids = holdings.map { $0.id }
        do {
            try container?.holdingsRepo.reorder(ids: ids)
            container?.refresher.revalue()
        } catch {
            reload()
            NSAlert(error: error).runModal()
            return false
        }
        return true
    }

    private func exportCSV() {
        let csv = CSVPortfolioIO.exportHoldings(holdings)
        CSVPortfolioIO.presentExportPanel(suggestedName: "panbar-holdings.csv", content: csv)
    }

    private func importCSV() {
        CSVPortfolioIO.presentImportPanel { text in
            guard let text, let container else { return }
            do {
                let imported = try CSVPortfolioIO.importHoldings(text)
                guard CSVPortfolioIO.confirm(count: imported.count, preview: imported.map {
                    $0.symbol.description + "  " + $0.name
                }) else { return }
                try container.portfolios.append(holdings: imported)
                reload()
                container.refresher.portfolioDidChange()
            } catch { NSAlert(error: error).runModal() }
        }
    }
}

struct HoldingEditorSheet: View {
    @Environment(\.container) private var container
    let initial: Holding?
    var onSaved: () -> Void
    var onCancel: () -> Void

    @State private var market: Market = .a
    @State private var accounts: [Portfolio] = []
    @State private var account = Portfolio.defaultID
    @State private var code: String = ""
    @State private var name: String = ""
    @State private var quantity: String = ""
    @State private var costPrice: String = ""
    @State private var assetClass = AssetClass.other
    @State private var industry = ""
    @State private var error: String?

    @StateObject private var searchVM = SymbolSearchViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(initial == nil ? L("holdings.addTitle", comment: "") : L("holdings.editTitle", comment: ""))
                .font(.title3.bold())

            SymbolSearchField(vm: searchVM, onPick: { result in
                market = result.symbol.market
                code = result.symbol.code
                name = result.name
            })

            Form {
                Picker(L("portfolio.account"), selection: $account) {
                    ForEach(accounts) { item in Text(item.name).tag(item.id) }
                }
                Picker(L("col.market", comment: ""), selection: $market) {
                    ForEach(Market.allCases, id: \.self) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                TextField(L("col.symbol", comment: ""), text: $code)
                    .textFieldStyle(.roundedBorder)
                TextField(L("col.name", comment: ""), text: $name)
                    .textFieldStyle(.roundedBorder)
                Picker(L("assets.class"), selection: $assetClass) {
                    ForEach(AssetClass.securities) { Text($0.title).tag($0) }
                }
                TextField(L("performance.industry"), text: $industry)
                TextField(L("col.qty", comment: ""), text: $quantity)
                    .textFieldStyle(.roundedBorder)
                TextField(L("col.cost", comment: ""), text: $costPrice)
                    .textFieldStyle(.roundedBorder)
            }

            if let error = error {
                Text(error).foregroundColor(.red).font(.caption)
            }

            EditorActions(cancel: onCancel, save: save)
        }
        .panBarControls()
        .padding(PaneMetrics.inset)
        .frame(width: 460)
        .onAppear {
            prefill()
            searchVM.bind(container?.symbolSearch)
        }
    }

    private func prefill() {
        accounts = (try? container?.portfolios.accounts()) ?? []
        account = initial?.account ?? container?.refresher.snapshot.portfolioID ?? Portfolio.defaultID
        guard let h = initial else { return }
        market = h.symbol.market
        code = h.symbol.code
        name = h.name
        quantity = "\(h.quantity)"
        costPrice = "\(h.costPrice)"
        assetClass = h.assetClass ?? .other
        industry = h.industry ?? ""
    }

    private func save() {
        guard !code.isEmpty else { error = L("error.codeRequired", comment: ""); return }
        guard let qty = MarketNumber.parse(quantity), qty > 0 else {
            error = L("error.qtyInvalid", comment: ""); return
        }
        guard let cost = MarketNumber.parse(costPrice), cost > 0 else {
            error = L("error.costInvalid", comment: ""); return
        }
        let sid = SymbolID(code: code, market: market)
        guard sid.isValid else { error = L("store.invalid"); return }
        let holding: Holding
        if var existing = initial {
            existing.portfolioID = account
            existing.symbol = sid
            existing.name = name.isEmpty ? code : name
            existing.quantity = qty
            existing.costPrice = cost
            existing.currency = sid.market.defaultCurrency
            holding = existing
        } else {
            holding = Holding(
                portfolioID: account,
                symbol: sid,
                name: name.isEmpty ? code : name,
                quantity: qty,
                costPrice: cost
            )
        }
        do {
            var updated = holding
            let label = industry.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.assetClass = assetClass == .other ? nil : assetClass
            updated.industry = label.isEmpty ? nil : String(label.prefix(40))
            try container?.holdingsRepo.upsert(updated, editing: initial)
            onSaved()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
