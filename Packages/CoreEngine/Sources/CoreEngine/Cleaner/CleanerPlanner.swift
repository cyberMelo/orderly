import Foundation

/// Trasforma le voci scelte in un piano: tutto va nel Cestino ed è ripristinabile.
public enum CleanerPlanner {
    public static func plan(_ results: [CleanerResult], excludingItems excluded: Set<URL> = []) -> ExecutionPlan {
        let items = results.flatMap { result in
            result.items.filter { !excluded.contains($0.url) }.map { item in
                ExecutionItem(
                    source: item.url, action: .trash, sizeInBytes: item.sizeInBytes,
                    risk: result.target.category.risk, reason: result.target.title
                )
            }
        }
        let titles = results.map(\.target.title)
        let detail = titles.prefix(3).joined(separator: ", ") + (titles.count > 3 ? " e altre \(titles.count - 3)" : "")
        return ExecutionPlan(module: .cleaner, title: "Pulizia: \(items.count) elementi", detail: detail, items: items)
    }

    /// Voci da selezionare con "Seleziona solo consigliati".
    public static func recommended(_ results: [CleanerResult]) -> Set<String> {
        Set(results.filter { $0.target.category == .safe && !$0.target.manualOnly && !$0.items.isEmpty }.map(\.id))
    }
}
