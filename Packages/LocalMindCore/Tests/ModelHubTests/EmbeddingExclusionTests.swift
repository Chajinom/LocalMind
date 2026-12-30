import XCTest
@testable import ModelHub
import CoreDomain

final class EmbeddingExclusionTests: XCTestCase {
    /// Integration: on a provisioned machine the real models folder contains
    /// embeddinggemma inside embeddings/ — it must never surface as a chat LLM.
    func testRealModelsDirExcludesEmbeddingGemma() async throws {
        let dir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/LocalMind/models/embeddings")
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw XCTSkip("sin modelos de embeddings en esta máquina")
        }
        let catalog = ModelCatalog()
        let models = await catalog.refreshLocalModels()
        let names = models.map { $0.displayName.lowercased() }
        XCTAssertFalse(names.contains { $0.contains("embedding") },
                       "EmbeddingGemma no debe aparecer como LLM: \(names)")
        XCTAssertFalse(names.isEmpty, "el escaneo debe seguir encontrando los LLM reales")
    }
}
