import XCTest
@testable import InferenceEngine
import CoreDomain

final class GGUFInspectorTests: XCTestCase {

    /// Builds a minimal valid GGUF v3 file with two string KV entries + one uint32.
    private func makeGGUF(pairs: [(String, Any)]) throws -> URL {
        var data = Data()
        data.append("GGUF".data(using: .utf8)!)
        var version: UInt32 = 3
        var tensorCount: UInt64 = 0
        var kvCount = UInt64(pairs.count)
        withUnsafeBytes(of: &version) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &tensorCount) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &kvCount) { data.append(contentsOf: $0) }

        func appendString(_ s: String) {
            var len = UInt64(s.utf8.count)
            withUnsafeBytes(of: &len) { data.append(contentsOf: $0) }
            data.append(s.data(using: .utf8)!)
        }

        for (key, value) in pairs {
            appendString(key)
            if let str = value as? String {
                var type: UInt32 = 8 // STRING
                withUnsafeBytes(of: &type) { data.append(contentsOf: $0) }
                appendString(str)
            } else if let num = value as? UInt32 {
                var type: UInt32 = 4 // UINT32
                withUnsafeBytes(of: &type) { data.append(contentsOf: $0) }
                var v = num
                withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
            }
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).gguf")
        try data.write(to: url)
        return url
    }

    func testParsesArchitectureAndName() throws {
        let url = try makeGGUF(pairs: [
            ("general.architecture", "gemma3"),
            ("general.name", "Gemma 4 12B Instruct"),
            ("gemma3.context_length", UInt32(131072)),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let meta = try GGUFInspector().inspect(url: url)
        XCTAssertEqual(meta.architecture, "gemma3")
        XCTAssertEqual(meta.name, "Gemma 4 12B Instruct")
        XCTAssertEqual(meta.contextLength, 131072)
    }

    func testRejectsNonGGUF() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bad-\(UUID().uuidString).gguf")
        try Data("not a model".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try GGUFInspector().inspect(url: url))
    }
}

final class SSEParsingTests: XCTestCase {

    func testParsesOpenAIDelta() throws {
        let json = #"{"choices":[{"delta":{"content":"Hola"},"finish_reason":null}]}"#
        let events = try LlamaEngine.parseSSEChunk(Data(json.utf8))
        guard case .contentDelta("Hola") = events.first else {
            return XCTFail("Se esperaba contentDelta, llegó \(events)")
        }
    }

    func testParsesFinishWithUsage() throws {
        let json = #"{"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":20,"total_tokens":30,"tokens_per_second":42.5}}"#
        let events = try LlamaEngine.parseSSEChunk(Data(json.utf8))
        guard case .finished(let usage) = events.last else {
            return XCTFail("Se esperaba finished, llegó \(events)")
        }
        XCTAssertEqual(usage?.tokensPerSecond, 42.5)
    }

    func testParsesThinkingDelta() throws {
        let json = #"{"choices":[{"delta":{"reasoning_content":"pensando"},"finish_reason":null}]}"#
        let events = try LlamaEngine.parseSSEChunk(Data(json.utf8))
        guard case .thinkingDelta("pensando") = events.first else {
            return XCTFail("Se esperaba thinkingDelta, llegó \(events)")
        }
    }

    func testAccumulatesFragmentedToolCallDeltas() throws {
        let chunks = [
            #"{"choices":[{"finish_reason":null,"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_42","type":"function","function":{"name":"fs_list","arguments":"{"}}]}}]}"#,
            #"{"choices":[{"finish_reason":null,"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"path\":\"/tmp\"}"}}]}}]}"#,
            #"{"choices":[{"finish_reason":"tool_calls","index":0,"delta":{}}],"timings":{"prompt_n":12,"predicted_n":8,"predicted_per_second":14.5}}"#,
        ]
        var accumulator = StreamingSSEAccumulator()
        var allEvents: [GenerationEvent] = []
        for chunk in chunks {
            allEvents.append(contentsOf: try accumulator.ingest(Data(chunk.utf8)))
        }
        guard case .toolCalls(let calls) = allEvents.first else {
            return XCTFail("Se esperaba .toolCalls, llegó \(allEvents)")
        }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.id, "call_42")
        XCTAssertEqual(calls.first?.name, "fs_list")
        XCTAssertEqual(calls.first?.arguments, #"{"path":"/tmp"}"#)

        guard case .finished(let usage) = allEvents.last else {
            return XCTFail("Se esperaba .finished")
        }
        XCTAssertEqual(usage?.tokensPerSecond, 14.5)
    }

