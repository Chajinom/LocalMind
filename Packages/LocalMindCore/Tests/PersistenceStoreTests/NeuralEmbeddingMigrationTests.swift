import XCTest
@testable import PersistenceStore
import CoreDomain

/// Deterministic fake: returns normalized 768-dim vectors derived from a cheap
/// string hash, letting us verify dimensionality, batch ordering and migration
/// without a live llama-server.
private final class FakeNeuralEmbedder: NeuralEmbeddingProvider, @unchecked Sendable {
    let dimension = 768
    private(set) var documentBatches: [[(text: String, title: String?)]] = []
    var queries: [String] = []

    func isUsable() async -> Bool { true }

    func embedDocuments(_ items: [(text: String, title: String?)]) async throws -> [[Float]] {
        documentBatches.append(items)
        return items.map { Self.vector(for: $0.text, dimension: dimension) }
    }

    func embedQuery(_ text: String) async throws -> [Float] {
        queries.append(text)
        return Self.vector(for: text, dimension: dimension)
    }

    static func vector(for string: String, dimension: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: dimension)
        for (i, scalar) in string.unicodeScalars.enumerated() {
            vec[(i * 31 + Int(scalar.value)) % dimension] += Float(scalar.value % 97) / 97.0
        }
        let sumSq = vec.reduce(Float(0)) { $0 + $1 * $1 }
        let norm = sumSq.squareRoot()
        return norm > 0 ? vec.map { $0 / norm } : vec
    }
}

final class NeuralEmbeddingMigrationTests: XCTestCase {

    private func makeMemoryRepo() throws -> (MemoryRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindNeuralTests-\(UUID().uuidString)")
        let repo = try MemoryRepository.open(at: dir.appendingPathComponent("mem.sqlite"))
        return (repo, dir)
    }

    func testSaveStores768DimVectorWithNeuralProvider() async throws {
        let (repo, dir) = try makeMemoryRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fake = FakeNeuralEmbedder()
        await repo.setNeuralEmbedder(fake)

        let item = MemoryItem(path: "user/preferences/editor", title: "Editor favorito", content: "Le gusta usar Xcode")
        try await repo.save(item)

        let stored = try await repo.fetchEmbedding(for: item.id)
        XCTAssertEqual(stored?.count, 768, "El vector guardado debe ser neural de 768 dims")
        // Document-format prompt: title prefix must be present
        let batchInputs = fake.documentBatches.flatMap { $0 }
        XCTAssertTrue(batchInputs.contains { $0.title == "Editor favorito" })
    }

    func testSearchUsesQueryPrefix() async throws {
        let (repo, dir) = try makeMemoryRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fake = FakeNeuralEmbedder()
        await repo.setNeuralEmbedder(fake)

        let item = MemoryItem(path: "user/skills", title: "Skills", content: "Sabe tocar guitarra")
        try await repo.save(item)
        fake.queries.removeAll()

        let hits = try await repo.search(query: "música e instrumentos", limit: 5)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(fake.queries.count, 1, "La búsqueda debe pasar por el backend neural exactamente una vez")
    }

    func testMigrationRewritesLegacy384Vectors() async throws {
        let (repo, dir) = try makeMemoryRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Save WITHOUT neural provider → legacy 384-dim lexical vector.
        let item = MemoryItem(path: "user/legacy", title: "Legado", content: "recuerdo del sistema viejo")
        try await repo.save(item)
        let legacyVec = try await repo.fetchEmbedding(for: item.id)
        XCTAssertEqual(legacyVec?.count, 384)

        // Attach the neural backend; now legacy rows are countable and migratable.
        let fake = FakeNeuralEmbedder()
        await repo.setNeuralEmbedder(fake)
        let legacyCount = try await repo.countLegacyEmbeddings()
        XCTAssertEqual(legacyCount, 1)
        let migrated = try await repo.reembedAllWithNeural()
        XCTAssertEqual(migrated, 1)
        let remaining = try await repo.countLegacyEmbeddings()
        XCTAssertEqual(remaining, 0)
        let migratedVec = try await repo.fetchEmbedding(for: item.id)
        XCTAssertEqual(migratedVec?.count, 768)

        // Migration is idempotent: second run touches nothing.
        let again = try await repo.reembedAllWithNeural()
        XCTAssertEqual(again, 0)
    }

    func testLexicalFallbackWithoutProvider() async throws {
        let (repo, dir) = try makeMemoryRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let item = MemoryItem(path: "user/plain", title: "Plano", content: "sin backend neural")
        try await repo.save(item)
        let vec = try await repo.fetchEmbedding(for: item.id)
        XCTAssertEqual(vec?.count, 384,
                       "Sin proveedor neural el sistema debe degradar a embeddings léxicos de 384 dims")
        let count = try await repo.countLegacyEmbeddings()
        XCTAssertEqual(count, 0, "Sin proveedor no hay nada que migrar")
    }
}
