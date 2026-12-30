import Foundation
import CoreDomain
import CryptoKit
import InferenceEngine

/// HuggingFace Hub client: searches GGUF repositories and downloads weight files.
public actor HuggingFaceClient {

    private let session: URLSession
    private let fileManager = FileManager.default

    public struct RepoSummary: Codable, Sendable, Identifiable {
        public var id: String
        public var downloads: Int?
        public var likes: Int?
        public var gguf: GGUFInfo?

        public struct GGUFInfo: Codable, Sendable {
            public var total: Int64?
            public var architecture: String?
            public var params: Int64?
            public var quantization: String?
        }
    }

    public init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600 * 6
        config.httpAdditionalHeaders = ["User-Agent": "LocalMind/1.0"]
        self.session = URLSession(configuration: config)
    }

    /// Searches GGUF model repositories, ordered by downloads.
    public func search(query: String, limit: Int = 20) async throws -> [RepoSummary] {
        var components = URLComponents(string: "https://huggingface.co/api/models")!
        components.queryItems = [
            .init(name: "search", value: query),
            .init(name: "filter", value: "gguf"),
            .init(name: "sort", value: "downloads"),
            .init(name: "direction", value: "-1"),
            .init(name: "limit", value: String(limit)),
            .init(name: "full", value: "true"),
        ]
        let (data, response) = try await session.data(from: components.url!)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RegistryError.downloadFailed("HuggingFace búsqueda HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return try JSONDecoder().decode([RepoSummary].self, from: data)
    }

    /// Lists the GGUF files inside a repository (pick the largest/first by default).
    public func ggufFiles(repo: String) async throws -> [String] {
        let url = URL(string: "https://huggingface.co/api/models/\(repo)")!
        let (data, _) = try await session.data(from: url)
        struct Sibling: Decodable { let rfilename: String }
        struct Repo: Decodable { let siblings: [Sibling] }
        let repoData = try JSONDecoder().decode(Repo.self, from: data)
        return repoData.siblings.map(\.rfilename).filter { $0.hasSuffix(".gguf") }
    }

    /// Downloads a GGUF file from a HuggingFace repository.
    public func downloadFile(
        repo: String,
        filename: String,
        into directory: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let encoded = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        let fileEncoded = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? filename
        let url = URL(string: "https://huggingface.co/\(encoded)/resolve/main/\(fileEncoded)?download=true")!

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(filename.replacingOccurrences(of: "/", with: "_"))
        let tmp = destination.appendingPathExtension("download")
        try? fileManager.removeItem(at: tmp)

        let (asyncBytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            throw RegistryError.downloadFailed("HF descarga HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        let total = response.expectedContentLength

        fileManager.createFile(atPath: tmp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tmp)
        var written: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(1 << 20)
        do {
            for try await byte in asyncBytes {
                buffer.append(byte)
                if buffer.count >= (1 << 20) {
                    try handle.write(contentsOf: buffer)
                    written += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    progress(.init(bytesWritten: written, totalBytes: total))
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? fileManager.removeItem(at: tmp)
            throw RegistryError.downloadFailed(error.localizedDescription)
        }
        progress(.init(bytesWritten: written, totalBytes: total))
        try fileManager.moveItem(at: tmp, to: destination)
        return destination
    }
}
