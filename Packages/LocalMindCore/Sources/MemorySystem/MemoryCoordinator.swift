import Foundation
import CoreDomain
import PersistenceStore

/// Orchestrates LocalMind's 3-Tier Living Memory:
/// - Tier 1: Core Identity & Pinned Profile (always in system prompt, ~500 tokens max)
/// - Tier 2: Hierarchical Semantic + Lexical Memory Bank (hybrid RRF auto-recall + autonomous tools)
/// - Tier 3: Rolling Conversation Context Compactor & Passive High-Signal Fact Extractor
public actor MemoryCoordinator {

    nonisolated public let repository: MemoryRepository
    private let maxRecentMessagesAfterCompaction: Int
    private let compactionMessageThreshold: Int
    private let compactionCharThreshold: Int

    public init(
        repository: MemoryRepository,
        maxRecentMessagesAfterCompaction: Int = 8,
        compactionMessageThreshold: Int = 14,
        compactionCharThreshold: Int = 16_000
    ) {
        self.repository = repository
        self.maxRecentMessagesAfterCompaction = maxRecentMessagesAfterCompaction
        self.compactionMessageThreshold = compactionMessageThreshold
        self.compactionCharThreshold = compactionCharThreshold
    }

    // MARK: - Context Assembly (Tier 1 + Tier 2 Auto-Recall + Tier 3 Compaction)

    public struct AssembledMemoryContext: Sendable {
        public var systemContextBlock: String
        public var compactedHistory: [ChatMessage]
        public var recalledMemories: [MemoryItem]
        public var coreMemoriesCount: Int
        public var didCompact: Bool
    }

    public func assembleContext(
        conversationID: UUID?,
        history: [ChatMessage]
    ) async throws -> AssembledMemoryContext {
        // 1. Tier 1: Core Identity & Pinned Memories
        let coreItems = (try? await repository.coreTier1Memories(limit: 16)) ?? []
        let coreIDs = Set(coreItems.map(\.id))

        // 2. Tier 2: Auto-Recall based on the latest user message
        let latestUserText = history.last(where: { $0.role == .user })?.content ?? ""
        var recalled: [MemoryItem] = []
        if !latestUserText.isEmpty {
            let searchHits = (try? await repository.search(query: latestUserText, limit: 6)) ?? []
            recalled = searchHits
                .map(\.item)
                .filter { !coreIDs.contains($0.id) }
        }

        // 3. Tier 3: Rolling Conversation Compaction
        let (compactedHistory, summaryText, didCompact) = try await compactHistoryIfNeeded(
            conversationID: conversationID,
            history: history
        )

        var blocks: [String] = []
        if !coreItems.isEmpty {
            blocks.append(Self.formatTier1Block(coreItems))
        }
        if !recalled.isEmpty {
            blocks.append(Self.formatTier2RecallBlock(recalled))
        }
        if let summaryText, !summaryText.isEmpty {
            blocks.append(
                """
                [RESUMEN DE CONTEXTO ANTERIOR EN ESTA CONVERSACIÓN — NIVEL 3]
                \(summaryText)
                """
            )
        }

        return AssembledMemoryContext(
            systemContextBlock: blocks.joined(separator: "\n\n"),
            compactedHistory: compactedHistory,
            recalledMemories: recalled,
            coreMemoriesCount: coreItems.count,
            didCompact: didCompact
        )
    }

    // MARK: - Tier 3 Compaction Logic

    private func compactHistoryIfNeeded(
        conversationID: UUID?,
        history: [ChatMessage]
    ) async throws -> (messages: [ChatMessage], summaryText: String?, didCompact: Bool) {
        let nonSystem = history.filter { $0.role != .system }
        let totalChars = nonSystem.reduce(0) { $0 + $1.content.count }

        let existingSummary = if let conversationID {
            try? await repository.summary(for: conversationID)
        } else {
            nil as ConversationSummary?
        }

        guard nonSystem.count > compactionMessageThreshold || totalChars > compactionCharThreshold else {
            return (nonSystem, existingSummary?.summaryText, false)
        }

        let keepCount = min(maxRecentMessagesAfterCompaction, nonSystem.count)
        let olderSlice = Array(nonSystem.dropLast(keepCount))
        let recentSlice = Array(nonSystem.suffix(keepCount))

        let condensedOlder = Self.condenseMessagesDeterministically(
            olderSlice,
            previousSummary: existingSummary?.summaryText
        )

        if let conversationID {
            let summary = ConversationSummary(
                conversationID: conversationID,
                summaryText: condensedOlder,
                compactedMessageCount: olderSlice.count
            )
            try? await repository.upsertSummary(summary)
        }

        return (recentSlice, condensedOlder, true)
    }

    static func condenseMessagesDeterministically(
        _ messages: [ChatMessage],
        previousSummary: String?
    ) -> String {
        var bullets: [String] = []
        if let prev = previousSummary, !prev.isEmpty {
            bullets.append(prev)
        }
        for msg in messages {
            let clean = msg.content
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let prefix = msg.role == .user ? "Usuario" : (msg.role == .assistant ? "Asistente" : "Herramienta")
            let snippet = String(clean.prefix(220))
            bullets.append("• \(prefix): \(snippet)\(clean.count > 220 ? "…" : "")")
        }
        let joined = bullets.suffix(18).joined(separator: "\n")
        return String(joined.suffix(2400))
    }

    // MARK: - Passive High-Signal Fact Capture (Helps even tiny 3B-4B models remember!)

    /// Inspects user messages for explicit high-signal memory declarations
    /// (e.g. "me llamo...", "recuerda que...", "estoy trabajando en...", "prefiero...")
    /// and stores them if the model didn't already invoke `memory_save` in the same turn.
    @discardableResult
    public func captureExplicitUserFactsIfNeeded(
        userText: String,
        conversationID: UUID?,
        modelAlreadyCalledMemoryTool: Bool
    ) async -> [MemoryItem] {
        guard !modelAlreadyCalledMemoryTool else { return [] }
        let extracted = Self.detectExplicitFacts(in: userText, conversationID: conversationID)
        var saved: [MemoryItem] = []
        for candidate in extracted {
            if let result = try? await repository.save(candidate, supersedeSimilar: true) {
                saved.append(result.saved)
            }
        }
        return saved
    }

    static func detectExplicitFacts(in text: String, conversationID: UUID?) -> [MemoryItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.count <= 600 else { return [] }
        let lower = trimmed.lowercased()

        var items: [MemoryItem] = []

        // 1. Explicit "Recuerda que..." / "Remember that..." / "No olvides que..."
        let rememberPrefixes = [
            "recuerda que ", "recuerda siempre que ", "no olvides que ",
            "guarda en tu memoria que ", "remember that ", "please remember that "
        ]
        for prefix in rememberPrefixes {
            if let range = lower.range(of: prefix) {
                let fact = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if fact.count >= 5 {
                    let isProject = fact.lowercased().contains("proyecto") || fact.lowercased().contains("app")
                    let category: MemoryCategory = isProject ? .project : .preferences
                    items.append(
                        MemoryItem(
                            path: category.defaultPathPrefix,
                            category: category,
                            title: String(fact.prefix(48)),
                            content: fact,
                            importance: 5,
                            isPinned: true,
                            sourceConversationID: conversationID
                        )
                    )
                    return items
                }
            }
        }

        // 2. Identity declarations ("Me llamo ...", "Mi nombre es ...", "My name is ...")
        let namePatterns = [
            #"(?:me llamo|mi nombre es|my name is)\s+([A-Za-zÁÉÍÓÚáéíóúÑñ0-9_ -]{2,35})"#,
        ]
        for pattern in namePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               let range = Range(match.range(at: 1), in: trimmed) {
                let rawName = String(trimmed[range])
                    .components(separatedBy: CharacterSet(charactersIn: ".,;!\n"))
                    .first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if rawName.count >= 2 {
                    items.append(
                        MemoryItem(
                            path: "/user/identity",
                            category: .identity,
                            title: "Nombre del usuario",
                            content: "El usuario se llama \(rawName). Contexto original: \(trimmed)",
                            importance: 5,
                            isPinned: true,
                            sourceConversationID: conversationID
                        )
                    )
                    break
                }
            }
        }

        return items
    }

    // MARK: - Prompt Formatting

    private static func shortDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    private static func formatTier1Block(_ items: [MemoryItem]) -> String {
        var lines: [String] = [
            "[MEMORIA NUCLEAR DEL USUARIO — NIVEL 1 (Hechos permanentes sobre quién es, sus proyectos y preferencias)]"
        ]
        for item in items {
            lines.append("- [\(item.path) · \(shortDate(item.updatedAt))] \(item.title): \(item.content)")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatTier2RecallBlock(_ items: [MemoryItem]) -> String {
        var lines: [String] = [
            "[RECUERDOS RELEVANTES RECUPERADOS AUTOMÁTICAMENTE — NIVEL 2]"
        ]
        for item in items {
            lines.append("- [\(item.path) · \(shortDate(item.updatedAt)) · id:\(item.id.uuidString.prefix(8))] \(item.title): \(item.content)")
        }
        return lines.joined(separator: "\n")
    }
}
