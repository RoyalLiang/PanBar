import SwiftUI

/// Match the horizontal margin of a grouped macOS form in custom panes.
enum PaneMetrics {
    static let inset: CGFloat = 20
    static let maxWidth: CGFloat = 820
}

struct SettingsControlRow<Controls: View>: View {
    let title: String
    let controls: Controls

    init(_ title: String, @ViewBuilder controls: () -> Controls) {
        self.title = title
        self.controls = controls()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            Text(verbatim: title).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Spacer(minLength: 12)
            HStack(alignment: .center, spacing: 6) { controls }
        }
        .frame(maxWidth: .infinity, minHeight: 24)
    }
}

/// Allow translated buttons to use a second row instead of clipping their titles.
struct AdaptiveActions<Actions: View>: View {
    @ViewBuilder let actions: Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions }.fixedSize()
            VStack(alignment: .leading, spacing: 8) { actions }
        }
    }
}

struct PaneToolbar<Actions: View>: View {
    let title: String
    let actions: Actions

    init(_ title: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    private var heading: some View {
        Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                heading.fixedSize()
                Spacer(minLength: 8)
                HStack(spacing: 8) { actions }.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                heading
                HStack(spacing: 8) { actions }.labelStyle(.titleOnly)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EditorActions: View {
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            Button(L("action.cancel"), action: cancel).keyboardShortcut(.cancelAction)
            Button(L("action.save"), action: save).keyboardShortcut(.defaultAction)
        }
    }
}

extension View {
    /// Use the same choices and binding when a segmented control can't fit.
    func adaptiveSegments() -> some View {
        ViewThatFits(in: .horizontal) {
            self.pickerStyle(.segmented)
            self.pickerStyle(.menu)
        }
    }

    /// Use native keyboard behaviour, accent colour and accessibility sizing.
    /// Individual segmented pickers and multi-select checkboxes retain their style.
    func panBarControls() -> some View {
        pickerStyle(.menu)
            .toggleStyle(.switch)
            .controlSize(.regular)
            .textFieldStyle(.roundedBorder)
            .tint(.accentColor)
    }

    func controlSurface(active: Bool = false) -> some View {
        modifier(ControlSurface(active: active))
    }
}

private struct ControlSurface: ViewModifier {
    var active: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let weight = contrast == .increased ? 0.65 : (hovered ? 0.36 : 0.17)
        return
            content
            .padding(.horizontal, 9)
            .frame(minHeight: 30)
            .background(outline.fill(Color(nsColor: .textBackgroundColor)))
            .overlay(
                outline.strokeBorder(
                    active ? Color.accentColor : Color.primary.opacity(weight),
                    lineWidth: active || contrast == .increased ? 2 : 1
                )
                .allowsHitTesting(false)
            )
            .opacity(enabled ? 1 : 0.55)
            .contentShape(outline)
            .onHover { hovered = $0 }
    }
}

struct SearchBox: View {
    let title: String
    @Binding var text: String
    var loading = false
    var autofocus = false
    var move: ((Int) -> Void)?
    var submit: (() -> Void)?
    var close: (() -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(focused ? Color.accentColor : .secondary).accessibilityHidden(true)
            TextField(title, text: $text, prompt:Text(verbatim:title))
                .textFieldStyle(.plain).labelsHidden().focused($focused)
                .accessibilityLabel(Text(title))
                .onSubmit { submit?() }
                .onMoveCommand { command in
                    if command == .up { move?(-1) }
                    if command == .down { move?(1) }
                }
                .onExitCommand {
                    if text.isEmpty { close?() } else { text = "" }
                }
            if loading {
                ProgressView().controlSize(.small).fixedSize().accessibilityLabel(Text(L("loading")))
            }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain).help(L("control.clear")).accessibilityLabel(Text(L("control.clear")))
            }
        }
        .controlSurface(active: focused)
        .onAppear { if autofocus { focused = true } }
    }
}

