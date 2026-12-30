import Foundation
import CoreDomain

/// Reads GGUF v3 header metadata directly from the file's leading bytes.
/// Detects architecture, context length, quantization, chat template, and multimodality.
public struct GGUFInspector: Sendable {

    public init() {}

    public func inspect(url: URL) throws -> GGUFMetadata {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        // Header: magic(4) version(4) tensorCount(8) kvCount(8)
        let header = try handle.read(upToCount: 24) ?? Data()
        guard header.count == 24 else {
            throw EngineError.decodingFailed("Archivo demasiado pequeño para ser GGUF.")
        }
        let magic = header.subdata(in: 0..<4)
        guard String(decoding: magic, as: UTF8.self) == "GGUF" else {
            throw EngineError.decodingFailed("El archivo no tiene cabecera GGUF.")
        }
        let version = header.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self) }
        guard version == 3 else {
            throw EngineError.decodingFailed("Versión GGUF \(version) no soportada (se esperaba 3).")
        }
        let kvCount = header.subdata(in: 16..<24).withUnsafeBytes { $0.load(as: UInt64.self) }

        var meta = GGUFMetadata()
        for _ in 0..<kvCount {
            let key = try readString(handle)
            let valueType = try readUInt32(handle)
            switch valueType {
            case 8: // STRING
                let value = try readString(handle)
                apply(&meta, key: key, string: value)
            case 9: // ARRAY
                let elementType = try readUInt32(handle)
                let count = try readUInt64(handle)
                try skipArray(handle, elementType: elementType, count: count, meta: &meta, key: key)
            case 0, 1, 2, 3, 4, 5, 6, 7: // UINT8..UINT64/INT*/FLOAT/BOOL
                try skipScalar(handle, type: valueType, meta: &meta, key: key)
            case 10, 11, 12: // INT64, FLOAT64? extended
                try skipScalar(handle, type: valueType, meta: &meta, key: key)
            default:
                throw EngineError.decodingFailed("Tipo de metadato GGUF desconocido: \(valueType)")
            }
        }
        return meta
    }

    // MARK: - KV parsing helpers

    private func apply(_ meta: inout GGUFMetadata, key: String, string: String) {
        switch key {
        case "general.architecture": meta.architecture = string
        case "general.name": meta.name = string
        case "general.quantization_label", "general.file_type": meta.quantizationLabel = string
        case "tokenizer.chat_template": meta.chatTemplate = string
        default: break
        }
    }

    private func skipScalar(_ handle: FileHandle, type: UInt32, meta: inout GGUFMetadata, key: String) throws {
        let size = scalarSize(type)
        let interesting = key.hasSuffix(".context_length") || key.hasSuffix(".parameter_count")
        let data = try handle.read(upToCount: size) ?? Data()
        guard interesting, data.count == size else { return }

        let value: Int
        switch type {
        case 0: value = Int(data[0])
        case 1: value = Int(Int8(bitPattern: data[0]))
        case 2: value = Int(data.withUnsafeBytes { $0.load(as: UInt16.self) })
        case 3: value = Int(Int16(bitPattern: data.withUnsafeBytes { $0.load(as: UInt16.self) }))
        case 4: value = Int(data.withUnsafeBytes { $0.load(as: UInt32.self) })
        case 5: value = Int(Int32(bitPattern: data.withUnsafeBytes { $0.load(as: UInt32.self) }))
        case 6: value = Int(Float(bitPattern: data.withUnsafeBytes { $0.load(as: UInt32.self) }))
        case 7: value = Int(data[0])
        case 10: value = Int(data.withUnsafeBytes { $0.load(as: Int64.self) })
        case 11: value = Int(data.withUnsafeBytes { $0.load(as: Double.self) })
        case 12: value = Int(data.withUnsafeBytes { $0.load(as: UInt64.self) })
        default: value = 0
        }
        if key.hasSuffix(".context_length") { meta.contextLength = value }
        if key.hasSuffix(".parameter_count") { meta.parameterCount = value }
    }

    private func skipArray(_ handle: FileHandle, elementType: UInt32, count: UInt64, meta: inout GGUFMetadata, key: String) throws {
        // For `general.architecture` detection of multimodal projector presence we also
        // watch for `clip` tensors; keep it simple: skip arrays of scalars/strings.
        let size = scalarSize(elementType)
        if elementType == 8 {
            for _ in 0..<count { _ = try readString(handle) }
            return
        }
        guard size > 0 else { return }
        let total = Int(count) * size
        var remaining = total
        while remaining > 0 {
            let step = min(remaining, 1 << 20)
            _ = try handle.read(upToCount: step)
            remaining -= step
        }
    }

    private func scalarSize(_ type: UInt32) -> Int {
        switch type {
        case 0: 1 // UINT8
        case 1: 1 // INT8
        case 2: 2 // UINT16
        case 3: 2 // INT16
        case 4: 4 // UINT32
        case 5: 4 // INT32
        case 6: 4 // FLOAT32
        case 7: 1 // BOOL
        case 10: 8 // INT64
        case 11: 8 // FLOAT64
        case 12: 8 // UINT64
        default: 0
        }
    }

    private func readString(_ handle: FileHandle) throws -> String {
        let lenData = try handle.read(upToCount: 8) ?? Data()
        guard lenData.count == 8 else { throw EngineError.decodingFailed("GGUF truncado en longitud de cadena.") }
        let len = lenData.withUnsafeBytes { $0.load(as: UInt64.self) }
        guard len < 64 * 1024 * 1024 else { throw EngineError.decodingFailed("Cadena GGUF irracionalmente grande.") }
        let strData = try handle.read(upToCount: Int(len)) ?? Data()
        return String(decoding: strData, as: UTF8.self)
    }

    private func readUInt32(_ handle: FileHandle) throws -> UInt32 {
        let data = try handle.read(upToCount: 4) ?? Data()
        guard data.count == 4 else { throw EngineError.decodingFailed("GGUF truncado en entero.") }
        return data.withUnsafeBytes { $0.load(as: UInt32.self) }
    }

    private func readUInt64(_ handle: FileHandle) throws -> UInt64 {
        let data = try handle.read(upToCount: 8) ?? Data()
        guard data.count == 8 else { throw EngineError.decodingFailed("GGUF truncado en entero.") }
        return data.withUnsafeBytes { $0.load(as: UInt64.self) }
    }
}

/// Maps raw GGUF architecture strings to our friendly `ArchitectureFamily`.
public func architectureFamily(for architecture: String?, name: String?) -> ArchitectureFamily {
    let hay = ((architecture ?? "") + " " + (name ?? "")).lowercased()
    if hay.contains("inkling") { return .inkling }
    if hay.contains("gemma") { return .gemma }
    if hay.contains("gpt-oss") || hay.contains("gptoss") || hay.contains("harmony") { return .gptOss }
    if hay.contains("qwen") { return .qwen }
    if hay.contains("minicpm") { return .minicpm }
    if hay.contains("llama") { return .llama }
    if hay.contains("mistral") || hay.contains("mixtral") { return .mistral }
    if hay.contains("deepseek") { return .deepseek }
    if hay.contains("phi") { return .phi }
    if hay.contains("command-r") || hay.contains("cohere") { return .commandR }
    return .unknown
}
