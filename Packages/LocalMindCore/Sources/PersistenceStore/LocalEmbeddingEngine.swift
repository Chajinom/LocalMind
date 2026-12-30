import Foundation
import Accelerate

/// Zero-VRAM, 100% pure-CPU (Accelerate vDSP) on-device embedding engine.
/// Intentionally avoids `NLEmbedding.sentenceEmbedding` (which dispatches to `aned` / `AppleH16ANEInterface`
/// and can trigger kernel panics on macOS 27 beta builds).
public struct LocalEmbeddingEngine: Sendable {

    public static let dimension = 384

    public init() {}

    /// Generates an L2-normalized 384-dimensional Float32 embedding on pure CPU SIMD (0 MB Metal GPU, 0 ANE).
    public func embed(_ text: String) -> [Float] {
        let normalized = Self.normalizeText(text)
        guard !normalized.isEmpty else {
            return [Float](repeating: 0, count: Self.dimension)
        }

        var vector = [Float](repeating: 0, count: Self.dimension)

        // Word + Stem + Word-Bigram + Character 3/4-gram feature projection (multilingual ES/EN resilient)
        let tokens = normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for (idx, token) in tokens.enumerated() {
            accumulateFeature("w:\(token)", weight: 2.0, into: &vector)
            if token.count >= 4 {
                let stem = String(token.prefix(min(6, token.count - 1)))
                accumulateFeature("s:\(stem)", weight: 1.25, into: &vector)
            }
            if idx + 1 < tokens.count {
                accumulateFeature("b:\(token)_\(tokens[idx + 1])", weight: 1.5, into: &vector)
            }
            let chars = Array(token)
            if chars.count >= 3 {
                for i in 0...(chars.count - 3) {
                    let trigram = String(chars[i..<(i + 3)])
                    accumulateFeature("c3:\(trigram)", weight: 0.5, into: &vector)
                }
            }
            if chars.count >= 4 {
                for i in 0...(chars.count - 4) {
                    let fourgram = String(chars[i..<(i + 4)])
                    accumulateFeature("c4:\(fourgram)", weight: 0.4, into: &vector)
                }
            }
        }

        return Self.l2Normalize(vector)
    }

    /// Computes cosine similarity between two L2-normalized vectors using Apple Accelerate vDSP.
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        return vDSP.dot(a, b)
    }

    public static func pack(_ vector: [Float]) -> Data {
        var data = Data(capacity: vector.count * 4)
        for value in vector {
            var le = value.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func unpack(_ data: Data) -> [Float] {
        let count = data.count / 4
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            let uint32Ptr = raw.bindMemory(to: UInt32.self)
            var out = [Float](repeating: 0, count: count)
            for i in 0..<count {
                out[i] = Float(bitPattern: UInt32(littleEndian: uint32Ptr[i]))
            }
            return out
        }
    }

    // MARK: - Internal helpers

    private func accumulateFeature(_ feature: String, weight: Float, into vector: inout [Float]) {
        let h1 = Self.fnv1a64(feature)
        let idx1 = Int(h1 % UInt64(Self.dimension))
        let sign1: Float = ((h1 >> 32) & 1) == 0 ? 1.0 : -1.0
        vector[idx1] += sign1 * weight

        let h2 = h1 &* 0x9E3779B97F4A7C15
        let idx2 = Int(h2 % UInt64(Self.dimension))
        let sign2: Float = ((h2 >> 32) & 1) == 0 ? 0.5 : -0.5
        vector[idx2] += sign2 * weight
    }

    private static func fnv1a64(_ str: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in str.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    private static func normalizeText(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
    }

    public static func l2Normalize(_ vector: [Float]) -> [Float] {
        let sumSq = vDSP.sumOfSquares(vector)
        guard sumSq > 1e-12 else { return vector }
        let invNorm = 1.0 / sqrt(sumSq)
        return vDSP.multiply(invNorm, vector)
    }
}
