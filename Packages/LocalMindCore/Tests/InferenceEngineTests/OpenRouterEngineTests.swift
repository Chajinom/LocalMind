import XCTest
@testable import InferenceEngine
import CoreDomain

final class OpenRouterEngineTests: XCTestCase {

    func testSSEAccumulatorParsesTrailingUsageCostAndReasoning() throws {
        let chunks = [
            #"{"choices":[{"index":0,"delta":{"reasoning":"analizando estructura"},"finish_reason":null}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"Hola portafolio"},"finish_reason":null}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#,
            #"{"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":500,"total_tokens":1500,"cost":0.002}}"#,
        ]
        var acc = StreamingSSEAccumulator()
        var events: [GenerationEvent] = []
        for chunk in chunks {
            events.append(contentsOf: try acc.ingest(Data(chunk.utf8)))
        }
        events.append(contentsOf: acc.finalize())

        XCTAssertTrue(events.contains(.thinkingDelta("analizando estructura")))
        XCTAssertTrue(events.contains(.contentDelta("Hola portafolio")))

        let finishedEvents = events.compactMap { ev -> GenerationUsage? in
            if case .finished(let usage) = ev { return usage }
            return nil
        }
        XCTAssertEqual(finishedEvents.count, 1)
        XCTAssertEqual(finishedEvents.first?.promptTokens, 1000)
        XCTAssertEqual(finishedEvents.first?.completionTokens, 500)
        XCTAssertEqual(finishedEvents.first?.costUSD ?? -1, 0.002, accuracy: 1e-9)
    }

    func testOpenRouterPayloadIncludesUsageAndOmitsLlamaServerKeys() throws {
        let data = try OpenRouterEngine.buildPayload(
            modelID: "google/gemini-3-flash-preview",
            messages: [ChatMessage(role: .user, content: "Crea mi portafolio")],
            parameters: ChatCompletionParameters(
                temperature: 0.4,
                maxTokens: 2048,
                tools: [ToolDefinition(name: "fs_write", description: "Escribe archivo", parametersJSON: "{}")],
                enableThinking: true
            )
        )
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "google/gemini-3-flash-preview")
        XCTAssertEqual(json["stream"] as? Bool, true)
        let usage = try XCTUnwrap(json["usage"] as? [String: Any])
        XCTAssertEqual(usage["include"] as? Bool, true)
        let reasoning = try XCTUnwrap(json["reasoning"] as? [String: Any])
        XCTAssertEqual(reasoning["effort"] as? String, "medium")
        XCTAssertNil(json["cache_prompt"])
        XCTAssertNil(json["reasoning_budget"])
    }

    func testEnrichUsageFallsBackToEstimatedCostWhenMissing() {
        let model = OpenRouterCatalog.curatedModels
            .first { $0.id == "google/gemini-2.5-flash-lite" }!
            .toLocalModel()

        XCTAssertTrue(model.isCloud)
        XCTAssertEqual(model.tags, [.cloud])

        let fallback = OpenRouterEngine.enrichUsage(
            GenerationUsage(promptTokens: 100_000, completionTokens: 50_000, totalTokens: 150_000),
            model: model,
            startedAt: Date().addingTimeInterval(-2.0)
        )
        // 0.1M * $0.10 + 0.05M * $0.40 = $0.01 + $0.02 = $0.03
        XCTAssertEqual(fallback?.costUSD ?? -1, 0.03, accuracy: 1e-6)
        XCTAssertNotNil(fallback?.tokensPerSecond)

        let exact = OpenRouterEngine.enrichUsage(
            GenerationUsage(promptTokens: 100_000, completionTokens: 50_000, totalTokens: 150_000, costUSD: 0.0275),
            model: model,
            startedAt: Date().addingTimeInterval(-2.0)
        )
        XCTAssertEqual(exact?.costUSD ?? -1, 0.0275, accuracy: 1e-9)
    }

    func testGenerationUsageAccumulatesAcrossReActIterations() {
        let step1 = GenerationUsage(promptTokens: 500, completionTokens: 100, totalTokens: 600, tokensPerSecond: 40, costUSD: 0.001)
        let step2 = GenerationUsage(promptTokens: 800, completionTokens: 200, totalTokens: 1000, tokensPerSecond: 55, costUSD: 0.0025)
        let total = step1.adding(step2)
        XCTAssertEqual(total.promptTokens, 1300)
        XCTAssertEqual(total.completionTokens, 300)
        XCTAssertEqual(total.totalTokens, 1600)
        XCTAssertEqual(total.tokensPerSecond, 55)
        XCTAssertEqual(total.costUSD ?? -1, 0.0035, accuracy: 1e-9)
    }

    func testHybridEngineRoutesCloudWithoutLocalBinary() async throws {
        let cloudModel = OpenRouterCatalog.curatedModels[0].toLocalModel()
        let hybrid = HybridLLMEngine(localEngine: nil, cloudEngine: OpenRouterEngine(apiKey: ""))

        do {
            try await hybrid.start(with: cloudModel)
            XCTFail("Debe rechazar arranque sin API Key")
        } catch {
            // Expected missing key error
        }

        await hybrid.setOpenRouterAPIKey("sk-or-test-key")
        try await hybrid.start(with: cloudModel)
        let running = await hybrid.isRunning
        let backend = await hybrid.activeBackend
        XCTAssertTrue(running)
        XCTAssertEqual(backend, .cloud)
    }

    func testOpenRouterPayloadReloadsImageFromDiskWhenEphemeralURIIsStripped() throws {
        // Minimal valid 1x1 red PNG
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = try XCTUnwrap(Data(base64Encoded: pngBase64))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ref_\(UUID().uuidString).png")
        try pngData.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Simulate persisted attachment where ephemeralImageDataURI was stripped to nil
        let persistedAtt = ChatAttachment(
            kind: .image,
            displayName: tmp.lastPathComponent,
            filePath: tmp.path,
            fileSizeBytes: Int64(pngData.count),
            ephemeralImageDataURI: nil
        )
        let msg = ChatMessage(role: .user, content: "Usa esta imagen como referencia", attachments: [persistedAtt])
        let data = try OpenRouterEngine.buildPayload(
            modelID: "openai/gpt-6-luna",
            messages: [msg],
            parameters: ChatCompletionParameters()
        )
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0]["type"] as? String, "text")
        XCTAssertEqual(parts[1]["type"] as? String, "image_url")
        let imgObj = try XCTUnwrap(parts[1]["image_url"] as? [String: Any])
        let urlStr = try XCTUnwrap(imgObj["url"] as? String)
        XCTAssertTrue(urlStr.hasPrefix("data:image/"))
    }
}
