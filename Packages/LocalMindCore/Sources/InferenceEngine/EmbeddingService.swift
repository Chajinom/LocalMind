import Foundation
import Darwin
import CoreDomain

/// Supervised `llama-server --embeddings` subprocess serving EmbeddingGemma over a private
/// UNIX socket, mirroring the main engine's crash-isolation philosophy: if the embedding
/// server dies, only the subprocess is lost; the app keeps its state and the next embed
/// call lazily relaunches it.
///
/// RAM profile: EmbeddingGemma Q8_0 is ~330 MB weights + tiny KV, resident only while needed.
public actor EmbeddingService: NeuralEmbeddingProvider {

    public enum State: Sendable, Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    public enum EmbedError: LocalizedError {
        case modelMissing(String)
        case launchFailed(String)
        case httpError(Int, String)
        case decodingFailed(String)

        public var errorDescription: String? {
            switch self {
            case .modelMissing(let path):
                return "Modelo de embeddings no encontrado en \(path). Descarga embeddinggemma-300M-Q8_0.gguf."
            case .launchFailed(let detail):
                return "llama-server (embeddings) no arrancó: \(detail)"
            case .httpError(let code, let body):
                return "Embedding server HTTP \(code): \(body)"
            case .decodingFailed(let detail):
                return "Respuesta de embeddings inválida: \(detail)"
            }
        }
    }

    public nonisolated let dimension = 768

    public private(set) var state: State = .stopped

    private let binaryURL: URL
    private let socketPath: String
    private let modelURL: URL
    private let client: UnixSocketHTTPClient
    private var process: Process?
    private var stderrTail = ""

    /// Maximum inputs per `/embedding` HTTP request. llama.cpp batches them internally;
    /// 32 keeps request latency low enough to show progressive indexing.
    private static let maxBatchSize = 32

    public init(binaryURL: URL, socketPath: String, modelURL: URL) {
        self.binaryURL = binaryURL
        self.socketPath = socketPath
        self.modelURL = modelURL
        self.client = UnixSocketHTTPClient(socketPath: socketPath)
    }

    /// Cheap pre-flight: the embedding model file must exist on disk.
    /// Server startup is verified lazily inside `ensureRunning()`.
    public func isUsable() async -> Bool {
        FileManager.default.fileExists(atPath: modelURL.path)
    }

    // MARK: - NeuralEmbeddingProvider

    public func embedQuery(_ text: String) async throws -> [Float] {
        let vectors = try await embedBatch([EmbeddingGemmaPrompts.query(text)])
        guard let first = vectors.first else {
            throw EmbedError.decodingFailed("Respuesta vacía para query.")
        }
        return first
    }

    public func embedDocuments(_ items: [(text: String, title: String?)]) async throws -> [[Float]] {
        let prompted = items.map { EmbeddingGemmaPrompts.document($0.text, title: $0.title) }
        return try await embedBatch(prompted)
    }

    // MARK: - Batch transport

    /// Embeds pre-formatted inputs in chunks of `maxBatchSize`, preserving input order.
    private func embedBatch(_ inputs: [String]) async throws -> [[Float]] {
        guard !inputs.isEmpty else { return [] }
        try await ensureRunning()

        var output: [[Float]] = []
        output.reserveCapacity(inputs.count)
        var offset = 0
        while offset < inputs.count {
            let slice = Array(inputs[offset..<min(offset + Self.maxBatchSize, inputs.count)])
            let vectors = try await postEmbedding(slice)
            output.append(contentsOf: vectors)
            offset += slice.count
        }
        return output
    }

    private func postEmbedding(_ inputs: [String]) async throws -> [[Float]] {
        struct RequestBody: Encodable { let input: [String] }
        let body = try JSONEncoder().encode(RequestBody(input: inputs))
        let response = try await client.request(method: "POST", path: "/embedding", body: body)
        guard response.statusCode == 200 else {
            throw EmbedError.httpError(response.statusCode, String(decoding: response.body.prefix(300), as: UTF8.self))
        }

        // llama.cpp embedding response: [{"index": 0, "embedding": [[...]]}, ...]
        struct Entry: Decodable {
            let index: Int
            let embedding: [[Float]]
        }
        do {
            let entries = try JSONDecoder().decode([Entry].self, from: response.body)
            let sorted = entries.sorted { $0.index < $1.index }
            guard sorted.count == inputs.count else {
                throw EmbedError.decodingFailed("Esperaba \(inputs.count) vectores, llegaron \(sorted.count).")
            }
            return try sorted.map { entry in
                guard let vector = entry.embedding.first, vector.count == dimension else {
                    throw EmbedError.decodingFailed("Vector ausente o dimensión inesperada.")
                }
                return vector
            }
        } catch let error as EmbedError {
            throw error
        } catch {
            throw EmbedError.decodingFailed(error.localizedDescription)
        }
    }

    // MARK: - Process supervision

    /// Lazily starts the embedding server on first use and waits for /health.
    private func ensureRunning() async throws {
        if state == .running, process?.isRunning == true {
            if let response = try? await client.request(method: "GET", path: "/health"),
               response.statusCode == 200 {
                return
            }
        }
        await stop()

        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw EmbedError.modelMissing(modelURL.path)
        }

        state = .starting
        stderrTail = ""

        let fileManager = FileManager.default
        let socketURL = URL(fileURLWithPath: socketPath)
        try fileManager.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: socketURL)

        let process = Process()
        process.executableURL = binaryURL
        process.currentDirectoryURL = binaryURL.deletingLastPathComponent()
        process.arguments = [
            "-m", modelURL.path,
            "--host", socketPath,
            "--port", "0",
            "--embeddings",
            "--no-warmup",
            "-ngl", "999",
            "-np", "1",
            "-c", "2048",
        ]

        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = stdoutPipe

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { await self?.appendStderr(chunk) }
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { _ = $0.availableData }

        do {
            try process.run()
        } catch {
            state = .failed(error.localizedDescription)
            throw EmbedError.launchFailed(error.localizedDescription)
        }
        self.process = process

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if !process.isRunning {
                let detail = stderrTail.isEmpty ? "El proceso terminó inesperadamente" : String(stderrTail.suffix(600))
                state = .failed(detail)
                throw EmbedError.launchFailed(detail)
            }
            if let response = try? await client.request(method: "GET", path: "/health"),
               response.statusCode == 200 {
                state = .running
                return
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }

        await stop()
        state = .failed("Tiempo de espera agotado")
        throw EmbedError.launchFailed("llama-server (embeddings) no respondió /health en 60 s.")
    }

    public func stop() async {
        if let process, process.isRunning {
            process.terminate()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process = nil
        try? FileManager.default.removeItem(atPath: socketPath)
        if case .failed = state {
            // Preserve the failure detail for diagnostics.
        } else {
            state = .stopped
        }
    }

    private func appendStderr(_ chunk: String) {
        stderrTail += chunk
        if stderrTail.count > 4_000 {
            stderrTail = String(stderrTail.suffix(4_000))
        }
    }
}
