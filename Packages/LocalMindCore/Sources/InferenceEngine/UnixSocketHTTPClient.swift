import Foundation
import CoreDomain

/// Minimal HTTP/1.1 client over a UNIX domain socket.
/// llama-server binds with `--host /path/to/engine.sock` producing zero TCP exposure.
public struct UnixSocketHTTPClient: Sendable {
    public let socketPath: String
    private let connectTimeout: TimeInterval

    public init(socketPath: String, connectTimeout: TimeInterval = 10) {
        self.socketPath = socketPath
        self.connectTimeout = connectTimeout
    }

    public struct HTTPResponse: Sendable {
        public var statusCode: Int
        public var headers: [String: String]
        public var body: Data
    }

    // MARK: - Simple request/response

    public func request(
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> HTTPResponse {
        let fd = try connectFD()
        defer { close(fd) }
        try writeRequest(fd: fd, method: method, path: path, headers: headers, body: body)

        let buffer = try readAll(fd: fd)
        return try Self.parseResponse(buffer)
    }

    // MARK: - Streaming (SSE)

    /// Opens a streaming connection. Each `data:` SSE line is delivered as a raw string payload.
    /// Finish with a `.finished` event or throws on transport error.
    public func stream(
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) -> AsyncThrowingStream<Data, Error> {
        let socketPath = self.socketPath
        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let client = UnixSocketHTTPClient(socketPath: socketPath)
                    let fd = try client.connectFD()
                    defer { close(fd) }
                    try client.writeRequest(fd: fd, method: method, path: path, headers: headers, body: body)

                    var pending = Data()
                    var headersParsed = false
                    var sseBuffer = ""
                    var headerBuffer = Data()
                    var statusCode = 0

                    let chunkSize = 64 * 1024
                    while true {
                        if Task.isCancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        let data = try client.readChunk(fd: fd, maxBytes: chunkSize)
                        if data.isEmpty {
                            continuation.finish()
                            return
                        }
                        if !headersParsed {
                            headerBuffer.append(data)
                            if let sep = headerBuffer.range(of: Data("\r\n\r\n".utf8)) {
                                let headData = headerBuffer.subdata(in: 0..<sep.lowerBound)
                                let head = String(decoding: headData, as: UTF8.self)
                                statusCode = Self.parseStatusCode(head)
                                if statusCode >= 400 {
                                    let bodyTail = String(decoding: headerBuffer.subdata(in: sep.upperBound..<headerBuffer.count), as: UTF8.self)
                                    continuation.finish(throwing: EngineError.connectionFailed("HTTP \(statusCode): \(bodyTail)"))
                                    return
                                }
                                headersParsed = true
                                pending.append(headerBuffer.subdata(in: sep.upperBound..<headerBuffer.count))
                            }
                            continue
                        }
                        pending.append(data)
                        // Process SSE frames line by line
                        while let nlRange = pending.range(of: Data("\n".utf8)) {
                            let lineData = pending.subdata(in: 0..<nlRange.lowerBound)
                            pending.removeSubrange(0..<nlRange.upperBound)
                            var line = String(decoding: lineData, as: UTF8.self)
                            if line.hasSuffix("\r") { line.removeLast() }
                            if line.hasPrefix("data:") {
                                var payload = String(line.dropFirst(5))
                                if payload.hasPrefix(" ") { payload.removeFirst() }
                                sseBuffer = payload
                                if sseBuffer == "[DONE]" {
                                    continuation.finish()
                                    return
                                }
                                if !sseBuffer.isEmpty {
                                    continuation.yield(Data(sseBuffer.utf8))
                                }
                            } else if line.isEmpty {
                                // event boundary; we stream per-line already
                            }
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Socket plumbing

    func connectFD() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EngineError.connectionFailed("No se pudo crear el socket UNIX.") }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = socketPath
        let pathLength = path.utf8.count
        guard pathLength < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw EngineError.connectionFailed("Ruta de socket demasiado larga.")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            path.withCString { cstr in
                _ = memcpy(ptr, cstr, pathLength + 1)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, addrLen)
            }
        }
        guard result == 0 else {
            let err = errno
            close(fd)
            throw EngineError.connectionFailed("connect() falló (errno \(err)). ¿Está llama-server corriendo en \(path)?")
        }
        return fd
    }

    private func writeRequest(fd: Int32, method: String, path: String, headers: [String: String], body: Data?) throws {
        var request = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
        for (key, value) in headers {
            request += "\(key): \(value)\r\n"
        }
        if let body {
            request += "Content-Length: \(body.count)\r\n"
            request += "Content-Type: application/json\r\n"
        }
        request += "\r\n"
        var data = Data(request.utf8)
        if let body { data.append(body) }

        try data.withUnsafeBytes { ptr in
            var sent = 0
            while sent < data.count {
                let written = Darwin.write(fd, ptr.baseAddress! + sent, data.count - sent)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw EngineError.connectionFailed("write() falló (errno \(errno)).")
                }
                sent += written
            }
        }
    }

    func readChunk(fd: Int32, maxBytes: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        let read = Darwin.read(fd, &buffer, maxBytes)
        if read < 0 {
            if errno == EINTR { return Data() }
            throw EngineError.connectionFailed("read() falló (errno \(errno)).")
        }
        return Data(buffer.prefix(read))
    }

    private func readAll(fd: Int32) throws -> Data {
        var data = Data()
        while true {
            let chunk = try readChunk(fd: fd, maxBytes: 64 * 1024)
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        return data
    }

    // MARK: - Parsing

    static func parseStatusCode(_ head: String) -> Int {
        // "HTTP/1.1 200 OK"
        let parts = head.split(separator: " ")
        guard parts.count >= 2, let code = Int(parts[1]) else { return 0 }
        return code
    }

    static func parseResponse(_ buffer: Data) throws -> HTTPResponse {
        guard let sep = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            throw EngineError.decodingFailed("Respuesta sin cabeceras.")
        }
        let head = String(decoding: buffer.subdata(in: 0..<sep.lowerBound), as: UTF8.self)
        let status = parseStatusCode(head)
        var headers: [String: String] = [:]
        for line in head.split(separator: "\r\n").dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[key.lowercased()] = value
            }
        }
        var body = buffer.subdata(in: sep.upperBound..<buffer.count)
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            body = Self.dechunk(body)
        }
        return HTTPResponse(statusCode: status, headers: headers, body: body)
    }

    private static func dechunk(_ data: Data) -> Data {
        var result = Data()
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            // find CRLF for chunk-size line
            var lineEnd = offset
            while lineEnd + 1 < bytes.count && !(bytes[lineEnd] == 0x0D && bytes[lineEnd + 1] == 0x0A) {
                lineEnd += 1
            }
            guard lineEnd + 1 < bytes.count else { break }
            let sizeStr = String(decoding: bytes[offset..<lineEnd], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            guard let size = Int(sizeStr.split(separator: ";").first ?? "0", radix: 16), size > 0 else { break }
            let chunkStart = lineEnd + 2
            let chunkEnd = min(chunkStart + size, bytes.count)
            result.append(contentsOf: bytes[chunkStart..<chunkEnd])
            offset = chunkEnd + 2
        }
        return result
    }
}
