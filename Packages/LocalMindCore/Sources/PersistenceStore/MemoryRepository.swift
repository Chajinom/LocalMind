import Foundation
import CoreDomain

/// Stores and retrieves hierarchical user memories with hybrid FTS5 (BM25) + Vector Cosine RRF search
/// and automatic anti-contradiction superseding (`superseded_by_id`).
public actor MemoryRepository {
    private let db: SQLDatabase
    private let embedder = LocalEmbeddingEngine()
    private var neuralEmbedder: (any NeuralEmbeddingProvider)?

    public init(db: SQLDatabase) {
        self.db = db
    }

    /// Injects the neural embedding backend (EmbeddingGemma). When present and usable,
    /// new vectors are 768-dim semantic embeddings; legacy 384-dim lexical vectors simply
    /// score 0 in cosine comparison until `reembedAllWithNeural()` migrates them.
    public func setNeuralEmbedder(_ provider: (any NeuralEmbeddingProvider)?) {
        neuralEmbedder = provider
    }

    /// Embeds stored content with the neural backend when available, else the zero-cost lexical engine.
    /// Uses the DOCUMENT prompt format: memories are retrievable content, not queries.
    private func embedForStorage(_ text: String, title: String? = nil) async -> [Float] {
        if let neural = neuralEmbedder, await neural.isUsable(),
           let vecs = try? await neural.embedDocuments([(text: text, title: title)]),
           let first = vecs.first {
            return first
        }
        return embedder.embed(text)
    }

    /// Embeds a search query with the neural backend when available.
    /// Uses the QUERY prompt format, asymmetric counterpart of `embedForStorage`.
    private func embedForQuery(_ text: String) async -> [Float] {
        if let neural = neuralEmbedder, await neural.isUsable(),
           let vec = try? await neural.embedQuery(text) {
            return vec
        }
        return embedder.embed(text)
    }

    public static func open(at url: URL) throws -> MemoryRepository {
        let db = SQLDatabase(url: url)
        try db.open()
        try Migrations.apply(db: db)
        return MemoryRepository(db: db)
    }

    // MARK: - Save & Anti-Contradiction Superseding

    /// Saves a memory item. If an active memory under the same path has an identical title
    /// or high semantic similarity (> 0.86), the older memory is marked `superseded_by_id = new.id`
    /// so outdated facts never contradict new ones while preserving historical lineage.
    @discardableResult
    public func save(_ item: MemoryItem, supersedeSimilar: Bool = true) async throws -> (saved: MemoryItem, supersededIDs: [UUID]) {
        let vector = await embedForStorage("\(item.title) \(item.content)", title: item.title)
        let blob = LocalEmbeddingEngine.pack(vector)
        var supersededIDs: [UUID] = []

        if supersedeSimilar {
            let candidates = try activeMemories(underPathPrefix: item.path)
            for existing in candidates where existing.id != item.id {
                let sameTitle = existing.title.caseInsensitiveCompare(item.title) == .orderedSame
                let existingVec = try fetchEmbedding(for: existing.id)
                let similarity = existingVec.map { LocalEmbeddingEngine.cosineSimilarity(vector, $0) } ?? 0
                if sameTitle || similarity > 0.86 {
                    try markSuperseded(oldID: existing.id, byNewID: item.id)
                    supersededIDs.append(existing.id)
                }
            }
        }

        try db.execute(
            """
            INSERT INTO memory_item (
                id, path, category, title, content, importance, is_pinned,
                superseded_by_id, source_conversation_id, embedding_blob,
                created_at, updated_at, last_accessed_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                path=excluded.path,
                category=excluded.category,
                title=excluded.title,
                content=excluded.content,
                importance=excluded.importance,
                is_pinned=excluded.is_pinned,
                superseded_by_id=excluded.superseded_by_id,
                embedding_blob=excluded.embedding_blob,
                updated_at=excluded.updated_at;
            """,
            params: [
                item.id, item.path, item.category.rawValue, item.title, item.content,
                item.importance, item.isPinned ? 1 : 0, item.supersededByID,
                item.sourceConversationID, blob, item.createdAt, item.updatedAt, item.lastAccessedAt
            ]
        )

        try syncFTS(for: item)
        return (item, supersededIDs)
    }

    public func replace(idOrTitle: String, newTitle: String?, newContent: String, newImportance: Int? = nil) async throws -> MemoryItem? {
        guard let target = try findActive(byIDOrTitle: idOrTitle) else { return nil }
        let updated = MemoryItem(
            path: target.path,
            category: target.category,
            title: newTitle ?? target.title,
            content: newContent,
            importance: newImportance ?? target.importance,
            isPinned: target.isPinned,
            sourceConversationID: target.sourceConversationID
        )
        _ = try await save(updated, supersedeSimilar: false)
        try markSuperseded(oldID: target.id, byNewID: updated.id)
        return updated
    }

    public func togglePin(id: UUID) throws {
        try db.execute(
            "UPDATE memory_item SET is_pinned = CASE WHEN is_pinned=1 THEN 0 ELSE 1 END, updated_at=? WHERE id=?;",
            params: [Date(), id]
        )
    }

    public func delete(id: UUID) throws {
        try db.execute("DELETE FROM memory_fts WHERE memory_id=?;", params: [id.uuidString])
        try db.execute("DELETE FROM memory_item WHERE id=?;", params: [id])
    }

    public func delete(byIDOrTitle key: String) throws -> Bool {
        guard let item = try findActive(byIDOrTitle: key) else { return false }
        try delete(id: item.id)
        return true
    }

    // MARK: - Queries & Tier 1 Core Profile

    public func allActive(category: MemoryCategory? = nil) throws -> [MemoryItem] {
        let rows: [[String: SQLColumn]]
        if let category {
            rows = try db.query(
                """
                SELECT * FROM memory_item
                WHERE superseded_by_id IS NULL AND category=?
                ORDER BY is_pinned DESC, importance DESC, updated_at DESC;
                """,
                params: [category.rawValue]
            )
        } else {
            rows = try db.query(
                """
                SELECT * FROM memory_item
                WHERE superseded_by_id IS NULL
                ORDER BY is_pinned DESC, importance DESC, updated_at DESC;
                """
            )
        }
        return rows.compactMap(Self.mapItem)
    }

    public func coreTier1Memories(limit: Int = 18) throws -> [MemoryItem] {
        let rows = try db.query(
            """
            SELECT * FROM memory_item
            WHERE superseded_by_id IS NULL
              AND (is_pinned = 1 OR importance >= 4 OR category = 'identity')
            ORDER BY is_pinned DESC, importance DESC, updated_at DESC
            LIMIT ?;
            """,
            params: [limit]
        )
        return rows.compactMap(Self.mapItem)
    }

    public func activeMemories(underPathPrefix prefix: String) throws -> [MemoryItem] {
        let normalized = MemoryItem.normalizePath(prefix)
        let rows = try db.query(
            """
            SELECT * FROM memory_item
            WHERE superseded_by_id IS NULL
              AND (path = ? OR path LIKE ?)
            ORDER BY importance DESC, updated_at DESC;
            """,
            params: [normalized, normalized + "/%"]
        )
        return rows.compactMap(Self.mapItem)
    }

    public func listPaths() throws -> [MemoryPathSummary] {
        let all = try allActive()
        var grouped: [String: [MemoryItem]] = [:]
        for item in all {
            grouped[item.path, default: []].append(item)
        }
        return grouped.keys.sorted().map { path in
            let items = grouped[path] ?? []
            return MemoryPathSummary(
                path: path,
                activeCount: items.count,
                sampleTitles: Array(items.prefix(3).map(\.title))
            )
        }
    }

    // MARK: - Hybrid Search (FTS5 BM25 + Vector Cosine KNN via RRF)

    public func search(
        query: String,
        pathPrefix: String? = nil,
        limit: Int = 6
    ) async throws -> [MemorySearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try allActive().prefix(limit).map {
                MemorySearchResult(item: $0, score: 1.0)
            }
        }

        let candidates: [MemoryItem]
        if let pathPrefix, !pathPrefix.isEmpty {
            candidates = try activeMemories(underPathPrefix: pathPrefix)
        } else {
            candidates = try allActive()
        }
        guard !candidates.isEmpty else { return [] }
        let candidateByID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })

        // 1. Lexical FTS5 ranking
        let ftsIDs = try lexicalFTSMatchIDs(for: trimmed, limit: limit * 4)
            .filter { candidateByID[$0] != nil }

        // 2. Semantic Vector Cosine ranking
        let queryVec = await embedForQuery(trimmed)
        var vectorScored: [(UUID, Float)] = []
        let rows = try db.query(
            "SELECT id, embedding_blob FROM memory_item WHERE superseded_by_id IS NULL;"
        )
        for row in rows {
            guard let id = row["id"]?.uuid,
                  candidateByID[id] != nil,
                  case .blob(let data) = row["embedding_blob"] else { continue }
            let vec = LocalEmbeddingEngine.unpack(data)
            let sim = LocalEmbeddingEngine.cosineSimilarity(queryVec, vec)
            if sim > 0.05 {
                vectorScored.append((id, sim))
            }
        }
        vectorScored.sort { $0.1 > $1.1 }

        // 3. Reciprocal Rank Fusion (RRF, k = 60) + importance/pin boost
        let rrfK = 60.0
        var rrfScores: [UUID: Double] = [:]
        let lexicalSet = Set(ftsIDs)
        var vectorSet = Set<UUID>()

        for (rank, id) in ftsIDs.enumerated() {
            rrfScores[id, default: 0] += 1.2 / (rrfK + Double(rank + 1))
        }
        for (rank, (id, sim)) in vectorScored.prefix(limit * 4).enumerated() {
            vectorSet.insert(id)
            rrfScores[id, default: 0] += (1.0 / (rrfK + Double(rank + 1))) + Double(sim) * 0.015
        }

        var results: [MemorySearchResult] = rrfScores.compactMap { id, baseScore in
            guard let item = candidateByID[id] else { return nil }
            let boost = Double(item.importance) * 0.001 + (item.isPinned ? 0.003 : 0)
            return MemorySearchResult(
                item: item,
                score: baseScore + boost,
                matchedByLexical: lexicalSet.contains(id),
                matchedByVector: vectorSet.contains(id)
            )
        }

        results.sort { $0.score > $1.score }
        let top = Array(results.prefix(limit))

        // Touch `last_accessed_at` for recalled memories
        let now = Date()
        for res in top {
            _ = try? db.execute("UPDATE memory_item SET last_accessed_at=? WHERE id=?;", params: [now, res.item.id])
        }
        return top
    }

    // MARK: - Tier 3 Conversation Summaries

    public func summary(for conversationID: UUID) throws -> ConversationSummary? {
        let rows = try db.query(
            "SELECT conversation_id, summary_text, compacted_message_count, updated_at FROM conversation_summary WHERE conversation_id=?;",
            params: [conversationID]
        )
        guard let row = rows.first,
              let id = row["conversation_id"]?.uuid,
              let text = row["summary_text"]?.string,
              let count = row["compacted_message_count"]?.int64,
              let updated = row["updated_at"]?.date else { return nil }
        return ConversationSummary(
            conversationID: id,
            summaryText: text,
            compactedMessageCount: Int(count),
            updatedAt: updated
        )
    }

    public func upsertSummary(_ summary: ConversationSummary) throws {
        try db.execute(
            """
            INSERT INTO conversation_summary (conversation_id, summary_text, compacted_message_count, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(conversation_id) DO UPDATE SET
                summary_text=excluded.summary_text,
                compacted_message_count=excluded.compacted_message_count,
                updated_at=excluded.updated_at;
            """,
            params: [summary.conversationID, summary.summaryText, summary.compactedMessageCount, summary.updatedAt]
        )
    }

    // MARK: - Neural Migration (384-dim lexical → 768-dim EmbeddingGemma)

    /// Counts memory rows whose stored vector dimension differs from the neural backend
    /// (detected by blob byte length: dim × 4 bytes). Used to decide if migration is needed.
    public func countLegacyEmbeddings() throws -> Int {
        guard let neural = neuralEmbedder else { return 0 }
        let targetBytes = neural.dimension * 4
        let rows = try db.query(
            "SELECT COUNT(*) AS cnt FROM memory_item WHERE length(embedding_blob) != ?;",
            params: [targetBytes]
        )
        return Int(rows.first?["cnt"]?.int64 ?? 0)
    }

    /// Re-embeds every memory with the neural backend in batches. Idempotent: rows already
    /// at the target dimension are skipped. Returns the number of migrated rows.
    @discardableResult
    public func reembedAllWithNeural(batchSize: Int = 32) async throws -> Int {
        guard let neural = neuralEmbedder, await neural.isUsable() else { return 0 }
        let targetBytes = neural.dimension * 4
        let rows = try db.query(
            "SELECT id, title, content FROM memory_item WHERE length(embedding_blob) != ? OR embedding_blob IS NULL;",
            params: [targetBytes]
        )
        guard !rows.isEmpty else { return 0 }

        var migrated = 0
        var offset = 0
        while offset < rows.count {
            let slice = Array(rows[offset..<min(offset + batchSize, rows.count)])
            let inputs: [(text: String, title: String?)] = slice.compactMap { row in
                guard let title = row["title"]?.string, let content = row["content"]?.string else { return nil }
                return (text: "\(title) \(content)", title: title)
            }
            let vectors = try await neural.embedDocuments(inputs)
            for (row, vector) in zip(slice, vectors) {
                guard let id = row["id"]?.uuid else { continue }
                try db.execute(
                    "UPDATE memory_item SET embedding_blob=? WHERE id=?;",
                    params: [LocalEmbeddingEngine.pack(vector), id]
                )
                migrated += 1
            }
            offset += slice.count
        }
        return migrated
    }

    // MARK: - Internal helpers

    private func findActive(byIDOrTitle key: String) throws -> MemoryItem? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed) {
            let rows = try db.query("SELECT * FROM memory_item WHERE id=?;", params: [uuid])
            if let item = rows.first.flatMap(Self.mapItem) { return item }
        }
        let rows = try db.query(
            "SELECT * FROM memory_item WHERE superseded_by_id IS NULL AND lower(title)=lower(?) LIMIT 1;",
            params: [trimmed]
        )
        return rows.first.flatMap(Self.mapItem)
    }

    private func markSuperseded(oldID: UUID, byNewID newID: UUID) throws {
        try db.execute(
            "UPDATE memory_item SET superseded_by_id=?, updated_at=? WHERE id=?;",
            params: [newID, Date(), oldID]
        )
        try db.execute("DELETE FROM memory_fts WHERE memory_id=?;", params: [oldID.uuidString])
    }

    private func syncFTS(for item: MemoryItem) throws {
        try db.execute("DELETE FROM memory_fts WHERE memory_id=?;", params: [item.id.uuidString])
        guard item.isActive else { return }
        try db.execute(
            "INSERT INTO memory_fts (memory_id, path, title, content) VALUES (?, ?, ?, ?);",
            params: [item.id.uuidString, item.path, item.title, item.content]
        )
    }

    func fetchEmbedding(for id: UUID) throws -> [Float]? {
        let rows = try db.query("SELECT embedding_blob FROM memory_item WHERE id=?;", params: [id])
        guard let row = rows.first, case .blob(let data) = row["embedding_blob"] else { return nil }
        let vec = LocalEmbeddingEngine.unpack(data)
        return vec.isEmpty ? nil : vec
    }

    private func lexicalFTSMatchIDs(for rawQuery: String, limit: Int) throws -> [UUID] {
        let tokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return [] }
        let ftsQuery = tokens.map { "\"\($0)\"*" }.joined(separator: " OR ")
        let rows = try db.query(
            """
            SELECT memory_id, bm25(memory_fts) AS rank
            FROM memory_fts
            WHERE memory_fts MATCH ?
            ORDER BY rank ASC
            LIMIT ?;
            """,
            params: [ftsQuery, limit]
        )
        return rows.compactMap { $0["memory_id"]?.string.flatMap(UUID.init(uuidString:)) }
    }

    private static func mapItem(_ row: [String: SQLColumn]) -> MemoryItem? {
        guard
            let id = row["id"]?.uuid,
            let path = row["path"]?.string,
            let catStr = row["category"]?.string,
            let title = row["title"]?.string,
            let content = row["content"]?.string,
            let created = row["created_at"]?.date,
            let updated = row["updated_at"]?.date
        else { return nil }

        let category = MemoryCategory(rawValue: catStr) ?? .episode
        let importance = row["importance"]?.int64.map(Int.init) ?? 3
        let isPinned = (row["is_pinned"]?.int64 ?? 0) != 0

        return MemoryItem(
            id: id,
            path: path,
            category: category,
            title: title,
            content: content,
            importance: importance,
            isPinned: isPinned,
            supersededByID: row["superseded_by_id"]?.uuid,
            sourceConversationID: row["source_conversation_id"]?.uuid,
            createdAt: created,
            updatedAt: updated,
            lastAccessedAt: row["last_accessed_at"]?.date
        )
    }
}
