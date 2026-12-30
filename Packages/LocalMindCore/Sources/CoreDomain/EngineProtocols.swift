import Foundation

public enum GenerationEvent: Sendable, Equatable {
    case thinkingDelta(String)
    case contentDelta(String)
    case toolCalls([ToolCallRequest])
    case finished(usage: GenerationUsage?)
    case failed(String)
}

public struct GenerationUsage: Codable, Sendable, Equatable {
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int
    public var tokensPerSecond: Double?
    public var ttftMs: Int?
    public var costUSD: Double?

    public init(
        promptTokens: Int,
        completionTokens: Int,
        totalTokens: Int,
        tokensPerSecond: Double? = nil,
        ttftMs: Int? = nil,
        costUSD: Double? = nil
    ) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.tokensPerSecond = tokensPerSecond
        self.ttftMs = ttftMs
        self.costUSD = costUSD
    }

    public func adding(_ other: GenerationUsage) -> GenerationUsage {
        let combinedCost: Double?
        switch (costUSD, other.costUSD) {
        case let (a?, b?): combinedCost = a + b
        case let (a?, nil): combinedCost = a
        case let (nil, b?): combinedCost = b
        case (nil, nil): combinedCost = nil
        }
        return GenerationUsage(
            promptTokens: promptTokens + other.promptTokens,
            completionTokens: completionTokens + other.completionTokens,
            totalTokens: totalTokens + other.totalTokens,
            tokensPerSecond: other.tokensPerSecond ?? tokensPerSecond,
            ttftMs: ttftMs ?? other.ttftMs,
            costUSD: combinedCost
        )
    }
}

public struct ToolCallRequest: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var arguments: String

    public init(id: String = UUID().uuidString, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct ToolDefinition: Codable, Sendable, Equatable {
    /// OpenAI tool type, e.g. "function".
    public var type: String = "function"
    public var function: Function

    public struct Function: Codable, Sendable, Equatable {
        public var name: String
        public var description: String
        /// Raw JSON Schema object for `parameters` as a string; serialized verbatim.
        public var parametersJSON: String

        public init(name: String, description: String, parametersJSON: String = #"{"type":"object","properties":{}}"#) {
            self.name = name
            self.description = description
            self.parametersJSON = parametersJSON
        }
    }

    public init(name: String, description: String, parametersJSON: String = #"{"type":"object","properties":{}}"#) {
        self.function = .init(name: name, description: description, parametersJSON: parametersJSON)
    }

    /// Serialized OpenAI-style tool payload.
    public var payload: [String: Any] {
        var functionPayload: [String: Any] = [
            "name": function.name,
            "description": function.description,
        ]
        if let data = function.parametersJSON.data(using: .utf8),
           let schema = try? JSONSerialization.jsonObject(with: data) {
            functionPayload["parameters"] = schema
        }
        return ["type": type, "function": functionPayload]
    }
}

public struct ChatCompletionParameters: Sendable {
    public var temperature: Double
    public var maxTokens: Int
    public var tools: [ToolDefinition]
    public var parallelToolCalls: Bool
    public var enableThinking: Bool
    public var cachePrompt: Bool

    public init(
        temperature: Double = 0.7,
        maxTokens: Int = 4096,
        tools: [ToolDefinition] = [],
        parallelToolCalls: Bool = true,
        enableThinking: Bool = false,
        cachePrompt: Bool = true
    ) {
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.tools = tools
        self.parallelToolCalls = parallelToolCalls
        self.enableThinking = enableThinking
        self.cachePrompt = cachePrompt
    }
}

public protocol LLMEngine: Sendable {
    var isRunning: Bool { get async }
    func start(with model: LocalModel) async throws
    func stop() async
    func chat(messages: [ChatMessage], parameters: ChatCompletionParameters) -> AsyncThrowingStream<GenerationEvent, Error>
    func embeddings(for text: [String]) async throws -> [[Float]]
}

public enum EngineError: LocalizedError, Sendable {
    case notRunning
    case modelNotFound
    case launchFailed(String)
    case connectionFailed(String)
    case decodingFailed(String)
    case aborted(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning: "Motor de IA no está en ejecución."
        case .modelNotFound: "Modelo no encontrado."
        case .launchFailed(let msg): "Fallo al iniciar el motor: \(msg)"
        case .connectionFailed(let msg): "Fallo de conexión al motor: \(msg)"
        case .decodingFailed(let msg): "Respuesta ilegible del motor: \(msg)"
        case .aborted(let msg): "Generación abortada: \(msg)"
        }
    }
}