    func testTimingsCacheTokensCountTowardPromptUsage() throws {
        let json = #"{"choices":[{"delta":{},"finish_reason":"stop"}],"timings":{"cache_n":1180,"prompt_n":74,"predicted_n":8,"predicted_per_second":14.5}}"#
        let events = try LlamaEngine.parseSSEChunk(Data(json.utf8))
        guard case .finished(let usage) = events.last else {
            return XCTFail("Se esperaba finished, llegó \(events)")
        }
        XCTAssertEqual(usage?.promptTokens, 1254)
        XCTAssertEqual(usage?.completionTokens, 8)
        XCTAssertEqual(usage?.totalTokens, 1262)
    }
}

final class HTTPParsingTests: XCTestCase {

    func testParsesResponse() throws {
        let raw = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"ok\":true}"
        let response = try UnixSocketHTTPClient.parseResponse(Data(raw.utf8))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.headers["content-type"], "application/json")
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "{\"ok\":true}")
    }

    func testParsesChunkedResponse() throws {
        let raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nWiki\r\n5\r\npedia\r\n0\r\n\r\n"
        let response = try UnixSocketHTTPClient.parseResponse(Data(raw.utf8))
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "Wikipedia")
    }
}

final class AdaptiveSlotsAndInklingTests: XCTestCase {

    func testHardwareAdaptiveParallelSlotsAndEngineBudget() throws {
        let gb: Int64 = 1_073_741_824
        let neo8GB = HardwareProfile(totalMemoryBytes: 8 * gb, usableVRAMBytes: 6 * gb, cpuBrand: "Apple A18", isAppleSilicon: true)
        let m4_16GB = HardwareProfile(totalMemoryBytes: 16 * gb, usableVRAMBytes: 12 * gb, cpuBrand: "Apple M4", isAppleSilicon: true)
        let studio64GB = HardwareProfile(totalMemoryBytes: 64 * gb, usableVRAMBytes: 54 * gb, cpuBrand: "Apple M4 Max", isAppleSilicon: true)

        let qwen4B = LocalModel(
            displayName: "Qwen3.5-4B",
            fileURL: URL(fileURLWithPath: "/tmp/q4b.gguf"),
            fileSizeBytes: Int64(2.6 * Double(gb)),
            architecture: .qwen,
            source: .downloadedHuggingFace,
            estimatedVRAMBytes: Int64(2.6 * Double(gb)),
            hardwareFit: .comfortable
        )
        let inklingIQ2 = LocalModel(
            displayName: "Inkling-2-Mini-IQ2_M",
            fileURL: URL(fileURLWithPath: "/tmp/inkling.gguf"),
            fileSizeBytes: Int64(8.1 * Double(gb)),
            architecture: .inkling,
            source: .downloadedHuggingFace,
            estimatedVRAMBytes: Int64(8.1 * Double(gb)),
            hardwareFit: .comfortable
        )
        let inklingQ4Risky = LocalModel(
            displayName: "Inkling-2-Mini-Q4_K",
            fileURL: URL(fileURLWithPath: "/tmp/inkling-q4.gguf"),
            fileSizeBytes: Int64(16.5 * Double(gb)),
            architecture: .inkling,
            source: .downloadedHuggingFace,
            estimatedVRAMBytes: Int64(16.5 * Double(gb)),
            hardwareFit: .risky
        )

        XCTAssertEqual(LlamaServerSupervisor.parallelSlots(for: qwen4B, profile: neo8GB), 2)
        XCTAssertEqual(LlamaServerSupervisor.parallelSlots(for: inklingIQ2, profile: neo8GB), 1)
        XCTAssertEqual(LlamaServerSupervisor.parallelSlots(for: qwen4B, profile: m4_16GB), 3)
        XCTAssertEqual(LlamaServerSupervisor.parallelSlots(for: inklingIQ2, profile: m4_16GB), 1)
        XCTAssertEqual(LlamaServerSupervisor.parallelSlots(for: inklingIQ2, profile: studio64GB), 4)

        let riskyArgs = LlamaServerSupervisor.arguments(
            model: inklingQ4Risky,
            profile: m4_16GB,
            socketPath: "/tmp/engine.sock",
            extraArguments: []
        )
        XCTAssertTrue(riskyArgs.contains("--engine-budget-mib"))
    }

