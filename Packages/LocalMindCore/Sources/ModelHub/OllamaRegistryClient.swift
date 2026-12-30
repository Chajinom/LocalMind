import Foundation
import CoreDomain
import CryptoKit
import InferenceEngine

public enum RegistryError: LocalizedError, Sendable {
    case invalidTag
    case manifestNotFound(String)
    case blobMissing
    case checksumMismatch
    case cancelled
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidTag: "Formato de modelo inválido. Usa `nombre` o `nombre:etiqueta`."
        case .manifestNotFound(let tag): "No se encontró el manifiesto para `\(tag)` en el registro de Ollama."
        case .blobMissing: "El manifiesto no contiene una capa de modelo GGUF."
        case .checksumMismatch: "La descarga no coincide con el SHA-256 del manifiesto."
        case .cancelled: "Descarga cancelada."
        case .downloadFailed(let msg): "Descarga fallida: \(msg)"
        }
    }
}

public struct DownloadProgress: Sendable, Equatable {
    public var bytesWritten: Int64
    public var totalBytes: Int64
    public var bytesPerSecond: Double
    public var phase: String

    public init(
        bytesWritten: Int64,
        totalBytes: Int64,
        bytesPerSecond: Double = 0,
        phase: String = "Descargando"
    ) {
        self.bytesWritten = bytesWritten
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.phase = phase
    }

    public var fraction: Double {
        totalBytes > 0 ? min(1.0, Double(bytesWritten) / Double(totalBytes)) : 0
    }
}

