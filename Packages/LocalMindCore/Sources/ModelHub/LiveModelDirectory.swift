import Foundation
import CoreDomain

/// Live model directory that queries `ollama.com` and inspects real OCI GGUF manifests
/// on `registry.ollama.ai` (~1 KB per manifest) to compute exact byte sizes, Vision capability,
/// and hardware fit for any Mac (8 GB, 16 GB, 32 GB+) without hardcoding stale lists.
public actor LiveModelDirectory {

    private let registry = OllamaRegistryClient()
    private let session: URLSession
    private var manifestCache: [String: RecommendedModelSpec] = [:]

    /// Seed tags covering 8 GB, 16 GB, and 32 GB+ tiers, verified live against `registry.ollama.ai`
    /// and augmented dynamically from `ollama.com/search?c=tools`.
    public static let seedCandidates: [(family: String, tag: String, badge: String, summary: String)] = [
        ("gemma4", "e2b", "Gemma 4 · 8 GB", "Gemma 4 compacto (~3.3 GB) con visión y uso de herramientas. Ideal para Macs de 8 GB."),
        ("qwen3", "4b", "Rey en 8 GB", "Razonamiento + Tool Calling veloz (~2.5 GB). Corre fluido incluso en Macs de 8 GB."),
        ("llama3.2", "3b", "Ultraligero", "Solo ~2.0 GB. Respuestas instantáneas y mínimo consumo de RAM."),
        ("gemma4", "e4b", "Visión compacta", "Gemma 4 intermedio (~5.1 GB) con capacidades multimodales y agénticas."),
        ("qwen3", "8b", "Equilibrio 16 GB", "Excelente balance entre inteligencia, herramientas y velocidad en Macs de 16 GB."),
        ("gemma4", "12b", "Estrella 16 GB", "Gemma 4 12B con visión y razonamiento profundo para Macs de 16 GB+."),
        ("qwen3", "14b", "Potencia 16–24 GB", "Modelo denso de 14B para razonamiento complejo y programación."),
        ("gpt-oss", "20b", "24–32 GB+", "Modelo abierto de 20B con razonamiento y tool calling nativo."),
        ("gemma4", "26b", "Estación 32 GB+", "Gemma 4 MoE/26B de alta capacidad para Macs con 24–32 GB+ de RAM."),
    ]

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: config)
    }

    /// Fetches the live featured + trending tool-capable GGUF models with exact byte sizes from `registry.ollama.ai`.
    public func fetchFeaturedCatalog() async -> [RecommendedModelSpec] {
        var candidates = Self.seedCandidates

        // Discover newly released tool-capable families live from ollama.com/search?c=tools
        if let liveFamilies = try? await fetchLiveFamilies(query: nil, limit: 6) {
            for family in liveFamilies where !candidates.contains(where: { $0.family == family }) {
                if let tags = try? await fetchStandardTags(for: family), let bestTag = tags.first {
                    candidates.append((
                        family: family,
                        tag: bestTag,
                        badge: "Nuevo en Ollama",
                        summary: "Descubierto en vivo desde el catálogo oficial de Ollama con soporte de herramientas."
                    ))
                }
            }
        }

        let resolved = await resolveCandidates(candidates)
        return resolved.isEmpty ? HardwareAdvisor.catalog : resolved
    }

    /// Searches `ollama.com` live for any model family or `family:tag` and verifies exact GGUF sizes on `registry.ollama.ai`.
    public func searchLive(query: String) async -> [RecommendedModelSpec] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            return await fetchFeaturedCatalog()
        }

        var candidates: [(family: String, tag: String, badge: String, summary: String)] = []

        // If user typed an explicit `family:tag` (e.g. "deepseek-r1:7b"), probe it directly
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                candidates.append((
                    family: parts[0],
                    tag: parts[1],
                    badge: "Directo",
                    summary: "Verificado en tiempo real en registry.ollama.ai."
                ))
            }
        } else {
            // Probe matching families from live search + exact family name
            var families = [trimmed]
            if let searched = try? await fetchLiveFamilies(query: trimmed, limit: 5) {
                for f in searched where !families.contains(f) {
                    families.append(f)
                }
            }
            for family in families.prefix(4) {
                let tags = (try? await fetchStandardTags(for: family)) ?? ["latest"]
                for tag in tags.prefix(4) {
                    candidates.append((
                        family: family,
                        tag: tag,
                        badge: "En vivo",
                        summary: "Variante oficial GGUF disponible en registry.ollama.ai."
                    ))
                }
            }
        }

        return await resolveCandidates(candidates)
    }

    // MARK: - Live HTML/Manifest Discovery Helpers

    public static func extractFamilies(fromSearchHTML html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"/library/([a-z0-9][a-z0-9._-]*)"#) else {
            return []
        }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        var seen: Set<String> = []
        var result: [String] = []
        for match in matches {
            if let range = Range(match.range(at: 1), in: html) {
                let name = String(html[range])
                if !seen.contains(name) {
                    seen.insert(name)
                    result.append(name)
                }
            }
        }
        return result
    }

    public static func extractQuantizedGGUFTags(for family: String, fromTagsHTML html: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: family)
        guard let regex = try? NSRegularExpression(pattern: #"\#(escaped):([a-z0-9._-]+)"#) else {
            return []
        }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        let excludedSubstrings = ["cloud", "bf16", "fp16", "fp8", "fp4", "mlx", "q8_0", "text", "base"]
        var seen: Set<String> = []
        var cleanTags: [String] = []
        for match in matches {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let tag = String(html[range])
            if tag.count > 14 { continue }
            if excludedSubstrings.contains(where: { tag.contains($0) }) { continue }
            // Prefer concise size tags like e2b, e4b, 1b, 3b, 4b, 7b, 8b, 12b, 14b, 20b, 26b, 32b, latest
            let isConciseSize = tag == "latest"
                || tag.range(of: #"^(?:e?\d+(?:\.\d+)?b(?:-a\d+b)?|mini|small|nano)$"#, options: .regularExpression) != nil
            guard isConciseSize, !seen.contains(tag) else { continue }
            seen.insert(tag)
            cleanTags.append(tag)
        }
        return cleanTags
    }

    public static func buildSpec(
        family: String,
        tag: String,
        manifest: OllamaManifest,
        badge: String,
        summary: String
    ) -> RecommendedModelSpec? {
        guard let modelLayer = manifest.layers.first(where: {
            $0.mediaType == "application/vnd.ollama.image.model"
        }), let modelBytes = modelLayer.size, modelBytes > 50_000_000 else {
            return nil
        }
        let projectorBytes = manifest.layers
            .first(where: { $0.mediaType == "application/vnd.ollama.image.projector" })?
            .size ?? 0
        let hasVision = projectorBytes > 0
        let totalBytes = modelBytes + projectorBytes
        let prettyFamily = family.prefix(1).uppercased() + family.dropFirst()
        return RecommendedModelSpec(
            ollamaTag: "\(family):\(tag)",
            title: "\(prettyFamily) · \(tag.uppercased())",
            approximateBytes: totalBytes,
            badge: badge,
            summary: summary,
            isMultimodal: hasVision
        )
    }

    private func fetchLiveFamilies(query: String?, limit: Int) async throws -> [String] {
        var comps = URLComponents(string: "https://ollama.com/search")!
        var items = [URLQueryItem(name: "c", value: "tools")]
        if let query, !query.isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        comps.queryItems = items
        guard let url = comps.url else { return [] }
        let (data, resp) = try await session.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let html = String(decoding: data, as: UTF8.self)
        return Array(Self.extractFamilies(fromSearchHTML: html).prefix(limit))
    }

    private func fetchStandardTags(for family: String) async throws -> [String] {
        guard let url = URL(string: "https://ollama.com/library/\(family)/tags") else { return [] }
        let (data, resp) = try await session.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let html = String(decoding: data, as: UTF8.self)
        return Self.extractQuantizedGGUFTags(for: family, fromTagsHTML: html)
    }

    private func resolveCandidates(
        _ candidates: [(family: String, tag: String, badge: String, summary: String)]
    ) async -> [RecommendedModelSpec] {
        var results: [RecommendedModelSpec] = []
        var uncached: [(family: String, tag: String, badge: String, summary: String)] = []

        for item in candidates {
            let key = "\(item.family):\(item.tag)"
            if let cached = manifestCache[key] {
                results.append(cached)
            } else {
                uncached.append(item)
            }
        }

        let registry = self.registry
        let fetched: [RecommendedModelSpec] = await withTaskGroup(of: RecommendedModelSpec?.self) { group in
            for item in uncached {
                group.addTask {
                    guard let manifest = try? await registry.manifest(name: item.family, tag: item.tag) else {
                        return nil
                    }
                    return Self.buildSpec(
                        family: item.family,
                        tag: item.tag,
                        manifest: manifest,
                        badge: item.badge,
                        summary: item.summary
                    )
                }
            }
            var out: [RecommendedModelSpec] = []
            for await spec in group {
                if let spec { out.append(spec) }
            }
            return out
        }

        for spec in fetched {
            manifestCache[spec.ollamaTag] = spec
            results.append(spec)
        }

        // Preserve unique tags sorted by size ascending
        var seen: Set<String> = []
        return results.filter { seen.insert($0.ollamaTag).inserted }
    }
}