    func testReasoningBudgetTokensMappedForFastAndDeepModes() throws {
        let fastData = try LlamaEngine.buildPayload(
            messages: [ChatMessage(role: .user, content: "Hola")],
            parameters: ChatCompletionParameters(maxTokens: 1024, enableThinking: false)
        )
        let fastJSON = try JSONSerialization.jsonObject(with: fastData) as? [String: Any]
        XCTAssertEqual(fastJSON?["reasoning_budget_tokens"] as? Int, 0)
        let fastKwargs = fastJSON?["chat_template_kwargs"] as? [String: Any]
        XCTAssertEqual(fastKwargs?["reasoning_effort"] as? String, "none")

        let deepData = try LlamaEngine.buildPayload(
            messages: [ChatMessage(role: .user, content: "Explica")],
            parameters: ChatCompletionParameters(maxTokens: 1200, enableThinking: true)
        )
        let deepJSON = try JSONSerialization.jsonObject(with: deepData) as? [String: Any]
        XCTAssertEqual(deepJSON?["reasoning_budget_tokens"] as? Int, 600)
        let deepKwargs = deepJSON?["chat_template_kwargs"] as? [String: Any]
        XCTAssertEqual(deepKwargs?["reasoning_effort"] as? String, "medium")
    }

    func testMultimodalVisionPayloadAndTightInkling16KPerSlot() throws {
        let imgAttachment = ChatAttachment(
            kind: .image,
            displayName: "captura.jpg",
            filePath: "/tmp/captura.jpg",
            fileSizeBytes: 84_000,
            ephemeralImageDataURI: "data:image/jpeg;base64,AAAA"
        )
        let msg = ChatMessage(role: .user, content: "¿Qué ves en esta captura?", attachments: [imgAttachment])
        let payloadData = try LlamaEngine.buildPayload(messages: [msg], parameters: ChatCompletionParameters())
        let root = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        let msgs = root?["messages"] as? [[String: Any]]
        let parts = msgs?.first?["content"] as? [[String: Any]]
        XCTAssertEqual(parts?.count, 2)
        XCTAssertEqual(parts?.first?["type"] as? String, "text")
        XCTAssertEqual(parts?.dropFirst().first?["type"] as? String, "image_url")
        XCTAssertNil(imgAttachment.strippedForPersistence.ephemeralImageDataURI)

        let gb: Int64 = 1_073_741_824
        let m4_16GB = HardwareProfile(totalMemoryBytes: 16 * gb, usableVRAMBytes: 12 * gb, cpuBrand: "Apple M4", isAppleSilicon: true)
        let inklingTight = LocalModel(
            displayName: "Inkling-2-Mini-Uncensored-AD-IQ2_M",
            fileURL: URL(fileURLWithPath: "/tmp/inkling.gguf"),
            fileSizeBytes: Int64(8.1 * Double(gb)),
            architecture: .inkling,
            source: .downloadedHuggingFace,
            estimatedVRAMBytes: Int64(8.2 * Double(gb)),
            hardwareFit: .tight,
            contextLength: 262_144
        )
        let args = LlamaServerSupervisor.arguments(
            model: inklingTight,
            profile: m4_16GB,
            socketPath: "/tmp/engine.sock",
            extraArguments: []
        )
        // Tight 8.1 GB Inkling on 16 GB M4 uses `-fit on` (dynamic Metal VRAM fitting), `-np 1`, `-kvu`, and 32K unified pool to prevent Metal OOM (`kIOGPUCommandBufferCallbackErrorOutOfMemory`).
        XCTAssertTrue(args.contains("-kvu"))
        XCTAssertTrue(args.contains("-fit"))
        if let fitIdx = args.firstIndex(of: "-fit"), fitIdx + 1 < args.count {
            XCTAssertEqual(args[fitIdx + 1], "on")
        }
        XCTAssertFalse(args.contains("-ngl"))
        if let cIdx = args.firstIndex(of: "-c"), cIdx + 1 < args.count {
            XCTAssertEqual(args[cIdx + 1], "32768")
        } else {
            XCTFail("Falta bandera -c")
        }

        // Comfortable 2.6 GB Qwen 3.5-4B on 16 GB M4 keeps full `-ngl 999` + 128K (`131072`) unified pool!
        let qwenComfortable = LocalModel(
            displayName: "DeepSeek-V4-Pro-Qwen3.5-4B",
            fileURL: URL(fileURLWithPath: "/tmp/qwen.gguf"),
            fileSizeBytes: Int64(2.6 * Double(gb)),
            architecture: .qwen,
            source: .downloadedHuggingFace,
            estimatedVRAMBytes: Int64(2.8 * Double(gb)),
            hardwareFit: .comfortable,
            contextLength: 262_144
        )
        let qwenArgs = LlamaServerSupervisor.arguments(
            model: qwenComfortable,
            profile: m4_16GB,
            socketPath: "/tmp/engine.sock",
            extraArguments: []
        )
        XCTAssertTrue(qwenArgs.contains("-ngl"))
        if let qcIdx = qwenArgs.firstIndex(of: "-c"), qcIdx + 1 < qwenArgs.count {
            XCTAssertEqual(qwenArgs[qcIdx + 1], "131072")
        }

        // Regression test 1: Paired `[assistant(brokenToolCalls), tool]` repairs truncated JSON (`[json.exception.parse_error.101]`).
        let brokenArgs = #"{"title":"Depuración","dataset_path":"/tmp/x.json","html":"<!DOCTYPE html>\n<tbody id=\"tbody\"></tbody>\n\"#
        let pairedAssistant = ChatMessage(
            role: .assistant,
            content: "",
            toolCalls: [ToolCallRequest(id: "call_1", name: "artifact_create", arguments: brokenArgs)]
        )
        let pairedTool = ChatMessage(role: .tool, content: "OK", toolCallID: "call_1", toolName: "artifact_create")
        let repairedPayload = try LlamaEngine.buildPayload(
            messages: [pairedAssistant, pairedTool],
            parameters: ChatCompletionParameters()
        )
        let rootObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: repairedPayload) as? [String: Any])
        let outMsgs = try XCTUnwrap(rootObj["messages"] as? [[String: Any]])
        let outTCs = try XCTUnwrap(outMsgs.first?["tool_calls"] as? [[String: Any]])
        let fn = try XCTUnwrap(outTCs.first?["function"] as? [String: Any])
        let safeArgsStr = try XCTUnwrap(fn["arguments"] as? String)
        let parsedSafe = try JSONSerialization.jsonObject(with: Data(safeArgsStr.utf8))
        XCTAssertTrue(parsedSafe is [String: Any], "safeArgsStr debe ser JSON válido siempre: \(safeArgsStr)")

        // Regression test 2: Fast mode + Tools (`enableThinking: false` + non-empty `tools`) must NOT set `reasoning_budget: 0`
        // (which forces immediate `<|end_message|>` / 0 tokens on Inkling 2 Mini when tools open `<|content_thinking|>`).
        let fastWithToolsData = try LlamaEngine.buildPayload(
            messages: [ChatMessage(role: .user, content: "Haz un HTML")],
            parameters: ChatCompletionParameters(
                maxTokens: 4096,
                tools: [ToolDefinition(name: "artifact_create", description: "HTML", parametersJSON: "{}")],
                enableThinking: false
            )
        )
        let fastToolsObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: fastWithToolsData) as? [String: Any])
        XCTAssertEqual(fastToolsObj["reasoning_budget"] as? Int, 192, "Debe limitar el pensamiento a 192 tokens (nunca 0 ni ilimitado) cuando hay tools en modo Rápido")
        XCTAssertEqual(fastToolsObj["reasoning_budget_tokens"] as? Int, 192)
    }

    func testMiniCPMLaunchProfileUsesMinPZeroAndDSpark() throws {
        let gb: Int64 = 1_073_741_824
        let profile = HardwareProfile(totalMemoryBytes: 16 * gb, usableVRAMBytes: 12 * gb, cpuBrand: "Apple M4", isAppleSilicon: true)
        let draftURL = URL(fileURLWithPath: "/tmp/MiniCPM5-15B-A2.5B-Q4_K_M.draft.gguf")
        let model = LocalModel(
            displayName: "MiniCPM5-15B-A2.5B-Q4_K_M",
            fileURL: URL(fileURLWithPath: "/tmp/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"),
            fileSizeBytes: Int64(8.5 * Double(gb)),
            architecture: .minicpm,
            source: .downloadedHuggingFace,
            estimatedVRAMBytes: Int64(8.5 * Double(gb)),
            hardwareFit: .tight,
            draftModelURL: draftURL,
            contextLength: 524_288
        )

        let args = LlamaServerSupervisor.arguments(
            model: model,
            profile: profile,
            socketPath: "/tmp/engine.sock",
            extraArguments: []
        )

        func value(after flag: String) -> String? {
            guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
            return args[index + 1]
        }
        XCTAssertEqual(value(after: "--min-p"), "0")
        XCTAssertEqual(value(after: "--spec-type"), "draft-dspark")
        XCTAssertEqual(value(after: "--spec-draft-n-max"), "7")
        XCTAssertEqual(value(after: "--spec-draft-p-min"), "0")
        XCTAssertEqual(value(after: "-c"), "32768")
        XCTAssertEqual(value(after: "-np"), "1")
    }
}
