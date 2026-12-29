import SwiftUI

@MainActor
final class SymbolSearchViewModel: ObservableObject {
    @Published private(set) var query = ""
    @Published private(set) var results: [SymbolSearchResult] = []
    @Published private(set) var loading = false
    @Published private(set) var failed = false

    private var service: SearchProvider?
    private var task: Task<Void, Never>?

    func bind(_ service: SearchProvider?) { self.service = service }

    func updateQuery(_ q: String) {
        task?.cancel()
        task = nil
        query = q
        results = []
        failed = false
        let trimmed = SymbolSearch.normalized(q)
        loading = !trimmed.isEmpty
        guard loading else { return }
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            do {
                guard let service = self.service else { throw ProviderError.empty }
                let hits = try await service.search(trimmed)
                guard !Task.isCancelled, query == q else { return }
                results = hits
            } catch {
                guard !Task.isCancelled, query == q else { return }
                failed = true
            }
            loading = false
        }
    }
}

struct SymbolSearchField: View {
    @ObservedObject var vm: SymbolSearchViewModel
    var onPick: (SymbolSearchResult) -> Void
    @State private var cursor = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SearchBox(
                title: L("search.placeholder"),
                text: Binding(
                    get: { vm.query },
                    set: { value in
                        cursor = 0
                        vm.updateQuery(value)
                    }), loading: vm.loading,
                move: { step in
                    cursor = max(0, min(vm.results.count - 1, cursor + step))
                },
                submit: {
                    if let hit = vm.results[safe: cursor] { pick(hit.symbol) }
                })
            if !vm.results.isEmpty {
                let items = vm.results.map { ChoiceItem(id: $0.symbol, symbol: $0.symbol, name: $0.name) }
                ChoiceRows(items: items, cursor: $cursor, selected: nil) { pick($0.id) }
                    .frame(height: min(180, CGFloat(items.count) * 46 + 8))
            } else if vm.failed {
                HStack {
                    Text(L("control.failed")).font(.caption).foregroundColor(.secondary)
                    Button(L("control.retry")) { vm.updateQuery(vm.query) }.buttonStyle(.link)
                }
            } else if !vm.loading && !SymbolSearch.normalized(vm.query).isEmpty {
                Text(L("search.noResults")).font(.caption).foregroundColor(.secondary)
            }
        }.onDisappear { vm.updateQuery("") }
    }

    private func pick(_ id: SymbolID) {
        guard let hit = vm.results.first(where: { $0.symbol == id }) else { return }
        cursor = 0
        vm.updateQuery("")
        onPick(hit)
    }
}