/// High-throughput `URLSessionDownloadDelegate` bridge that streams multi-GB GGUF blobs
/// straight to disk via macOS CFNetwork without per-byte Swift async overhead.
private final class FastBlobDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedTotalBytes: Int64
    private let phaseLabel: String
    private let onProgress: @Sendable (DownloadProgress) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var startTime = Date()
    private var lastEmitTime = Date.distantPast
    private let stagingDestination: URL

    init(
        expectedTotalBytes: Int64,
        phaseLabel: String,
        stagingDestination: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) {
        self.expectedTotalBytes = expectedTotalBytes
        self.phaseLabel = phaseLabel
        self.stagingDestination = stagingDestination
        self.onProgress = onProgress
    }

    func attach(_ cont: CheckedContinuation<URL, Error>) {
        lock.lock()
        continuation = cont
        startTime = Date()
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        let shouldEmit = now.timeIntervalSince(lastEmitTime) >= 0.12 || totalBytesWritten == totalBytesExpectedToWrite
        if shouldEmit { lastEmitTime = now }
        let elapsed = max(0.05, now.timeIntervalSince(startTime))
        lock.unlock()

        guard shouldEmit else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotalBytes
        let speed = Double(totalBytesWritten) / elapsed
        onProgress(
            DownloadProgress(
                bytesWritten: totalBytesWritten,
                totalBytes: total,
                bytesPerSecond: speed,
                phase: phaseLabel
            )
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            finish(.failure(RegistryError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }
        do {
            let fm = FileManager.default
            try? fm.removeItem(at: stagingDestination)
            try fm.moveItem(at: location, to: stagingDestination)
            finish(.success(stagingDestination))
        } catch {
            finish(.failure(RegistryError.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(.failure(RegistryError.cancelled))
        } else {
            finish(.failure(RegistryError.downloadFailed(error.localizedDescription)))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

/// Downloads GGUF weights straight from `registry.ollama.ai` — no Ollama install needed.
public actor OllamaRegistryClient {

    private let session: URLSession
    private let fileManager = FileManager.default

    public init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600 * 6
        self.session = URLSession(configuration: config)
    }

    /// Fetches manifest metadata (size, sha) without downloading weights.
    public func manifest(name: String, tag: String = "latest") async throws -> OllamaManifest {
        let cleanName = name.contains("/") ? name : "library/\(name)"
        guard let url = URL(string: "https://registry.ollama.ai/v2/\(cleanName)/manifests/\(tag)") else {
            throw RegistryError.invalidTag
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.docker.distribution.manifest.v2+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RegistryError.manifestNotFound("\(name):\(tag)")
        }
        return try JSONDecoder().decode(OllamaManifest.self, from: data)
    }

    /// Streams the GGUF blob natively to `directory`, verifying SHA-256 and reporting live progress & MB/s.
    public func downloadModel(
        name: String,
        tag: String = "latest",
        into directory: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        progress(DownloadProgress(bytesWritten: 0, totalBytes: 1, bytesPerSecond: 0, phase: "Consultando manifiesto…"))

        let cleanName = name.contains("/") ? name : "library/\(name)"
        let manifest = try await self.manifest(name: name, tag: tag)
        guard let modelLayer = manifest.layers.first(where: {
            $0.mediaType == "application/vnd.ollama.image.model"
        }) else { throw RegistryError.blobMissing }

        let safeFilePrefix = "\(name.replacingOccurrences(of: "/", with: "_"))-\(tag)"
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory
            .appendingPathComponent(safeFilePrefix)
            .appendingPathExtension("gguf")
        let staging = destination.appendingPathExtension("download")

        let modelTotal = modelLayer.size ?? 0
        progress(DownloadProgress(bytesWritten: 0, totalBytes: max(1, modelTotal), bytesPerSecond: 0, phase: "Conectando…"))

        let blobURL = URL(string: "https://registry.ollama.ai/v2/\(cleanName)/blobs/\(modelLayer.digest)")!
        _ = try await downloadBlob(
            from: blobURL,
            expectedBytes: modelTotal,
            phaseLabel: "Descargando modelo",
            stagingDestination: staging,
            progress: progress
        )

        progress(DownloadProgress(bytesWritten: modelTotal, totalBytes: max(1, modelTotal), bytesPerSecond: 0, phase: "Verificando SHA-256…"))
        let expected = modelLayer.digest.replacingOccurrences(of: "sha256:", with: "")
        let actual = try sha256Hex(of: staging)
        guard actual == expected else {
            try? fileManager.removeItem(at: staging)
            throw RegistryError.checksumMismatch
        }

        try? fileManager.removeItem(at: destination)
        try fileManager.moveItem(at: staging, to: destination)

        // Download companion multimodal projector (`mmproj`) if present
        if let projLayer = manifest.layers.first(where: { $0.mediaType == "application/vnd.ollama.image.projector" }),
           let projURL = URL(string: "https://registry.ollama.ai/v2/\(cleanName)/blobs/\(projLayer.digest)") {
            let projDest = directory.appendingPathComponent("\(safeFilePrefix).mmproj.gguf")
            if !fileManager.fileExists(atPath: projDest.path) {
                let projStaging = projDest.appendingPathExtension("download")
                let projTotal = projLayer.size ?? 0
                if let _ = try? await downloadBlob(
                    from: projURL,
                    expectedBytes: projTotal,
                    phaseLabel: "Descargando módulo de Visión",
                    stagingDestination: projStaging,
                    progress: progress
                ) {
                    try? fileManager.removeItem(at: projDest)
                    try? fileManager.moveItem(at: projStaging, to: projDest)
                }
            }
        }

        // Download companion speculative decoding draft model (`draft`) if present
        if let draftLayer = manifest.layers.first(where: { $0.mediaType == "application/vnd.ollama.image.draft" }),
           let draftURL = URL(string: "https://registry.ollama.ai/v2/\(cleanName)/blobs/\(draftLayer.digest)") {
            let draftDest = directory.appendingPathComponent("\(safeFilePrefix).draft.gguf")
            if !fileManager.fileExists(atPath: draftDest.path) {
                let draftStaging = draftDest.appendingPathExtension("download")
                let draftTotal = draftLayer.size ?? 0
                if let _ = try? await downloadBlob(
                    from: draftURL,
                    expectedBytes: draftTotal,
                    phaseLabel: "Descargando acelerador especulativo",
                    stagingDestination: draftStaging,
                    progress: progress
                ) {
                    try? fileManager.removeItem(at: draftDest)
                    try? fileManager.moveItem(at: draftStaging, to: draftDest)
                }
            }
        }

        progress(DownloadProgress(bytesWritten: modelTotal, totalBytes: max(1, modelTotal), bytesPerSecond: 0, phase: "Completado"))
        return destination
    }

    private func downloadBlob(
        from url: URL,
        expectedBytes: Int64,
        phaseLabel: String,
        stagingDestination: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let delegate = FastBlobDownloadDelegate(
            expectedTotalBytes: expectedBytes,
            phaseLabel: phaseLabel,
            stagingDestination: stagingDestination,
            onProgress: progress
        )
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 3600 * 6
        let dlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = dlSession.downloadTask(with: url)

        return try await withTaskCancellationHandler {
            defer { dlSession.finishTasksAndInvalidate() }
            return try await withCheckedThrowingContinuation { cont in
                delegate.attach(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func sha256Hex(of url: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
