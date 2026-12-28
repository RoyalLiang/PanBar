import Foundation

/// Selection is independent of network success. Keep a slot even when a feed
/// omits a pinned index. The stock limit applies after deduplication and ordering.
struct TickerSelection {
    let openMarkets: Set<Market>

    func indices(_ ids: Set<String>) -> [IndexDescriptor] {
        ordered(IndexCatalog.all.filter { ids.contains($0.id) }, market: \.market)
    }

    func stocks(_ symbols: [SymbolID], limit: Int) -> [SymbolID] {
        var seen = Set<SymbolID>()
        let unique = symbols.filter { seen.insert($0).inserted }
        return Array(ordered(unique, market: \.market).prefix(max(0, limit)))
    }

    private func ordered<T>(_ items: [T], market: KeyPath<T, Market>) -> [T] {
        guard !openMarkets.isEmpty else { return items }
        return items.filter { openMarkets.contains($0[keyPath: market]) } +
            items.filter { !openMarkets.contains($0[keyPath: market]) }
    }
}
