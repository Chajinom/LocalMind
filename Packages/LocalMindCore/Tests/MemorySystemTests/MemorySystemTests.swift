import XCTest
@testable import MemorySystem
@testable import PersistenceStore
import CoreDomain

final class MemorySystemTests: XCTestCase {

    private func makeCoordinator() throws -> (MemoryCoordinator, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindMemTests-\(UUID().uuidString)")
        let dbURL = dir.appendingPathComponent("mem.sqlite")
        let repo = try MemoryRepository.open(at: dbURL)
        let coordinator = MemoryCoordinator(
            repository: repo,
            maxRecentMessagesAfterCompaction: 4,
            compactionMessageThreshold: 6,
            compactionCharThreshold: 2000
        )
        return (coordinator, dir)
    }

    func testHybridSearchAndAntiContradictionSuperseding() async throws {
        let (coordinator, dir) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = coordinator.repository

        // Save initial project fact
        let v1 = MemoryItem(
            path: "/projects/localmind",
            category: .project,
            title: "Motor de inferencia",
            content: "Usamos un servidor Python FastAPI para correr modelos.",
            importance: 4
        )
        let res1 = try await repo.save(v1)
        XCTAssertTrue(res1.supersededIDs.isEmpty)

        // Save updated fact with same title under same path -> must supersede v1!
        let v2 = MemoryItem(
            path: "/projects/localmind",
            category: .project,
            title: "Motor de inferencia",
            content: "Migramos a llama-server embebido en Swift sobre socket UNIX privado.",
            importance: 5,
            isPinned: true
        )
        let res2 = try await repo.save(v2)
        XCTAssertEqual(res2.supersededIDs, [v1.id])

        // Only v2 should be active
        let active = try await repo.allActive()
        XCTAssertEqual(active.count, 1)
        XCTAssertEqual(active.first?.id, v2.id)

        // Hybrid search (FTS5 + Vector Cosine RRF) should retrieve v2
        let hits = try await repo.search(query: "socket UNIX llama-server")
        XCTAssertEqual(hits.first?.item.id, v2.id)
    }

    func testContextAssemblyTier1Tier2AndTier3Compaction() async throws {
        let (coordinator, dir) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Tier 1 core identity memory
        _ = try await coordinator.repository.save(
            MemoryItem(
                path: "/user/identity",
                category: .identity,
                title: "Nombre",
                content: "El usuario se llama Alex y tiene un Mac Apple M4 con 16 GB.",
                importance: 5,
                isPinned: true
            )
        )

        // Tier 2 episodic memory (importance 2, not pinned)
        _ = try await coordinator.repository.save(
            MemoryItem(
                path: "/episodes/arquitectura",
                category: .episode,
                title: "Regla Liquid Glass",
                content: "En macOS 26 hay que usar sharedBackgroundVisibility(.hidden) en ToolbarItem.",
                importance: 2,
                isPinned: false
            )
        )

        let convID = UUID()
        // Create 8 messages (> compactionMessageThreshold = 6) so Tier 3 compaction triggers
        let history: [ChatMessage] = [
            ChatMessage(role: .user, content: "Mensaje antiguo 1 sobre configuración inicial"),
            ChatMessage(role: .assistant, content: "Respuesta antigua 1"),
            ChatMessage(role: .user, content: "Mensaje antiguo 2 sobre base de datos SQLite"),
            ChatMessage(role: .assistant, content: "Respuesta antigua 2"),
            ChatMessage(role: .user, content: "Mensaje reciente 3"),
            ChatMessage(role: .assistant, content: "Respuesta reciente 3"),
            ChatMessage(role: .user, content: "Mensaje reciente 4"),
            ChatMessage(role: .user, content: "¿Cómo resolvimos lo de Liquid Glass en ToolbarItem?"),
        ]

        let assembled = try await coordinator.assembleContext(conversationID: convID, history: history)

        XCTAssertEqual(assembled.coreMemoriesCount, 1)
        XCTAssertTrue(assembled.systemContextBlock.contains("Alex"))
        XCTAssertEqual(assembled.recalledMemories.count, 1)
        XCTAssertTrue(assembled.systemContextBlock.contains("sharedBackgroundVisibility"))
        XCTAssertTrue(assembled.didCompact)
        XCTAssertEqual(assembled.compactedHistory.count, 4)
        XCTAssertTrue(assembled.systemContextBlock.contains("NIVEL 3"))
    }

    func testPassiveFactExtractorCapturesExplicitIdentityAndRememberCommand() async throws {
        let (coordinator, dir) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: dir) }

        let saved1 = await coordinator.captureExplicitUserFactsIfNeeded(
            userText: "Hola amigo, me llamo Alex y vivo en mi Mac.",
            conversationID: nil,
            modelAlreadyCalledMemoryTool: false
        )
        XCTAssertEqual(saved1.count, 1)
        XCTAssertEqual(saved1.first?.path, "/user/identity")

        let saved2 = await coordinator.captureExplicitUserFactsIfNeeded(
            userText: "Recuerda que mi proyecto favorito es LocalMind en Swift 6.",
            conversationID: nil,
            modelAlreadyCalledMemoryTool: false
        )
        XCTAssertEqual(saved2.count, 1)

        let active = try await coordinator.repository.allActive()
        XCTAssertEqual(active.count, 2)
    }
}