/// Keep a stable instrument/holding ID even if several rows have the same name.
struct ChoiceItem<Key: Hashable>: Identifiable {
    let id: Key
    let symbol: SymbolID
    let name: String
    var detail: String = ""
    var title: String { symbol.code + "  " + name }
    func matches(_ text: String) -> Bool {
        SymbolSearch.matches(text, symbol: symbol, name: name)
    }
}

struct ChoiceRows<Key: Hashable>: View {
    let items: [ChoiceItem<Key>]
    @Binding var cursor: Int
    let selected: Key?
    let pick: (ChoiceItem<Key>) -> Void
    @State private var hover: Key?

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            pick(item)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: item.name.isEmpty ? item.symbol.code : item.name)
                                        .font(.body.weight(.medium)).lineLimit(1)
                                    Text(
                                        verbatim: item.symbol.code
                                            + (item.detail.isEmpty ? "" : "  ·  " + item.detail)
                                    )
                                    .monospacedDigit().font(.caption).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(item.symbol.market.displayName).fixedSize().font(.caption.weight(.medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                                if selected == item.id {
                                    Image(systemName: "checkmark").foregroundColor(.accentColor)
                                }
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6).fill(
                                    cursor == index
                                        ? Color.accentColor.opacity(0.16)
                                        : Color.primary.opacity(hover == item.id ? 0.07 : 0))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(item.id)
                        .onHover { if $0 { hover = item.id } else if hover == item.id { hover = nil } }
                        .accessibilityAddTraits(selected == item.id ? .isSelected : [])
                    }
                }.padding(4)
            }
            .onChange(of: cursor) { index in
                if let item = items[safe: index] { reader.scrollTo(item.id) }
            }
            .onAppear { if let selected { reader.scrollTo(selected, anchor: .center) } }
        }
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

struct SearchableChoice<Key: Hashable>: View {
    let title: String
    let items: [ChoiceItem<Key>]
    @Binding var selection: Key?
    var emptyTitle: String?
    @State private var open = false
    @State private var text = ""
    @State private var cursor = 0

    private var current: ChoiceItem<Key>? { items.first { $0.id == selection } }

    var body: some View {
        Button {
            text = ""
            cursor = items.firstIndex { $0.id == selection } ?? 0
            open = true
        } label: {
            HStack(spacing: 6) {
                if let current {
                    Text(current.symbol.market.displayName).fixedSize().font(.caption).foregroundColor(.secondary)
                    Text(verbatim: current.title).lineLimit(1).layoutPriority(1)
                    if !current.detail.isEmpty {
                        Text(verbatim: current.detail).foregroundColor(.secondary).lineLimit(1)
                    }
                } else {
                    Text(emptyTitle ?? title).lineLimit(1).foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    .fixedSize().accessibilityHidden(true)
            }.controlSurface(active: open)
        }
        .buttonStyle(.plain).accessibilityLabel(Text(title))
        .accessibilityValue(Text(current?.title ?? emptyTitle ?? title))
        .help(current.map { $0.title + "  " + $0.detail } ?? emptyTitle ?? title)
        .popover(isPresented: $open) {
            let hits = items.filter { $0.matches(text) }
            VStack(alignment: .leading, spacing: 8) {
                SearchBox(
                    title: L("control.filter"), text: $text, autofocus: true,
                    move: { step in
                        cursor = max(0, min(hits.count - 1, cursor + step))
                    },
                    submit: {
                        if let hit = hits[safe: cursor] { choose(hit.id) }
                    }, close: { open = false }
                )
                .onChange(of: text) { _ in cursor = 0 }
                if let emptyTitle { Button(emptyTitle) { choose(nil) }.buttonStyle(.link) }
                if hits.isEmpty {
                    Text(L("search.noResults")).foregroundColor(.secondary).padding(8)
                } else {
                    ChoiceRows(items: hits, cursor: $cursor, selected: selection) { choose($0.id) }
                        .frame(height: min(260, CGFloat(hits.count) * 46 + 8))
                }
            }.padding(10).frame(width: 320)
        }
    }

    private func choose(_ key: Key?) {
        selection = key
        open = false
    }
}
