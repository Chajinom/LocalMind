import Foundation
import CoreDomain

/// Cloud LLM engine backed by OpenRouter's OpenAI-compatible streaming API.
/// Reports real per-turn USD costs directly from OpenRouter `usage.cost` (with pricing fallback).
public actor OpenRouterEngine: LLMEngine {

    public static let apiBaseURL = URL(string: "https://openrouter.ai/api/v1")!

    private var apiKey: String = ""
    public private(set) var isRunning: Bool = false
    public private(set) var loadedModel: LocalModel?

    public init(apiKey: String = "") {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setAPIKey(_ key: String) {
        apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func hasAPIKey() -> Bool {
        !apiKey.isEmpty
    }

    public func start(with model: LocalModel) async throws {
        guard model.isCloud, let modelID = model.cloudModelID, !modelID.isEmpty else {
            throw EngineError.modelNotFound
        }
        guard !apiKey.isEmpty else {
            throw EngineError.launchFailed("Configura tu API Key de OpenRouter en Ajustes → Nube & Costos.")
        }
        loadedModel = model
        isRunning = true
    }

    public func stop() async {
        isRunning = false
        loadedModel = nil
    }

    nonisolated public func chat(
        messages: [ChatMessage],
        parameters: ChatCompletionParameters
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (key, model) = await self.activeCredentials()
                    guard !key.isEmpty else {
                        throw EngineError.launchFailed("Falta la API Key de OpenRouter.")
                    }
                    guard let model, let modelID = model.cloudModelID else {
                        throw EngineError.notRunning
                    }

                    let payload = try Self.buildPayload(
                        modelID: modelID,
                        messages: messages,
                        parameters: parameters
                    )

                    var request = URLRequest(url: Self.apiBaseURL.appendingPathComponent("chat/completions"))
                    request.httpMethod = "POST"
                    request.httpBody = payload
                    request.timeoutInterval = 180
                    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("https://localmind.app", forHTTPHeaderField: "HTTP-Referer")
                    request.setValue("LocalMind", forHTTPHeaderField: "X-Title")

                    let startedAt = Date()
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw EngineError.connectionFailed("Respuesta inválida de OpenRouter.")
                    }
                    if http.statusCode != 200 {
                        var errorBody = Data()
                        for try await byte in bytes {
                            errorBody.append(byte)
                            if errorBody.count > 4_096 { break }
                        }
                        let message = Self.extractErrorMessage(from: errorBody, statusCode: http.statusCode)
                        throw EngineError.connectionFailed(message)
                    }

                    var accumulator = StreamingSSEAccumulator()
                    var emittedFinished = false

                    for try await line in bytes.lines {
                        if Task.isCancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty || trimmed.hasPrefix(":") { continue }
                        guard trimmed.hasPrefix("data:") else { continue }
                        let payloadStr = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payloadStr == "[DONE]" { break }
                        guard let chunkData = payloadStr.data(using: .utf8) else { continue }

                        if let errMsg = Self.extractStreamError(from: chunkData) {
                            throw EngineError.aborted(errMsg)
                        }

                        for event in try accumulator.ingest(chunkData) {
                            switch event {
                            case .finished(let rawUsage):
                                let enriched = Self.enrichUsage(rawUsage, model: model, startedAt: startedAt)
                                emittedFinished = true
                                continuation.yield(.finished(usage: enriched))
                            default:
                                continuation.yield(event)
                            }
                        }
                    }

                    for event in accumulator.finalize() {
                        if case .finished(let rawUsage) = event {
                            if !emittedFinished {
                                let enriched = Self.enrichUsage(rawUsage, model: model, startedAt: startedAt)
                                emittedFinished = true
                                continuation.yield(.finished(usage: enriched))
                            }
                        } else {
                            continuation.yield(event)
                        }
                    }
                    if !emittedFinished {
                        continuation.yield(.finished(usage: nil))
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
        throw EngineError.notRunning
    }

    private func activeCredentials() -> (String, LocalModel?) {
        (apiKey, loadedModel)
    }

    // MARK: - Payload & Cost helpers

    public static func buildPayload(
        modelID: String,
        messages: [ChatMessage],
        parameters: ChatCompletionParameters
    ) throws -> Data {
        let cleanedMessages: [ChatMessage] = messages.enumerated().compactMap { idx, msg in
            if msg.role == .assistant {
                if msg.status == .failed { return nil }
                let hasNextTool = (idx + 1 < messages.count) && (messages[idx + 1].role == .tool)
                var adjusted = msg
                if !hasNextTool { adjusted.toolCalls = nil }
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
                            "arguments": LlamaEngine.ensureValidJSONObjectString(tc.arguments, toolName: tc.name),
                        ],
                    ] as [String: Any]
                }
            }
            if message.role == .tool {
                if let callID = message.toolCallID { dict["tool_call_id"] = callID }
                if let name = message.toolName { dict["name"] = name }
            }
            return dict
        }

        var dict: [String: Any] = [
            "model": modelID,
            "messages": serializedMessages,
            "temperature": parameters.temperature,
            "max_tokens": parameters.maxTokens,
            "stream": true,
            "usage": ["include": true],
        ]
        dict["reasoning"] = ["effort": parameters.enableThinking ? "medium" : "low"]
        if !parameters.tools.isEmpty {
            dict["tools"] = parameters.tools.map(\.payload)
            dict["parallel_tool_calls"] = parameters.parallelToolCalls
        }
        return try JSONSerialization.data(withJSONObject: dict)
    }

    public static func enrichUsage(_ raw: GenerationUsage?, model: LocalModel, startedAt: Date) -> GenerationUsage? {
        guard var usage = raw else { return nil }
        let elapsed = max(0.05, Date().timeIntervalSince(startedAt))
        if usage.tokensPerSecond == nil, usage.completionTokens > 0 {
            usage.tokensPerSecond = Double(usage.completionTokens) / elapsed
        }
        if usage.costUSD == nil {
            usage.costUSD = model.estimatedCostUSD(
                promptTokens: usage.promptTokens,
                completionTokens: usage.completionTokens
            )
        }
        return usage
    }

    private static func extractErrorMessage(from data: Data, statusCode: Int) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any],
           let msg = err["message"] as? String, !msg.isEmpty {
            return "OpenRouter (\(statusCode)): \(msg)"
        }
        let fallback = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "OpenRouter devolvió HTTP \(statusCode)." : "OpenRouter (\(statusCode)): \(fallback.prefix(240))"
    }

    private static func extractStreamError(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any],
              let msg = err["message"] as? String, !msg.isEmpty else {
            return nil
        }
        return "OpenRouter: \(msg)"
    }

    // MARK: - Credits & Live Model Pricing

    public static func fetchCredits(apiKey: String) async throws -> OpenRouterCreditsInfo {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EngineError.launchFailed("Ingresa una API Key de OpenRouter primero.")
        }
        var request = URLRequest(url: apiBaseURL.appendingPathComponent("credits"))
        request.timeoutInterval = 15
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw EngineError.connectionFailed("No se pudo conectar con OpenRouter.")
        }
        guard http.statusCode == 200 else {
            throw EngineError.connectionFailed(extractErrorMessage(from: data, statusCode: http.statusCode))
        }
        struct CreditsEnvelope: Decodable {
            struct Body: Decodable {
                let total_credits: Double?
                let total_usage: Double?
            }
            let data: Body
        }
        let decoded = try JSONDecoder().decode(CreditsEnvelope.self, from: data)
        return OpenRouterCreditsInfo(
            totalCreditsUSD: decoded.data.total_credits ?? 0,
            totalUsageUSD: decoded.data.total_usage ?? 0
        )
    }

    public static func fetchModelSpec(modelID: String) async throws -> CloudModelSpec? {
        let target = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        var request = URLRequest(url: apiBaseURL.appendingPathComponent("models"))
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }

        struct ModelsEnvelope: Decodable {
            struct Item: Decodable {
                struct Pricing: Decodable {
                    let prompt: String?
                    let completion: String?
                }
                struct Architecture: Decodable {
                    let input_modalities: [String]?
                }
                let id: String
                let name: String?
                let description: String?
                let context_length: Int?
                let pricing: Pricing?
                let architecture: Architecture?
            }
            let data: [Item]
        }
        let decoded = try JSONDecoder().decode(ModelsEnvelope.self, from: data)
        guard let item = decoded.data.first(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame }) else {
            return nil
        }
        let promptPerToken = Double(item.pricing?.prompt ?? "0") ?? 0
        let completionPerToken = Double(item.pricing?.completion ?? "0") ?? 0
        let provider = item.id.split(separator: "/").first.map { String($0).capitalized } ?? "OpenRouter"
        let cleanName: String = {
            if let name = item.name, let colon = name.firstIndex(of: ":") {
                let after = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !after.isEmpty { return after }
            }
            return item.name ?? item.id
        }()
        let hasImage = item.architecture?.input_modalities?.contains("image") ?? false
        return CloudModelSpec(
            id: item.id,
            displayName: cleanName,
            providerName: provider,
            summary: String((item.description ?? "").prefix(140)),
            promptPricePerMillion: max(0, promptPerToken * 1_000_000.0),
            completionPricePerMillion: max(0, completionPerToken * 1_000_000.0),
            contextLength: item.context_length ?? 128_000,
            isMultimodal: hasImage
        )
    }
}
