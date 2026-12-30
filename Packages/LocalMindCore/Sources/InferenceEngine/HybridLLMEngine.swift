import Foundation
import CoreDomain

/// Routes inference transparently between the local `LlamaEngine` (UNIX socket) and
/// the optional `OpenRouterEngine` (HTTPS cloud). Switching to a cloud model automatically
/// stops `llama-server` to free 100% of local RAM (crucial on 8 GB MacBook Air).
public actor HybridLLMEngine: LLMEngine {

    public enum ActiveBackend: Sendable, Equatable {
        case none
        case local
        case cloud
    }

    private let localEngine: LlamaEngine?
    private let cloudEngine: OpenRouterEngine
    public private(set) var activeBackend: ActiveBackend = .none
    public private(set) var loadedModel: LocalModel?

    public init(localEngine: LlamaEngine?, cloudEngine: OpenRouterEngine = OpenRouterEngine()) {
        self.localEngine = localEngine
        self.cloudEngine = cloudEngine
    }

    public var isRunning: Bool {
        get async {
            switch activeBackend {
            case .none: return false
            case .local: return await localEngine?.isRunning ?? false
            case .cloud: return await cloudEngine.isRunning
            }
        }
    }

    public func setOpenRouterAPIKey(_ key: String) async {
        await cloudEngine.setAPIKey(key)
    }

    public func start(with model: LocalModel) async throws {
        try await start(with: model, preferredContextTokens: nil)
    }

    public func start(with model: LocalModel, preferredContextTokens: Int?) async throws {
        if model.isCloud {
            if let localEngine, await localEngine.isRunning {
                await localEngine.stop()
            }
            try await cloudEngine.start(with: model)
            activeBackend = .cloud
            loadedModel = model
        } else {
            await cloudEngine.stop()
            guard let localEngine else {
                throw EngineError.launchFailed("Binario llama-server no encontrado para modelos locales.")
            }
            try await localEngine.start(with: model, preferredContextTokens: preferredContextTokens)
            activeBackend = .local
            loadedModel = model
        }
    }

    public func stop() async {
        await localEngine?.stop()
        await cloudEngine.stop()
        activeBackend = .none
        loadedModel = nil
    }

    nonisolated public func chat(
        messages: [ChatMessage],
        parameters: ChatCompletionParameters
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let target: (any LLMEngine)? = await self.currentTargetEngine()
                guard let target else {
                    continuation.finish(throwing: EngineError.notRunning)
                    return
                }
                do {
                    for try await event in target.chat(messages: messages, parameters: parameters) {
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
        guard let localEngine else { throw EngineError.notRunning }
        return try await localEngine.embeddings(for: text)
    }

    private func currentTargetEngine() -> (any LLMEngine)? {
        switch activeBackend {
        case .local: return localEngine
        case .cloud: return cloudEngine
        case .none: return nil
        }
    }
}
