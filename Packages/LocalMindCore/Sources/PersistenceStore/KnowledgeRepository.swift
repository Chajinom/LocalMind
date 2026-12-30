import Foundation
import CryptoKit
import PDFKit
import Vision
import CoreDomain

/// Second Brain local RAG store: scales from personal folders to multi-GB book libraries
/// (Markdown, Code, PDF of any page count via autoreleasepool, Images via Vision OCR)
/// with SHA-256 incremental indexing, Two-Stage Hybrid Retrieval (FTS5 BM25 -> vDSP Cosine RRF),
/// AgentPersona collection scoping, and portable `.brain.sqlite` cartridges.
public actor KnowledgeRepository {
    private let db: SQLDatabase
    private let embedder = LocalEmbeddingEngine()
    private var neuralEmbedder: (any NeuralEmbeddingProvider)?

    public static let supportedExtensions: Set<String> = [
        "md", "markdown", "txt", "swift", "py", "js", "ts", "tsx", "json", "yml", "yaml",
        "html", "css", "sh", "rs", "go", "c", "cpp", "h", "pdf", "png", "jpg", "jpeg"
    ]

    /// Above this chunk count, retrieval switches automatically to Two-Stage mode
    /// (SQLite FTS5 disk pre-filter -> vDSP vector rerank on top candidates) so RAM stays ~0 MB even on 2 GB+ of books.
    public static let twoStageChunkThreshold = 1_200

    public init(db: SQLDatabase) {
        self.db = db
    }

    /// Injects the neural embedding backend (EmbeddingGemma). When present and usable,
    /// new chunk vectors are 768-dim semantic embeddings; legacy 384-dim lexical vectors
    /// score 0 in cosine comparison until `reembedAllWithNeural()` migrates them.
    public func setNeuralEmbedder(_ provider: (any NeuralEmbeddingProvider)?) {
        neuralEmbedder = provider
    }

    /// Batch-embeds chunk texts for storage (document prompt format), falling back
    /// per-item to the zero-cost lexical engine when the neural backend is unavailable.
    private func embedForStorageBatch(_ items: [(text: String, title: String?)]) async -> [[Float]] {
        if let neural = neuralEmbedder, await neural.isUsable(),
           let vectors = try? await neural.embedDocuments(items),
           vectors.count == items.count {
            return vectors
        }
        return items.map { embedder.embed($0.text) }
    }

    /// Embeds a search query (query prompt format) with lexical fallback.
    private func embedForQuery(_ text: String) async -> [Float] {
        if let neural = neuralEmbedder, await neural.isUsable(),
           let vec = try? await neural.embedQuery(text) {
            return vec
        }
        return embedder.embed(text)
    }

    public static func open(at url: URL) throws -> KnowledgeRepository {
        let db = SQLDatabase(url: url)
        try db.open()
        try Migrations.apply(db: db)
        return KnowledgeRepository(db: db)
    }

    // MARK: - Collections

    public func listCollections() throws -> [KnowledgeCollection] {
        let rows = try db.query(
            """
            SELECT c.id, c.name, c.folder_path, c.updated_at,
                   COUNT(DISTINCT d.id) AS doc_count,
                   COUNT(ch.id) AS chunk_count
            FROM knowledge_collection c
            LEFT JOIN knowledge_document d ON d.collection_id = c.id
            LEFT JOIN knowledge_chunk ch ON ch.collection_id = c.id
            GROUP BY c.id
            ORDER BY c.updated_at DESC;
            """
        )
        return rows.compactMap { row in
            guard let id = row["id"]?.uuid,
                  let name = row["name"]?.string,
                  let updated = row["updated_at"]?.date else { return nil }
            return KnowledgeCollection(
                id: id,
                name: name,
                folderPath: row["folder_path"]?.string,
                documentCount: Int(row["doc_count"]?.int64 ?? 0),
                chunkCount: Int(row["chunk_count"]?.int64 ?? 0),
                updatedAt: updated
            )
        }
    }

    @discardableResult
    public func createCollection(name: String, folderPath: String? = nil) throws -> KnowledgeCollection {
        let col = KnowledgeCollection(name: name, folderPath: folderPath)
        try db.execute(
            "INSERT INTO knowledge_collection (id, name, folder_path, updated_at) VALUES (?, ?, ?, ?);",
            params: [col.id, col.name, col.folderPath, col.updatedAt]
        )
        return col
    }

    public func deleteCollection(id: UUID) throws {
        let chunkRows = try db.query("SELECT id FROM knowledge_chunk WHERE collection_id=?;", params: [id])
        for row in chunkRows {
            if let cid = row["id"]?.string {
                try db.execute("DELETE FROM knowledge_fts WHERE chunk_id=?;", params: [cid])
            }
        }
        try db.execute("DELETE FROM knowledge_collection WHERE id=?;", params: [id])
    }

    public func documents(in collectionID: UUID) throws -> [KnowledgeDocument] {
        let rows = try db.query(
            "SELECT * FROM knowledge_document WHERE collection_id=? ORDER BY file_name ASC;",
            params: [collectionID]
        )
        return rows.compactMap { row in
            guard let id = row["id"]?.uuid,
                  let colID = row["collection_id"]?.uuid,
                  let path = row["file_path"]?.string,
                  let name = row["file_name"]?.string,
                  let hash = row["content_hash"]?.string,
                  let updated = row["updated_at"]?.date else { return nil }
            return KnowledgeDocument(
                id: id,
                collectionID: colID,
                filePath: path,
                fileName: name,
                contentHash: hash,
                chunkCount: Int(row["chunk_count"]?.int64 ?? 0),
                updatedAt: updated
            )
        }
    }

    // MARK: - Team Bots & Specialized Personas (`AgentPersona`)

    /// Seeds the default Spanish starter team (Correo, Agenda, Guardián, Radar, Constructor) once on upgrade/fresh install,
    /// without overwriting user-edited bots or duplicating existing custom personas.
    public func seedStarterTeamIfNeeded() throws {
        let existingBuiltIn = try db.query("SELECT id FROM agent_persona WHERE is_built_in = 1 LIMIT 1;")
        if !existingBuiltIn.isEmpty { return }
        for bot in AgentPersona.starterSpecialists {
            let exists = try db.query("SELECT id FROM agent_persona WHERE id = ?;", params: [bot.id])
            if exists.isEmpty {
                try savePersona(bot)
            }
        }
    }

    public func listPersonas() throws -> [AgentPersona] {
        let rows = try db.query("SELECT * FROM agent_persona ORDER BY is_built_in DESC, updated_at DESC;")
        var directorOverride: AgentPersona?
        var others: [AgentPersona] = []

        for row in rows {
            guard let id = row["id"]?.uuid,
                  let name = row["name"]?.string,
                  let icon = row["icon"]?.string,
                  let instructions = row["system_instructions"]?.string,
                  let updated = row["updated_at"]?.date else { continue }
            let scopedStr = row["scoped_collection_ids_json"]?.string ?? "[]"
            let scoped = (try? JSONDecoder().decode([UUID].self, from: Data(scopedStr.utf8))) ?? []
            let groupsStr = row["allowed_tool_groups_json"]?.string ?? "[]"
            let groups = (try? JSONDecoder().decode([BotToolGroup].self, from: Data(groupsStr.utf8))) ?? []
            let promptsStr = row["starter_prompts_json"]?.string ?? "[]"
            let prompts = (try? JSONDecoder().decode([String].self, from: Data(promptsStr.utf8))) ?? []
            let accent = BotAccentColor(rawValue: row["accent_color"]?.string ?? "") ?? .indigo
            let isOrch = (row["is_orchestrator"]?.int64 ?? 0) != 0 || id == AgentPersona.superExpertID
            let isBuiltIn = (row["is_built_in"]?.int64 ?? 0) != 0

            let bot = AgentPersona(
                id: id,
                name: name,
                icon: icon,
                tagline: row["tagline"]?.string ?? "",
                badgeLabel: row["badge_label"]?.string ?? "",
                accentColor: accent,
                isOrchestrator: isOrch,
                isBuiltInTeam: isBuiltIn,
                systemInstructions: instructions,
                workingFolderPath: row["working_folder_path"]?.string,
                allowedToolGroups: groups,
                scopedCollectionIDs: scoped,
                starterPrompts: prompts,
                updatedAt: updated
            )
            if id == AgentPersona.superExpertID {
                directorOverride = bot
            } else {
                others.append(bot)
            }
        }

        // Keep starter team in curated order first, then user-created custom bots newest first
        let starterOrder = AgentPersona.starterSpecialists.map(\.id)
        let orderedBuiltIns = starterOrder.compactMap { sid in others.first(where: { $0.id == sid }) }
        let customBots = others.filter { !starterOrder.contains($0.id) }
        return [directorOverride ?? AgentPersona.director] + orderedBuiltIns + customBots
    }

    public func savePersona(_ persona: AgentPersona) throws {
        let scopedData = (try? JSONEncoder().encode(persona.scopedCollectionIDs)) ?? Data("[]".utf8)
        let scopedStr = String(decoding: scopedData, as: UTF8.self)
        let groupsData = (try? JSONEncoder().encode(persona.allowedToolGroups)) ?? Data("[]".utf8)
        let groupsStr = String(decoding: groupsData, as: UTF8.self)
        let promptsData = (try? JSONEncoder().encode(persona.starterPrompts)) ?? Data("[]".utf8)
        let promptsStr = String(decoding: promptsData, as: UTF8.self)
        let cleanFolder = persona.workingFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderParam: String? = (cleanFolder?.isEmpty == false) ? cleanFolder : nil

        try db.execute(
            """
            INSERT INTO agent_persona (
                id, name, icon, system_instructions, scoped_collection_ids_json, updated_at,
                tagline, badge_label, accent_color, is_orchestrator, is_built_in,
                working_folder_path, allowed_tool_groups_json, starter_prompts_json
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name=excluded.name,
                icon=excluded.icon,
                system_instructions=excluded.system_instructions,
                scoped_collection_ids_json=excluded.scoped_collection_ids_json,
                updated_at=excluded.updated_at,
                tagline=excluded.tagline,
                badge_label=excluded.badge_label,
                accent_color=excluded.accent_color,
                is_orchestrator=excluded.is_orchestrator,
                is_built_in=excluded.is_built_in,
                working_folder_path=excluded.working_folder_path,
                allowed_tool_groups_json=excluded.allowed_tool_groups_json,
                starter_prompts_json=excluded.starter_prompts_json;
            """,
            params: [
                persona.id,
                persona.name,
                persona.icon,
                persona.systemInstructions,
                scopedStr,
                Date(),
                persona.tagline,
                persona.badgeLabel,
                persona.accentColor.rawValue,
                persona.isOrchestrator ? 1 : 0,
                persona.isBuiltInTeam ? 1 : 0,
                folderParam,
                groupsStr,
                promptsStr,
            ]
        )
    }

    public func deletePersona(id: UUID) throws {
        guard id != AgentPersona.superExpertID else { return }
        try db.execute("DELETE FROM agent_persona WHERE id=?;", params: [id])
    }

    // MARK: - Large-Scale Incremental Folder & Book Ingestion

    @discardableResult
    public func syncCollectionFolder(
        collectionID: UUID,
        progress: (@Sendable (IndexingProgress) -> Void)? = nil
    ) async throws -> (indexed: Int, unchanged: Int) {
        let rows = try db.query("SELECT folder_path FROM knowledge_collection WHERE id=?;", params: [collectionID])
        guard let folderPath = rows.first?["folder_path"]?.string else { return (0, 0) }
        return try await ingestDirectory(URL(fileURLWithPath: folderPath), into: collectionID, progress: progress)
    }

    @discardableResult
    public func ingestDirectory(
        _ rootURL: URL,
        into collectionID: UUID,
        progress: (@Sendable (IndexingProgress) -> Void)? = nil
    ) async throws -> (indexed: Int, unchanged: Int) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }

        let skipDirs: Set<String> = [".git", "DerivedData", ".build", ".build-release", "node_modules", "Pods", "venv", ".venv"]
        var indexed = 0
        var unchanged = 0

        while let fileURL = enumerator.nextObject() as? URL {
            if skipDirs.contains(fileURL.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            let ext = fileURL.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }
            // Allow large textbooks up to 250 MB per PDF/file
            if let size = values?.fileSize, size > 250 * 1024 * 1024 { continue }

            progress?(IndexingProgress(
                currentFile: fileURL.lastPathComponent,
                processedFiles: indexed + unchanged,
                indexedFiles: indexed
            ))

            let didIndex = try await ingestFile(at: fileURL, into: collectionID)
            if didIndex { indexed += 1 } else { unchanged += 1 }
        }

        try db.execute("UPDATE knowledge_collection SET updated_at=? WHERE id=?;", params: [Date(), collectionID])
        return (indexed, unchanged)
    }

    /// Indexes a single file if its SHA-256 content hash changed. Returns `true` if re-indexed.
    @discardableResult
    public func ingestFile(at fileURL: URL, into collectionID: UUID) async throws -> Bool {
        guard let rawText = Self.extractText(from: fileURL),
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        let hash = Self.sha256(of: rawText)
        let existing = try db.query(
            "SELECT id, content_hash FROM knowledge_document WHERE file_path=?;",
            params: [fileURL.path]
        ).first

        if let existingHash = existing?["content_hash"]?.string, existingHash == hash {
            return false
        }

        if let oldDocID = existing?["id"]?.uuid {
            let oldChunks = try db.query("SELECT id FROM knowledge_chunk WHERE document_id=?;", params: [oldDocID])
            for row in oldChunks {
                if let cid = row["id"]?.string {
                    try db.execute("DELETE FROM knowledge_fts WHERE chunk_id=?;", params: [cid])
                }
            }
            try db.execute("DELETE FROM knowledge_document WHERE id=?;", params: [oldDocID])
        }

        let docID = UUID()
        let chunks = Self.chunkDocument(text: rawText, fileName: fileURL.lastPathComponent)
        let now = Date()

        // Batch-embed all chunks BEFORE opening the write transaction:
        // fewer IPC roundtrips to the embedding server and a shorter SQLite write lock.
        let embedInputs: [(text: String, title: String?)] = chunks.map { piece in
            (text: "\(piece.heading) \(piece.body)", title: fileURL.lastPathComponent)
        }
        let vectors = await embedForStorageBatch(embedInputs)

        try db.executeRaw("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try db.execute(
                """
                INSERT INTO knowledge_document (id, collection_id, file_path, file_name, content_hash, chunk_count, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?);
                """,
                params: [docID, collectionID, fileURL.path, fileURL.lastPathComponent, hash, chunks.count, now]
            )

            for (index, piece) in chunks.enumerated() {
                let chunkID = UUID()
                let vec = index < vectors.count ? vectors[index] : embedder.embed("\(piece.heading) \(piece.body)")
                let blob = LocalEmbeddingEngine.pack(vec)
                try db.execute(
                    """
                    INSERT INTO knowledge_chunk (
                        id, document_id, collection_id, chunk_index,
                        file_name, file_path, heading, content, embedding_blob
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    params: [
                        chunkID, docID, collectionID, index,
                        fileURL.lastPathComponent, fileURL.path, piece.heading, piece.body, blob
                    ]
                )
                try db.execute(
                    "INSERT INTO knowledge_fts (chunk_id, file_name, heading, content) VALUES (?, ?, ?, ?);",
                    params: [chunkID.uuidString, fileURL.lastPathComponent, piece.heading, piece.body]
                )
            }
            try db.executeRaw("COMMIT;")
        } catch {
            try? db.executeRaw("ROLLBACK;")
            throw error
        }
        return true
    }

    // MARK: - Portable `.brain.sqlite` Cartridges (Offline USB Knowledge Sharing)

    /// Exports a single collection (all its documents + precomputed vectors) into a standalone `.brain.sqlite` file.
    public func exportCartridge(collectionID: UUID, to destinationURL: URL) throws {
        try? FileManager.default.removeItem(at: destinationURL)
        let outDB = SQLDatabase(url: destinationURL)
        try outDB.open()
        defer { outDB.close() }
        try Migrations.apply(db: outDB)

        guard let colRow = try db.query("SELECT * FROM knowledge_collection WHERE id=?;", params: [collectionID]).first,
              let colName = colRow["name"]?.string,
              let updated = colRow["updated_at"]?.date else {
            return
        }
        try outDB.execute(
            "INSERT INTO knowledge_collection (id, name, folder_path, updated_at) VALUES (?, ?, ?, ?);",
            params: [collectionID, colName, colRow["folder_path"]?.string, updated]
        )

        let docRows = try db.query("SELECT * FROM knowledge_document WHERE collection_id=?;", params: [collectionID])
        let chunkRows = try db.query("SELECT * FROM knowledge_chunk WHERE collection_id=?;", params: [collectionID])

        try outDB.executeRaw("BEGIN IMMEDIATE TRANSACTION;")
        for d in docRows {
            guard let id = d["id"]?.uuid,
                  let path = d["file_path"]?.string,
                  let name = d["file_name"]?.string,
                  let hash = d["content_hash"]?.string,
                  let count = d["chunk_count"]?.int64,
                  let upd = d["updated_at"]?.date else { continue }
            try outDB.execute(
                "INSERT INTO knowledge_document (id, collection_id, file_path, file_name, content_hash, chunk_count, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?);",
                params: [id, collectionID, path, name, hash, count, upd]
            )
        }
        for c in chunkRows {
            guard let id = c["id"]?.uuid,
                  let docID = c["document_id"]?.uuid,
                  let idx = c["chunk_index"]?.int64,
                  let fName = c["file_name"]?.string,
                  let fPath = c["file_path"]?.string,
                  let heading = c["heading"]?.string,
                  let content = c["content"]?.string,
                  case .blob(let blob) = c["embedding_blob"] else { continue }
            try outDB.execute(
                "INSERT INTO knowledge_chunk (id, document_id, collection_id, chunk_index, file_name, file_path, heading, content, embedding_blob) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);",
                params: [id, docID, collectionID, idx, fName, fPath, heading, content, blob]
            )
            try outDB.execute(
                "INSERT INTO knowledge_fts (chunk_id, file_name, heading, content) VALUES (?, ?, ?, ?);",
                params: [id.uuidString, fName, heading, content]
            )
        }
        try outDB.executeRaw("COMMIT;")
    }

    /// Imports pre-indexed collections from a `.brain.sqlite` cartridge without re-computing embeddings or OCR.
    @discardableResult
    public func importCartridge(from sourceURL: URL) throws -> Int {
        let srcDB = SQLDatabase(url: sourceURL)
        try srcDB.open()
        defer { srcDB.close() }

        let colRows = try srcDB.query("SELECT * FROM knowledge_collection;")
        var importedCollections = 0

        try db.executeRaw("BEGIN IMMEDIATE TRANSACTION;")
        do {
            for col in colRows {
                guard let oldColID = col["id"]?.uuid,
                      let name = col["name"]?.string else { continue }
                let newColID = UUID()
                try db.execute(
                    "INSERT INTO knowledge_collection (id, name, folder_path, updated_at) VALUES (?, ?, ?, ?);",
                    params: [newColID, name, col["folder_path"]?.string, Date()]
                )

                let docs = try srcDB.query("SELECT * FROM knowledge_document WHERE collection_id=?;", params: [oldColID])
                for d in docs {
                    guard let oldDocID = d["id"]?.uuid,
                          let fPath = d["file_path"]?.string,
                          let fName = d["file_name"]?.string,
                          let hash = d["content_hash"]?.string,
                          let cCount = d["chunk_count"]?.int64 else { continue }
                    let newDocID = UUID()
                    let uniquePath = "\(fPath)#cartridge-\(newColID.uuidString.prefix(6))"
                    try db.execute(
                        "INSERT INTO knowledge_document (id, collection_id, file_path, file_name, content_hash, chunk_count, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?);",
                        params: [newDocID, newColID, uniquePath, fName, hash, cCount, Date()]
                    )

                    let chunks = try srcDB.query("SELECT * FROM knowledge_chunk WHERE document_id=?;", params: [oldDocID])
                    for c in chunks {
                        guard let idx = c["chunk_index"]?.int64,
                              let heading = c["heading"]?.string,
                              let content = c["content"]?.string,
                              case .blob(let blob) = c["embedding_blob"] else { continue }
                        let newChunkID = UUID()
                        try db.execute(
                            "INSERT INTO knowledge_chunk (id, document_id, collection_id, chunk_index, file_name, file_path, heading, content, embedding_blob) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);",
                            params: [newChunkID, newDocID, newColID, idx, fName, fPath, heading, content, blob]
                        )
                        try db.execute(
                            "INSERT INTO knowledge_fts (chunk_id, file_name, heading, content) VALUES (?, ?, ?, ?);",
                            params: [newChunkID.uuidString, fName, heading, content]
                        )
                    }
                }
                importedCollections += 1
            }
            try db.executeRaw("COMMIT;")
        } catch {
            try? db.executeRaw("ROLLBACK;")
            throw error
        }
        return importedCollections
    }

    // MARK: - Scalable Two-Stage Hybrid RRF Search (FTS5 BM25 + Vector Cosine)

    public func search(
        query: String,
        collectionID: UUID? = nil,
        limit: Int = 6
    ) async throws -> [KnowledgeChunkHit] {
        let scoped = collectionID.map { [$0] }
        return try await search(query: query, collectionIDs: scoped, limit: limit)
    }

    /// Searches across all collections (when `collectionIDs` is `nil` or empty) or restricts strictly
    /// to `collectionIDs` (for specialized RAG personas like "Experto en Swift" or "Medicina").
    public func search(
        query: String,
        collectionIDs: [UUID]?,
        limit: Int = 6
    ) async throws -> [KnowledgeChunkHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let activeScope = (collectionIDs?.isEmpty == false) ? collectionIDs! : nil
        let totalChunks = try countChunks(in: activeScope)
        guard totalChunks > 0 else { return [] }

        // Stage 1: Lexical FTS5 BM25 on disk
        let ftsIDs = try lexicalChunkIDs(for: trimmed, scopedTo: activeScope, limit: max(limit * 8, 160))

        // Stage 2: Candidate selection — on massive libraries (>1,200 chunks = multi-GB books),
        // load vectors ONLY for the FTS5 candidate pool so RAM usage stays ~0 MB!
        let rows: [[String: SQLColumn]]
        if totalChunks > Self.twoStageChunkThreshold && !ftsIDs.isEmpty {
            let placeholders = Array(repeating: "?", count: ftsIDs.count).joined(separator: ",")
            rows = try db.query(
                "SELECT * FROM knowledge_chunk WHERE id IN (\(placeholders));",
                params: ftsIDs
            )
        } else if let activeScope {
            let placeholders = Array(repeating: "?", count: activeScope.count).joined(separator: ",")
            rows = try db.query(
                "SELECT * FROM knowledge_chunk WHERE collection_id IN (\(placeholders)) LIMIT 1500;",
                params: activeScope
            )
        } else {
            rows = try db.query("SELECT * FROM knowledge_chunk LIMIT 1500;")
        }
        guard !rows.isEmpty else { return [] }

        let queryVec = await embedForQuery(trimmed)
        var chunkByID: [UUID: KnowledgeChunkHit] = [:]
        var vectorScored: [(UUID, Float)] = []

        for row in rows {
            guard let id = row["id"]?.uuid,
                  let docID = row["document_id"]?.uuid,
                  let colID = row["collection_id"]?.uuid,
                  let fileName = row["file_name"]?.string,
                  let filePath = row["file_path"]?.string,
                  let heading = row["heading"]?.string,
                  let content = row["content"]?.string,
                  case .blob(let blob) = row["embedding_blob"] else { continue }

            chunkByID[id] = KnowledgeChunkHit(
                id: id,
                documentID: docID,
                collectionID: colID,
                fileName: fileName,
                filePath: filePath,
                heading: heading,
                content: content,
                score: 0
            )
            let vec = LocalEmbeddingEngine.unpack(blob)
            let sim = LocalEmbeddingEngine.cosineSimilarity(queryVec, vec)
            if sim > 0.05 {
                vectorScored.append((id, sim))
            }
        }
        vectorScored.sort { $0.1 > $1.1 }

        // Stage 3: Reciprocal Rank Fusion (RRF)
        let rrfK = 60.0
        var scores: [UUID: Double] = [:]
        for (rank, id) in ftsIDs.enumerated() where chunkByID[id] != nil {
            scores[id, default: 0] += 1.25 / (rrfK + Double(rank + 1))
        }
        for (rank, (id, sim)) in vectorScored.prefix(limit * 5).enumerated() {
            scores[id, default: 0] += (1.0 / (rrfK + Double(rank + 1))) + Double(sim) * 0.025
        }

        var hits: [KnowledgeChunkHit] = scores.compactMap { id, score in
            guard var hit = chunkByID[id] else { return nil }
            hit.score = score
            return hit
        }
        hits.sort { $0.score > $1.score }
        return Array(hits.prefix(limit))
    }

    private func countChunks(in scope: [UUID]?) throws -> Int {
        if let scope, !scope.isEmpty {
            let placeholders = Array(repeating: "?", count: scope.count).joined(separator: ",")
            let rows = try db.query(
                "SELECT COUNT(*) AS cnt FROM knowledge_chunk WHERE collection_id IN (\(placeholders));",
                params: scope
            )
            return Int(rows.first?["cnt"]?.int64 ?? 0)
        }
        let rows = try db.query("SELECT COUNT(*) AS cnt FROM knowledge_chunk;")
        return Int(rows.first?["cnt"]?.int64 ?? 0)
    }

    // MARK: - Native Text Extraction (Full PDFs via autoreleasepool + Vision OCR + UTF-8)

    public static func extractText(from url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else { return nil }
            var pages: [String] = []
            pages.reserveCapacity(min(pdf.pageCount, 2000))
            // Read up to 4,000 pages per book, releasing CoreGraphics page objects every page!
            for i in 0..<min(pdf.pageCount, 4000) {
                autoreleasepool {
                    if let pageText = pdf.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !pageText.isEmpty {
                        pages.append("# Página \(i + 1)\n\(pageText)")
                    }
                }
            }
            return pages.isEmpty ? nil : pages.joined(separator: "\n\n")
        }
        if ext == "png" || ext == "jpg" || ext == "jpeg" {
            return extractOCRText(fromImageURL: url)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data.prefix(4 * 1024 * 1024), encoding: .utf8)
    }

    public static func extractOCRText(fromImageURL url: URL) -> String? {
        let handler = VNImageRequestHandler(url: url, options: [:])
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? handler.perform([request])
        let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }


    // MARK: - Neural Migration (384-dim lexical → 768-dim EmbeddingGemma)

    /// Counts chunk rows whose stored vector dimension differs from the neural backend.
    public func countLegacyEmbeddings() throws -> Int {
        guard let neural = neuralEmbedder else { return 0 }
        let targetBytes = neural.dimension * 4
        let rows = try db.query(
            "SELECT COUNT(*) AS cnt FROM knowledge_chunk WHERE length(embedding_blob) != ?;",
            params: [targetBytes]
        )
        return Int(rows.first?["cnt"]?.int64 ?? 0)
    }

    /// Re-embeds every knowledge chunk with the neural backend in batches. Idempotent:
    /// rows already at the target dimension are skipped. Returns migrated row count.
    @discardableResult
    public func reembedAllWithNeural(batchSize: Int = 32) async throws -> Int {
        guard let neural = neuralEmbedder, await neural.isUsable() else { return 0 }
        let targetBytes = neural.dimension * 4
        let rows = try db.query(
            "SELECT id, file_name, heading, content FROM knowledge_chunk WHERE length(embedding_blob) != ? OR embedding_blob IS NULL;",
            params: [targetBytes]
        )
        guard !rows.isEmpty else { return 0 }

        var migrated = 0
        var offset = 0
        while offset < rows.count {
            let slice = Array(rows[offset..<min(offset + batchSize, rows.count)])
            let inputs: [(text: String, title: String?)] = slice.compactMap { row in
                guard let heading = row["heading"]?.string,
                      let content = row["content"]?.string else { return nil }
                return (text: "\(heading) \(content)", title: row["file_name"]?.string)
            }
            let vectors = try await neural.embedDocuments(inputs)
            for (row, vector) in zip(slice, vectors) {
                guard let id = row["id"]?.uuid else { continue }
                try db.execute(
                    "UPDATE knowledge_chunk SET embedding_blob=? WHERE id=?;",
                    params: [LocalEmbeddingEngine.pack(vector), id]
                )
                migrated += 1
            }
            offset += slice.count
        }
        return migrated
    }



    // MARK: - Heading/Page-Aware Chunking (Supports full books)

    struct ChunkPiece {
        var heading: String
        var body: String
    }

    static func chunkDocument(text: String, fileName: String, targetSize: Int = 950) -> [ChunkPiece] {
        let lines = text.components(separatedBy: "\n")
        var pieces: [ChunkPiece] = []
        var currentHeading = fileName
        var buffer: [String] = []
        var currentLength = 0

        func flush() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                pieces.append(ChunkPiece(heading: currentHeading, body: joined))
            }
            buffer.removeAll(keepingCapacity: true)
            currentLength = 0
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") && trimmed.count < 120 {
                flush()
                currentHeading = trimmed.replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
                continue
            }
            buffer.append(line)
            currentLength += line.count + 1
            if currentLength >= targetSize {
                flush()
            }
        }
        flush()
        // Allow up to 6,000 chunks per book (~5.5 MB of pure text = ~2,000+ pages)
        return Array(pieces.prefix(6_000))
    }

    private func lexicalChunkIDs(for rawQuery: String, scopedTo scope: [UUID]?, limit: Int) throws -> [UUID] {
        let tokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
            .prefix(12)
        guard !tokens.isEmpty else { return [] }
        let ftsQuery = tokens.map { "\"\($0)\"*" }.joined(separator: " OR ")

        if let scope, !scope.isEmpty {
            let placeholders = Array(repeating: "?", count: scope.count).joined(separator: ",")
            var params: [any SQLBindable] = [ftsQuery]
            params.append(contentsOf: scope)
            params.append(limit)
            let rows = try db.query(
                """
                SELECT f.chunk_id, bm25(knowledge_fts) AS rank
                FROM knowledge_fts f
                JOIN knowledge_chunk c ON c.id = f.chunk_id
                WHERE knowledge_fts MATCH ? AND c.collection_id IN (\(placeholders))
                ORDER BY rank ASC
                LIMIT ?;
                """,
                params: params
            )
            return rows.compactMap { $0["chunk_id"]?.string.flatMap(UUID.init(uuidString:)) }
        }

        let rows = try db.query(
            """
            SELECT chunk_id, bm25(knowledge_fts) AS rank
            FROM knowledge_fts
            WHERE knowledge_fts MATCH ?
            ORDER BY rank ASC
            LIMIT ?;
            """,
            params: [ftsQuery, limit]
        )
        return rows.compactMap { $0["chunk_id"]?.string.flatMap(UUID.init(uuidString:)) }
    }

    private static func sha256(of text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
