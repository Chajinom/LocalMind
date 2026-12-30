import XCTest
@testable import PersistenceStore
import InferenceEngine
import CoreDomain

/// End-to-end verification against a REAL llama-server running EmbeddingGemma.
/// Skips gracefully when the binary or model is absent (CI / other machines),
/// so it never breaks the suite — but on a fully provisioned machine it proves
/// the whole pipeline: supervised subprocess → UNIX socket → batch embeddings →
/// neural storage → semantic retrieval in Spanish.
final class EmbeddingServiceIntegrationTests: XCTestCase {

    private struct Environment {
        let binary: URL
        let model: URL
    }

    private func findEnvironment() -> Environment? {
        let fm = FileManager.default
        let binaryCandidates: [URL] = [
            ProcessInfo.processInfo.environment["LOCALMIND_LLAMA_SERVER"].map { URL(fileURLWithPath: $0) },
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // PersistenceStoreTests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // LocalMindCore
                .deletingLastPathComponent()  // Packages
                .deletingLastPathComponent()  // repo root
                .appendingPathComponent("Scripts/bin/llama-server"),
        ].compactMap { $0 }
        guard let binary = binaryCandidates.first(where: { fm.fileExists(atPath: $0.path) }) else { return nil }

        let model = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/LocalMind/models/embeddings/embeddinggemma-300M-Q8_0.gguf")
        guard fm.fileExists(atPath: model.path) else { return nil }
        return Environment(binary: binary, model: model)
    }

    func testRealServerProduces768DimSemanticVectors() async throws {
        guard let env = findEnvironment() else {
            throw XCTSkip("llama-server o embeddinggemma no disponibles en esta máquina")
        }
        let socket = NSTemporaryDirectory() + "embed-test-\(UUID().uuidString).sock"
        let service = EmbeddingService(binaryURL: env.binary, socketPath: socket, modelURL: env.model)

        let usable = await service.isUsable()
        XCTAssertTrue(usable)

        let docs: [(text: String, title: String?)] = [
            (text: "La potabilización de líquidos se logra hirviendo el agua al menos un minuto.", title: "supervivencia.md"),
            (text: "La receta de pasta requiere ajo, aceite de oliva y parmesano.", title: "receta.md"),
        ]
        let vectors = try await service.embedDocuments(docs)
        XCTAssertEqual(vectors.count, 2)
        XCTAssertEqual(vectors[0].count, 768)
        XCTAssertEqual(vectors[1].count, 768)

        // Semantic sanity: a paraphrased Spanish query must be closer to the
        // water document than to the pasta one — with purely lexical hashing
        // "purificar"/"potabilización" share almost nothing.
        let query = try await service.embedQuery("cómo purificar agua en la naturaleza")
        XCTAssertEqual(query.count, 768)

        func cosine(_ a: [Float], _ b: [Float]) -> Float {
            var dot: Float = 0, na: Float = 0, nb: Float = 0
            for i in 0..<a.count { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
            return dot / (na.squareRoot() * nb.squareRoot() + 1e-8)
        }
        let simWater = cosine(query, vectors[0])
        let simPasta = cosine(query, vectors[1])
        XCTAssertGreaterThan(simWater, simPasta,
            "La consulta sobre purificar agua debe acercarse más al documento de potabilización (\(simWater)) que al de pasta (\(simPasta))")

        await service.stop()
    }

    func testMemoryRepositoryEndToEndWithRealNeuralBackend() async throws {
        guard let env = findEnvironment() else {
            throw XCTSkip("llama-server o embeddinggemma no disponibles en esta máquina")
        }
        let socket = NSTemporaryDirectory() + "embed-test-\(UUID().uuidString).sock"
        let service = EmbeddingService(binaryURL: env.binary, socketPath: socket, modelURL: env.model)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindE2E-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = try MemoryRepository.open(at: dir.appendingPathComponent("mem.sqlite"))
        await repo.setNeuralEmbedder(service)

        let water = MemoryItem(path: "survival/water", title: "Potabilización", content: "Hervir el agua un minuto mata la mayoría de patógenos.")
        let pasta = MemoryItem(path: "cooking/pasta", title: "Pasta al dente", content: "Cocinar la pasta diez minutos con ajo y aceite.")
        try await repo.save(water)
        try await repo.save(pasta)

        let stored = try await repo.fetchEmbedding(for: water.id)
        XCTAssertEqual(stored?.count, 768)

        // Paraphrase: no lexical overlap in key terms ("purificar" vs "potabilizar").
        let hits = try await repo.search(query: "cómo purificar líquidos para beber", limit: 2)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits.first?.item.id, water.id,
                       "La memoria de potabilización debe ganarle a la de pasta en una consulta semántica de agua")

        await service.stop()
    }
}
