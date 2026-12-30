import Foundation
import CoreDomain

/// High-level LLM engine: owns the llama-server subprocess and streams
/// OpenAI-compatible chat completions over the private UNIX socket.
public actor LlamaEngine: LLMEngine {

    private let supervisor: LlamaServerSupervisor
    private let client: UnixSocketHTTPClient
    public private(set) var isRunning: Bool = false
    public private(set) var loadedModel: LocalModel?

    public init(binaryURL: URL, socketPath: String) {
        self.supervisor = LlamaServerSupervisor(binaryURL: binaryURL, socketPath: socketPath)
        self.client = UnixSocketHTTPClient(socketPath: socketPath)
    }

    public var supervisorState: LlamaServerSupervisor.State {
        get async { await supervisor.state }
    }

    public func start(with model: LocalModel) async throws {
        try await start(with: model, preferredContextTokens: nil)
    }

    public func start(with model: LocalModel, preferredContextTokens: Int?) async throws {
        let profile = HardwareProfile.detect()
        let extras = preferredContextTokens.map { ["--lm-ctx-override", String($0)] } ?? []
        do {
            try await supervisor.start(model: model, profile: profile, extraArguments: extras)
        } catch {
            // If speculative draft model fails on a specific architecture/RAM config, fallback cleanly without draft
            if model.draftModelURL != nil {
                var noDraft = model
                noDraft.draftModelURL = nil
                try await supervisor.start(model: noDraft, profile: profile, extraArguments: extras)
            } else {
                throw error
            }
        }
        loadedModel = model
        isRunning = true
    }

    public func stop() async {
        await supervisor.stop()
        isRunning = false
        loadedModel = nil
    }

    nonisolated public func chat(
        messages: [ChatMessage],
        parameters: ChatCompletionParameters
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        let client = self.client
        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    let payload = try Self.buildPayload(messages: messages, parameters: parameters)
                    var accumulator = StreamingSSEAccumulator()
                    for try await chunk in client.stream(method: "POST", path: "/v1/chat/completions", body: payload) {
                        for event in try accumulator.ingest(chunk) {
                            continuation.yield(event)
                            if case .finished = event {
                                continuation.finish()
                                return
                            }
                        }
                    }
                    for event in accumulator.finalize() {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func embeddings(for text: [String]) async throws -> [[Float]] {
        struct EmbeddingRequest: Encodable {
            let input: [String]
            let encoding_format: String
        }
        struct EmbeddingResponse: Decodable {
            struct Item: Decodable { let embedding: [Float] }
            let data: [Item]
        }
        let body = try JSONEncoder().encode(EmbeddingRequest(input: text, encoding_format: "float"))
        let response = try await client.request(method: "POST", path: "/v1/embeddings", body: body)
        guard response.statusCode == 200 else {
            throw EngineError.decodingFailed("Embeddings HTTP \(response.statusCode)")
        }
        let decoded = try JSONDecoder().decode(EmbeddingResponse.self, from: response.body)
        return decoded.data.map(\.embedding)
    }

    // MARK: - OpenAI payload

    static func buildPayload(messages: [ChatMessage], parameters: ChatCompletionParameters) throws -> Data {
        // Sanitize cross-turn history: drop empty/failed assistant bubbles and strip orphan `toolCalls`
        // that are not immediately followed by a `role == .tool` response (strict Jinja templates like Inkling/Gemma require pairing).
        let cleanedMessages: [ChatMessage] = messages.enumerated().compactMap { idx, msg in
            if msg.role == .assistant {
                if msg.status == .failed {
                    return nil
                }
                let hasNextTool = (idx + 1 < messages.count) && (messages[idx + 1].role == .tool)
                var adjusted = msg
                if !hasNextTool {
                    adjusted.toolCalls = nil
                }
                if adjusted.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    (adjusted.toolCalls == nil || adjusted.toolCalls!.isEmpty) {
                    return nil
                }
                return adjusted
            }
            return msg
        }

        let serializedMessages: [[String: Any]] = cleanedMessages.map { message in
            let imageURIs = message.attachments.compactMap { $0.resolvedImageDataURI() }
            let contentField: Any
            if message.role == .user && !imageURIs.isEmpty {
                var parts: [[String: Any]] = [
                    ["type": "text", "text": message.content.isEmpty ? "Describe y analiza esta imagen." : message.content]
                ]
                for uri in imageURIs {
                    parts.append(["type": "image_url", "image_url": ["url": uri]])
                }
                contentField = parts
            } else {
                contentField = message.content
            }

            var dict: [String: Any] = [
                "role": message.role.rawValue,
                "content": contentField,
            ]
            if let toolCalls = message.toolCalls, !toolCalls.isEmpty {
                dict["tool_calls"] = toolCalls.map { tc in
                    [
                        "id": tc.id,
                        "type": "function",
                        "function": [
                            "name": tc.name,
                            "arguments": Self.ensureValidJSONObjectString(tc.arguments, toolName: tc.name),
                        ],
                    ] as [String: Any]
                }
            }
            if message.role == .tool {
                if let callID = message.toolCallID {
                    dict["tool_call_id"] = callID
                }
                if let name = message.toolName {
                    dict["name"] = name
                }
            }
            return dict
        }

        let hasTools = !parameters.tools.isEmpty
        var dict: [String: Any] = [
            "messages": serializedMessages,
            "temperature": parameters.temperature,
            "max_tokens": parameters.maxTokens,
            "repeat_penalty": 1.08,
            "stream": true,
            "cache_prompt": parameters.cachePrompt,
            "chat_template_kwargs": [
                "enable_thinking": parameters.enableThinking,
                "reasoning_effort": parameters.enableThinking ? "medium" : (hasTools ? "low" : "none"),
            ],
        ]
        if parameters.enableThinking {
            // Reserve at least half of max_tokens for the visible answer so verbose loop/reasoning models
            // (e.g. Inkling 2 Mini) never exhaust max_tokens inside <thinking>.
            let thinkingCap = min(1024, max(256, parameters.maxTokens / 2))
            dict["reasoning_budget"] = thinkingCap
            dict["reasoning_budget_tokens"] = thinkingCap
        } else if hasTools {
            // Never pass `reasoning_budget: 0` when tools are active: Jinja templates like Inkling 2 Mini
            // unconditionally open `<|content_thinking|>` whenever `tools` is non-empty, and `reasoning_budget: 0`
            // forces an immediate `<|end_message|>` (0 output tokens). A micro-budget (192) keeps Fast+Tools working on all models!
            dict["reasoning_budget"] = 192
            dict["reasoning_budget_tokens"] = 192
        } else {
            dict["reasoning_budget"] = 0
            dict["reasoning_budget_tokens"] = 0
        }
        if !parameters.tools.isEmpty {
            dict["tools"] = parameters.tools.map(\.payload)
            dict["parallel_tool_calls"] = parameters.parallelToolCalls
        }
        return try JSONSerialization.data(withJSONObject: dict)
    }

    /// Protects `llama-server`'s strict C++ `nlohmann::json::parse` on historical `tool_calls[i].function.arguments`:
    /// repairs or replaces any truncated/unclosed JSON string and compacts huge already-executed HTML/code payloads.
    static func ensureValidJSONObjectString(_ raw: String, toolName: String = "") -> String {
        if let d = raw.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            if raw.count > 2_400, (toolName == "artifact_create" || toolName == "fs_write" || toolName == "skill_forge") {
                var slim = obj
                for heavyKey in ["html", "content", "script_code"] where (slim[heavyKey] as? String)?.count ?? 0 > 600 {
                    let count = (slim[heavyKey] as? String)?.count ?? 0
                    slim[heavyKey] = "[código ya procesado: \(count) caracteres]"
                }
                if let slimData = try? JSONSerialization.data(withJSONObject: slim),
                   let slimStr = String(data: slimData, encoding: .utf8) {
                    return slimStr
                }
            }
            return raw
        }

        // Attempt lightweight structural repair (close dangling escape + quote + braces)
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstBrace = candidate.firstIndex(of: "{") {
            candidate = String(candidate[firstBrace...])
        }
        var stack: [Character] = []
        var inString = false
        var escaped = false
        for c in candidate {
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"": inString = true
            case "{": stack.append("}")
            case "[": stack.append("]")
            case "}", "]":
                if stack.last == c { _ = stack.popLast() }
            default: break
            }
        }
        if inString {
            if escaped && candidate.last == "\\" { candidate.removeLast() }
            candidate.append("\"")
        }
        while let closer = stack.popLast() { candidate.append(closer) }

        if let d = candidate.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            var slim = obj
            for heavyKey in ["html", "content", "script_code"] where (slim[heavyKey] as? String)?.count ?? 0 > 600 {
                let count = (slim[heavyKey] as? String)?.count ?? 0
                slim[heavyKey] = "[código truncado/procesado: \(count) caracteres]"
            }
            if let slimData = try? JSONSerialization.data(withJSONObject: slim),
               let slimStr = String(data: slimData, encoding: .utf8) {
                return slimStr
            }
        }

        let safePreview = String(raw.prefix(180))
        if let fb = try? JSONSerialization.data(withJSONObject: ["_invalid_or_truncated_json": safePreview]),
           let str = String(data: fb, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    // MARK: - Single-chunk parser (kept for direct unit tests)

    static func parseSSEChunk(_ data: Data) throws -> [GenerationEvent] {
        var accumulator = StreamingSSEAccumulator()
        var events = try accumulator.ingest(data)
        if !events.contains(where: { if case .finished = $0 { return true }; return false }) {
            events.append(contentsOf: accumulator.flushPendingToolCalls())
        }
        return events
    }
}

/// Reassembles fragmented OpenAI-style SSE deltas (including multi-chunk `tool_calls`,
/// `llama-server` `timings.predicted_per_second`, and OpenRouter trailing `usage.cost` chunks).
public struct StreamingSSEAccumulator: Sendable {

    private struct PartialToolCall: Sendable {
        var id: String = UUID().uuidString
        var name: String = ""
        var arguments: String = ""
    }

    private var partialsByIndex: [Int: PartialToolCall] = [:]
    private var orderedIndices: [Int] = []
    private var didEmitFinish = false
    private var sawFinishWithoutUsage = false

    public init() {}

    public mutating func ingest(_ data: Data) throws -> [GenerationEvent] {
        struct Delta: Decodable {
            struct Choice: Decodable {
                struct DeltaBody: Decodable {
                    let content: String?
                    let reasoning_content: String?
                    let reasoning: String?
                    let tool_calls: [ToolCallDelta]?
                }
                struct ToolCallDelta: Decodable {
                    let index: Int?
                    let id: String?
                    let function: FunctionDelta?
                    struct FunctionDelta: Decodable {
                        let name: String?
                        let arguments: String?
                    }
                }
                let delta: DeltaBody?
                let finish_reason: String?
            }
            struct Usage: Decodable {
                let prompt_tokens: Int?
                let completion_tokens: Int?
                let total_tokens: Int?
                let tokens_per_second: Double?
                let predicted_per_second: Double?
                let cost: Double?
            }
            struct Timings: Decodable {
                let cache_n: Int?
                let prompt_n: Int?
                let predicted_n: Int?
                let predicted_per_second: Double?
            }
            let choices: [Choice]?
            let usage: Usage?
            let timings: Timings?
        }

        let decoded = try JSONDecoder().decode(Delta.self, from: data)
        var events: [GenerationEvent] = []

        func buildUsage() -> GenerationUsage? {
            guard decoded.usage != nil || decoded.timings != nil else { return nil }
            let tps = decoded.usage?.tokens_per_second
                ?? decoded.usage?.predicted_per_second
                ?? decoded.timings?.predicted_per_second
            let timingsPromptTokens = (decoded.timings?.cache_n ?? 0) + (decoded.timings?.prompt_n ?? 0)
            let promptTokens = decoded.usage?.prompt_tokens ?? timingsPromptTokens
            let completionTokens = decoded.usage?.completion_tokens ?? decoded.timings?.predicted_n ?? 0
            let totalTokens = decoded.usage?.total_tokens ?? (promptTokens + completionTokens)
            return GenerationUsage(
                promptTokens: promptTokens,
                completionTokens: completionTokens,
                totalTokens: totalTokens,
                tokensPerSecond: tps,
                costUSD: decoded.usage?.cost
            )
        }

        let choices = decoded.choices ?? []
        for choice in choices {
            if let thinking = choice.delta?.reasoning_content ?? choice.delta?.reasoning, !thinking.isEmpty {
                events.append(.thinkingDelta(thinking))
            }
            if let content = choice.delta?.content, !content.isEmpty {
                events.append(.contentDelta(content))
            }
            if let toolCalls = choice.delta?.tool_calls {
                for (offset, tc) in toolCalls.enumerated() {
                    let idx = tc.index ?? offset
                    if partialsByIndex[idx] == nil {
                        partialsByIndex[idx] = PartialToolCall()
                        orderedIndices.append(idx)
                    }
                    if let id = tc.id, !id.isEmpty {
                        partialsByIndex[idx]?.id = id
                    }
                    if let name = tc.function?.name, !name.isEmpty {
                        partialsByIndex[idx]?.name += name
                    }
                    if let args = tc.function?.arguments {
                        partialsByIndex[idx]?.arguments += args
                    }
                }
            }
            if let reason = choice.finish_reason, reason != "null" {
                events.append(contentsOf: flushPendingToolCalls())
                if let usage = buildUsage() {
                    didEmitFinish = true
                    sawFinishWithoutUsage = false
                    events.append(.finished(usage: usage))
                } else {
                    sawFinishWithoutUsage = true
                }
            }
        }

        // OpenAI / OpenRouter trailing usage-only chunk (`choices: []`, `usage: {...}`).
        if choices.isEmpty, !didEmitFinish, let usage = buildUsage() {
            events.append(contentsOf: flushPendingToolCalls())
            didEmitFinish = true
            sawFinishWithoutUsage = false
            events.append(.finished(usage: usage))
        }

        return events
    }

    public mutating func flushPendingToolCalls() -> [GenerationEvent] {
        guard !orderedIndices.isEmpty else { return [] }
        let completed: [ToolCallRequest] = orderedIndices.compactMap { idx in
            guard let partial = partialsByIndex[idx], !partial.name.isEmpty else { return nil }
            let args = partial.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "{}"
                : partial.arguments
            return ToolCallRequest(id: partial.id, name: partial.name, arguments: args)
        }
        partialsByIndex.removeAll()
        orderedIndices.removeAll()
        return completed.isEmpty ? [] : [.toolCalls(completed)]
    }

    public mutating func finalize() -> [GenerationEvent] {
        var events = flushPendingToolCalls()
        if !didEmitFinish && (sawFinishWithoutUsage || !events.isEmpty) {
            didEmitFinish = true
            sawFinishWithoutUsage = false
            events.append(.finished(usage: nil))
        }
        return events
    }
}
