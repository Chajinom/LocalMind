import Foundation
import CoreDomain

public struct NewsDigestService: Sendable {
    public init() {}

    public func fetchDigest(
        topics: [String],
        country: String = "CO",
        maxItemsPerSection: Int = 4
    ) async -> LiveNewsDigestPayload {
        let cleanedTopics = topics
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let effectiveTopics = Array((cleanedTopics.isEmpty ? ["Actualidad"] : cleanedTopics).prefix(4))
        let edition = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        struct FetchResult: Sendable {
            let index: Int
            let title: String
            let items: [LiveNewsItem]
        }

        let results = await withTaskGroup(of: FetchResult.self) { group in
            for (index, topic) in effectiveTopics.enumerated() {
                group.addTask {
                    let items = await NewsRadarTool.fetchTopicRSSItems(
                        topic: topic,
                        country: edition,
                        allowLottery: false
                    )
                    return FetchResult(index: index, title: topic, items: items)
                }
            }
            var collected: [FetchResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected.sorted { $0.index < $1.index }
        }

        var seenHeadlines: Set<String> = []
        let sections = results.compactMap { result -> LiveNewsSection? in
            var items: [LiveNewsItem] = []
            for item in result.items {
                let key = Self.dedupeKey(for: item.title)
                guard seenHeadlines.insert(key).inserted else { continue }
                items.append(item)
                if items.count >= maxItemsPerSection { break }
            }
            guard !items.isEmpty else { return nil }
            return LiveNewsSection(title: result.title, items: items)
        }

        return LiveNewsDigestPayload(
            country: edition.isEmpty ? "CO" : edition,
            generatedAt: Date(),
            sections: sections
        )
    }

    private static func dedupeKey(for title: String) -> String {
        String(
            title
                .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
                .lowercased()
                .prefix(80)
        )
    }
}
