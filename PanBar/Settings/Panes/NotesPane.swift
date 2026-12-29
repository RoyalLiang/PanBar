import SwiftUI

private struct NoteDraft: Identifiable {
    let note: DecisionNote
    let original: DecisionNote?
    var id: UUID { note.id }
}

struct NotesPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var notes: [DecisionNote] = []
    @State private var accounts: [UUID: String] = [:]
    @State private var editing: NoteDraft?
    @State private var removing: DecisionNote?
    @State private var errorText: String?
    @State private var filter = 0
    @State private var all = false
    @State private var query = ""

    private var scope: UUID? { refresher.snapshot.portfolioID }
    private func visible(_ note: DecisionNote) -> Bool {
        guard filter == 0 || (filter == 1 && note.due(at: Date())) || (filter == 2 && note.completed != nil) else {
            return false
        }
        return query.isEmpty || [note.text, note.outcome, note.evidence ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        Form {
            Section(L("notes.title")) {
                HStack {
                    if let container { PortfolioSelector(container: container) }
                    Spacer()
                    Button(L("notes.new")) {
                        let note = DecisionNote(scope: scope, market: navigation.reviewSelection.market, now: Date())
                        editing = NoteDraft(note: note, original: nil)
                    }
                }
                Text(L("notes.local")).font(.caption).foregroundColor(.secondary)
                Toggle(L("notes.allScopes"), isOn: $all).onChange(of: all) { _ in load() }
                Picker(L("notes.filter"), selection: $filter) {
                    Text(L("notes.all")).tag(0)
                    Text(L("notes.due")).tag(1)
                    Text(L("notes.done")).tag(2)
                }.adaptiveSegments()
                SearchBox(title: L("notes.find"), text: $query)
                if let errorText { Text(errorText).foregroundColor(.red) }
            }
            Section {
                if !notes.contains(where: visible) { Text(L("notes.empty")).foregroundColor(.secondary) }
                ForEach(notes.filter(visible)) { note in row(note) }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            load()
            if let seed = navigation.noteSeed, seed.scope == scope { editing = NoteDraft(note: seed, original: nil) }
            navigation.noteSeed = nil
        }
        .sheet(item: $editing) { item in
            DecisionEditor(note: item.note, original: item.original) {
                editing = nil
                load()
            }
        }
        .alert(item: $removing) { note in
            SwiftUI.Alert(title: Text(L("notes.remove")), primaryButton: .destructive(Text(L("action.delete"))) {
                guard !refresher.privacyHidden else { return }
                do { try container?.portfolios.removeNote(note); load() }
                catch { errorText = error.localizedDescription }
            }, secondaryButton: .cancel())
        }
    }

    private func row(_ note: DecisionNote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if note.completed != nil { Text(L("notes.done")).foregroundColor(.green) }
                else if note.due(at: Date()) { Text(L("notes.due")).foregroundColor(.orange) }
                else { Text(L("notes.planned")) }
                Text(note.followUp.formatted()).font(.caption)
                Spacer()
                Button(L("action.edit")) { editing = NoteDraft(note: note, original: note) }
                Button(L("action.delete"), role: .destructive) { removing = note }
            }
            if all {
                Text(note.scope.map { accounts[$0] ?? String($0.uuidString.prefix(8)) } ?? L("portfolio.all"))
                    .font(.caption)
            }
            if let evidence = note.evidence { Text(verbatim: evidence).font(.caption).foregroundColor(.secondary) }
            Text(verbatim: note.text).lineLimit(4)
            if !note.outcome.isEmpty { Text(verbatim: note.outcome).foregroundColor(.secondary).lineLimit(3) }
        }
    }

    private func load() {
        guard let repo = container?.portfolios else { return }
        do {
            accounts = Dictionary(uniqueKeysWithValues: try repo.accounts().map { ($0.id, $0.name) })
            notes = try repo.notes(scope: scope, includeOtherScopes: all)
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }
}

struct DecisionEditor: View {
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State var note: DecisionNote
    let original: DecisionNote?
    let saved: () -> Void
    @State private var after = 5
    @State private var problem: String?
    private enum Field { case plan, result }
    @FocusState private var focused: Field?

    private func editor(_ text: Binding<String>, _ field: Field, height: CGFloat) -> some View {
        TextEditor(text: text)
            .focused($focused, equals: field)
            .accessibilityLabel(Text(field == .plan ? L("notes.plan") : L("notes.result")))
            .scrollContentBackground(.hidden)
            .padding(.vertical, 6)
            .frame(height: height)
            .controlSurface(active: focused == field)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("notes.title") + " · " + note.created.formatted()).font(.headline)
            if let evidence = note.evidence { Text(verbatim: evidence).font(.caption).foregroundColor(.secondary) }
            Text(L("notes.plan"))
            editor($note.text, .plan, height: 80)
            HStack {
                Picker(L("performance.market"), selection: $note.market) {
                    ForEach(Market.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.disabled(original != nil)
                if original == nil {
                    Picker(L("notes.after"), selection: $after) {
                        ForEach([1, 3, 5, 10, 20, 60], id: \.self) { n in Text(String(n)).tag(n) }
                    }
                }
            }
            LabeledContent(L("notes.date"), value: note.followUp.formatted())
            if note.provisional { Text(L("history.unknown")).font(.caption).foregroundColor(.orange) }
            Text(L("notes.result"))
            editor($note.outcome, .result, height: 70)
            Toggle(L("notes.mark"), isOn: Binding(get: { note.completed != nil }, set: { note.completed = $0 ? Date() : nil }))
            if let problem { Text(problem).foregroundColor(.red).font(.caption) }
            Text(L("notes.require")).font(.caption).foregroundColor(.secondary)
            HStack {
                Spacer()
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("action.save")) {
                    guard !refresher.privacyHidden, let repo = container?.portfolios else { return }
                    do { try repo.saveNote(note, replacing: original); saved() }
                    catch { problem = error.localizedDescription }
                }.disabled(!note.valid).keyboardShortcut(.defaultAction)
            }
        }.panBarControls().padding(PaneMetrics.inset).frame(width: 490)
        .onChange(of: after) { _ in note.schedule(after: after, from: note.created) }
        .onChange(of: note.market) { _ in note.schedule(after: after, from: note.created) }
        .onChange(of: refresher.privacyHidden) { hide in if hide { dismiss() } }
    }
}
