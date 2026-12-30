import XCTest
@testable import ModelHub
@testable import InferenceEngine
import CoreDomain

final class OllamaScannerTests: XCTestCase {

    /// Builds a fake ~/.ollama tree with one manifest + blob.
    private func makeFakeOllamaHome() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ollama-fake-\(UUID().uuidString)")
        let manifests = root.appendingPathComponent("models/manifests/registry.ollama.ai/library/testmodel")
        let blobs = root.appendingPathComponent("models/blobs")
        try FileManager.default.createDirectory(at: manifests, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)

        // Fake GGUF blob (header only is enough for the inspector to read KV metadata)
        var gguf = Data("GGUF".data(using: .utf8)!)
        var version: UInt32 = 3
        var tensors: UInt64 = 0
        var kv: UInt64 = 1
        withUnsafeBytes(of: &version) { gguf.append(contentsOf: $0) }
        withUnsafeBytes(of: &tensors) { gguf.append(contentsOf: $0) }
        withUnsafeBytes(of: &kv) { gguf.append(contentsOf: $0) }
        // key: "general.architecture" type STRING(8) value "gemma3"
        var keyLen = UInt64("general.architecture".utf8.count)
        withUnsafeBytes(of: &keyLen) { gguf.append(contentsOf: $0) }
        gguf.append("general.architecture".data(using: .utf8)!)
        var type: UInt32 = 8
        withUnsafeBytes(of: &type) { gguf.append(contentsOf: $0) }
        var valLen = UInt64("gemma3".utf8.count)
        withUnsafeBytes(of: &valLen) { gguf.append(contentsOf: $0) }
        gguf.append("gemma3".data(using: .utf8)!)
        // pad to look like a real model
        gguf.append(Data(repeating: 0, count: 4096))

        let digest = "deadbeef1234"
        try gguf.write(to: blobs.appendingPathComponent("sha256-\(digest)"))

        let manifest: [String: Any] = [
            "layers": [
                ["mediaType": "application/vnd.ollama.image.model", "digest": "sha256:\(digest)", "size": gguf.count]
            ]
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        try manifestData.write(to: manifests.appendingPathComponent("7b"))
        return root
    }

    func testScannerFindsOllamaModels() throws {
        let home = try makeFakeOllamaHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let scanner = OllamaScanner(ollamaHome: home)
        let models = scanner.scan()

        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models.first?.registryTag, "testmodel:7b")
        XCTAssertEqual(models.first?.architecture, .gemma)
        XCTAssertEqual(models.first?.source, .localOllama)
        XCTAssertTrue(models.first?.fileURL.path.contains("sha256-deadbeef1234") ?? false)
    }

    func testScannerWithMissingHomeReturnsEmpty() {
        let scanner = OllamaScanner(ollamaHome: URL(fileURLWithPath: "/nonexistent-xyz"))
        XCTAssertTrue(scanner.scan().isEmpty)
    }
}

final class ArchitectureMappingTests: XCTestCase {
    func testFamilyDetection() {
        XCTAssertEqual(architectureFamily(for: "inkling2_loop", name: "Inkling-2-Mini-Uncensored"), .inkling)
        XCTAssertEqual(architectureFamily(for: "gemma3", name: nil), .gemma)
        XCTAssertEqual(architectureFamily(for: "gptoss", name: "gpt-oss-20b"), .gptOss)
        XCTAssertEqual(architectureFamily(for: "qwen3", name: nil), .qwen)
        XCTAssertEqual(architectureFamily(for: "minicpm5_moe", name: "MiniCPM5-15B-A2.5B"), .minicpm)
        XCTAssertEqual(architectureFamily(for: "llama", name: "Llama 3.2"), .llama)
        XCTAssertEqual(architectureFamily(for: nil, name: "my-mistral-7b"), .mistral)
        XCTAssertEqual(architectureFamily(for: "something-else", name: nil), .unknown)
    }
}

final class LiveModelDirectoryTests: XCTestCase {
    func testExtractsFamiliesAndCleanQuantizedTags() {
        let searchHTML = """
        <a href="/library/gemma4">gemma4</a>
        <a href="/library/qwen3.8">qwen3.8</a>
        <a href="/library/gemma4">dup</a>
        """
        XCTAssertEqual(
            LiveModelDirectory.extractFamilies(fromSearchHTML: searchHTML),
            ["gemma4", "qwen3.8"]
        )

        let tagsHTML = """
        gemma4:e2b gemma4:e4b gemma4:12b gemma4:12b-mlx gemma4:31b-cloud gemma4:12b-it-bf16
        """
        XCTAssertEqual(
            LiveModelDirectory.extractQuantizedGGUFTags(for: "gemma4", fromTagsHTML: tagsHTML),
            ["e2b", "e4b", "12b"]
        )
    }

    func testBuildsSpecFromManifestWithExactBytesAndVision() throws {
        let json = """
        {
          "layers": [
            {"mediaType": "application/vnd.ollama.image.model", "digest": "sha256:aaa", "size": 3502493472},
            {"mediaType": "application/vnd.ollama.image.projector", "digest": "sha256:bbb", "size": 175115616}
          ]
        }
        """.data(using: .utf8)!
        let manifest = try JSONDecoder().decode(OllamaManifest.self, from: json)
        let spec = LiveModelDirectory.buildSpec(
            family: "gemma4",
            tag: "e2b",
            manifest: manifest,
            badge: "8 GB",
            summary: "Compacto"
        )
        XCTAssertEqual(spec?.ollamaTag, "gemma4:e2b")
        XCTAssertEqual(spec?.approximateBytes, 3502493472 + 175115616)
        XCTAssertEqual(spec?.isMultimodal, true)
    }

    func testRealStreamingProgressAndCancelFromOllamaRegistry() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ollama-dl-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        actor ProgressBox {
            var maxBytes: Int64 = 0
            var phases: [String] = []
            func record(_ p: DownloadProgress) {
                if p.bytesWritten > maxBytes { maxBytes = p.bytesWritten }
                if phases.last != p.phase { phases.append(p.phase) }
            }
        }

        let box = ProgressBox()
        let client = OllamaRegistryClient()

        let dlTask = Task {
            try await client.downloadModel(name: "qwen3", tag: "4b", into: tempDir) { progress in
                Task { await box.record(progress) }
            }
        }

        // Wait up to 8 seconds for at least 512 KB of real GGUF bytes to stream from registry.ollama.ai
        for _ in 0..<40 {
            let received = await box.maxBytes
            if received >= 512 * 1024 {
                dlTask.cancel()
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        dlTask.cancel()
        _ = try? await dlTask.value

        let finalReceived = await box.maxBytes
        let phases = await box.phases
        XCTAssertGreaterThan(finalReceived, 0, "Debería haber recibido bytes reales de registry.ollama.ai (fases: \(phases))")
    }
}
