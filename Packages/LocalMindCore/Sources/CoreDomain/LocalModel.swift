import Foundation

public enum ModelSource: String, Codable, Sendable {
    case localOllama
    case localLMStudio
    case downloadedOllamaRegistry
    case downloadedHuggingFace
    case importedFile
    case cloudOpenRouter
}

public enum ArchitectureFamily: String, Codable, Sendable, CaseIterable {
    case inkling
    case gemma
    case gptOss = "gpt-oss"
    case llama
    case qwen
    case minicpm
    case mistral
    case deepseek
    case phi
    case commandR = "command-r"
    case chatml
    case unknown
}

public enum HardwareFit: String, Codable, Sendable {
    case comfortable
    case tight
    case risky
    case unknown

    public var badge: String {
        switch self {
        case .comfortable: "ideal"
        case .tight: "tight"
        case .risky: "risky"
        case .unknown: "unknown"
        }
    }
}

public struct LocalModel: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var displayName: String
    public var registryTag: String?
    public var fileURL: URL
    public var fileSizeBytes: Int64
    public var architecture: ArchitectureFamily
    public var source: ModelSource
    public var estimatedVRAMBytes: Int64
    public var hardwareFit: HardwareFit
    public var isMultimodal: Bool
    public var mmprojURL: URL?
    public var draftModelURL: URL?
    public var parameterCount: Int?
    public var quantization: String?
    public var contextLength: Int?
    public var promptPricePerMillion: Double?
    public var completionPricePerMillion: Double?

    public init(
        id: UUID = UUID(),
        displayName: String,
        registryTag: String? = nil,
        fileURL: URL,
        fileSizeBytes: Int64,
        architecture: ArchitectureFamily = .unknown,
        source: ModelSource,
        estimatedVRAMBytes: Int64,
        hardwareFit: HardwareFit = .unknown,
        isMultimodal: Bool = false,
        mmprojURL: URL? = nil,
        draftModelURL: URL? = nil,
        parameterCount: Int? = nil,
        quantization: String? = nil,
        contextLength: Int? = nil,
        promptPricePerMillion: Double? = nil,
        completionPricePerMillion: Double? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.registryTag = registryTag
        self.fileURL = fileURL
        self.fileSizeBytes = fileSizeBytes
        self.architecture = architecture
        self.source = source
        self.estimatedVRAMBytes = estimatedVRAMBytes
        self.hardwareFit = hardwareFit
        self.isMultimodal = isMultimodal
        self.mmprojURL = mmprojURL
        self.draftModelURL = draftModelURL
        self.parameterCount = parameterCount
        self.quantization = quantization
        self.contextLength = contextLength
        self.promptPricePerMillion = promptPricePerMillion
        self.completionPricePerMillion = completionPricePerMillion
    }

    public var isCloud: Bool {
        source == .cloudOpenRouter
    }

    public var cloudModelID: String? {
        isCloud ? (registryTag ?? displayName) : nil
    }

    public var pricingSummary: String? {
        guard isCloud, let pIn = promptPricePerMillion, let pOut = completionPricePerMillion else {
            return nil
        }
        return CloudCostFormatter.formatRatePair(promptPerMillion: pIn, completionPerMillion: pOut)
    }

    public func estimatedCostUSD(promptTokens: Int, completionTokens: Int) -> Double {
        guard isCloud else { return 0 }
        let pIn = promptPricePerMillion ?? 0
        let pOut = completionPricePerMillion ?? 0
        return (Double(promptTokens) / 1_000_000.0) * pIn
             + (Double(completionTokens) / 1_000_000.0) * pOut
    }

    public var customizationKey: String {
        if let cloudID = cloudModelID { return "openrouter:\(cloudID)" }
        return fileURL.lastPathComponent
    }

    public var defaultSymbolName: String {
        if isCloud { return "cloud.fill" }
        let low = displayName.lowercased()
        if architecture == .inkling || low.contains("inkling") { return "cpu.fill" }
        if low.contains("qwen") || architecture == .qwen { return "bolt.fill" }
        if low.contains("gemma") || architecture == .gemma { return "diamond.fill" }
        if low.contains("minicpm") || architecture == .minicpm { return "terminal.fill" }
        if low.contains("deepseek") || architecture == .deepseek { return "waveform.path.ecg" }
        if low.contains("llama") || architecture == .llama { return "flame.fill" }
        if low.contains("mistral") || architecture == .mistral { return "wind" }
        if low.contains("phi") || architecture == .phi { return "atom" }
        return "sparkles"
    }

    /// Clean, compact human-readable label (e.g. "Qwen 3.5 · 4B", "Inkling 2 Mini") instead of a 55-char GGUF filename.
    public var defaultShortName: String {
        if isCloud { return displayName }
        var work = displayName
            .replacingOccurrences(of: ".gguf", with: "", options: .caseInsensitive)

        // Strip quantization suffixes like .Q4_K_M, -IQ2_M, _Q8_0, :q4_k_m
        work = work.replacingOccurrences(
            of: #"[\.\-_:]?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_[A-Z0-9_]+|F16|FP16|BF16)$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        // Normalize ollama-style tags like "qwen3:4b" or "gemma4:12b"
        if work.contains(":") {
            let parts = work.split(separator: ":", maxSplits: 1).map(String.init)
            let base = Self.prettifyFamilyToken(parts[0])
            let tag = parts.count > 1 ? parts[1].uppercased() : ""
            if !tag.isEmpty && tag != "LATEST" {
                return "\(base) · \(tag)"
            }
            return base
        }

        let noiseWords: Set<String> = [
            "uncensored", "heretic", "abliterated", "instruct", "it", "gguf", "ad", "pro", "v4"
        ]
        let rawTokens = work
            .components(separatedBy: CharacterSet(charactersIn: "-_ "))
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: "."))) }
            .filter { !$0.isEmpty && !noiseWords.contains($0.lowercased()) }

        // Prefer the concrete base architecture name when a composite merge name like "DeepSeek-V4-Pro-Qwen3.5-4B" appears
        if let qwenIdx = rawTokens.firstIndex(where: { $0.lowercased().hasPrefix("qwen") }) {
            let qwenLabel = Self.prettifyFamilyToken(rawTokens[qwenIdx])
            let sizeToken = rawTokens.dropFirst(qwenIdx + 1).first(where: Self.looksLikeParamSize)
            return sizeToken.map { "\(qwenLabel) · \($0.uppercased())" } ?? qwenLabel
        }
        if rawTokens.contains(where: { $0.lowercased() == "inkling" }) {
            let ver = rawTokens.first(where: { $0 == "2" || $0 == "1" }) ?? ""
            let tier = rawTokens.first(where: { ["mini", "small", "pro"].contains($0.lowercased()) })?.capitalized ?? ""
            return ["Inkling", ver, tier].filter { !$0.isEmpty }.joined(separator: " ")
        }

        var kept: [String] = []
        var sizeBadge: String?
        for tok in rawTokens {
            if Self.looksLikeParamSize(tok) {
                sizeBadge = tok.uppercased()
            } else if kept.count < 2 {
                kept.append(Self.prettifyFamilyToken(tok))
            }
        }
        let base = kept.isEmpty ? String(work.prefix(18)) : kept.joined(separator: " ")
        if let sizeBadge {
            return "\(base) · \(sizeBadge)"
        }
        return base.count > 22 ? String(base.prefix(20)) + "…" : base
    }

    private static func looksLikeParamSize(_ token: String) -> Bool {
        token.range(of: #"^\d+(?:\.\d+)?[bBmM]$"#, options: .regularExpression) != nil
    }

    private static func prettifyFamilyToken(_ raw: String) -> String {
        let low = raw.lowercased()
        for (prefix, title) in [
            ("qwen", "Qwen"), ("gemma", "Gemma"), ("llama", "Llama"),
            ("deepseek", "DeepSeek"), ("mistral", "Mistral"), ("phi", "Phi"), ("inkling", "Inkling"),
            ("minicpm", "MiniCPM")
        ] {
            if low.hasPrefix(prefix) {
                let suffix = String(raw.dropFirst(prefix.count))
                return suffix.isEmpty ? title : "\(title) \(suffix)"
            }
        }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }
}

public struct GGUFMetadata: Codable, Sendable, Equatable {
    public var architecture: String?
    public var name: String?
    public var parameterCount: Int?
    public var contextLength: Int?
    public var quantizationLabel: String?
    public var chatTemplate: String?
    public var isMultimodal: Bool

    public init(
        architecture: String? = nil,
        name: String? = nil,
        parameterCount: Int? = nil,
        contextLength: Int? = nil,
        quantizationLabel: String? = nil,
        chatTemplate: String? = nil,
        isMultimodal: Bool = false
    ) {
        self.architecture = architecture
        self.name = name
        self.parameterCount = parameterCount
        self.contextLength = contextLength
        self.quantizationLabel = quantizationLabel
        self.chatTemplate = chatTemplate
        self.isMultimodal = isMultimodal
    }
}

/// Automatic purpose/experiment badges derived from model identity — shown in pickers so
/// users can tell at a glance what each brain is FOR (and which ones are experimental).
public enum ModelTag: String, Sendable, CaseIterable {
    case coder = "Coder"
    case medical = "Médico"
    case experimental = "Experimental"
    case light = "Ligero"
    case heavy = "Pesado"
    case cloud = "Nube"
}

public extension LocalModel {
    /// Purpose/caution tags inferred from the model's name/architecture. A model can be
    /// several things at once — e.g. a Coder that is also Experimental (community finetunes
    /// with known template/tool-calling integration issues in llama.cpp).
    var tags: [ModelTag] {
        let name = displayName.lowercased()
        var result: [ModelTag] = []
        if isCloud {
            result.append(.cloud)
            if name.contains("coder") { result.append(.coder) }
            return result
        }
        if name.contains("coder") || architecture == .minicpm { result.append(.coder) }
        if name.contains("medgemma") || name.hasPrefix("med") { result.append(.medical) }
        if name.contains("lfm") || name.contains("abliterated") { result.append(.experimental) }
        let gb = Double(fileSizeBytes) / 1_073_741_824.0
        if gb < 3.5 { result.append(.light) }
        if gb > 5.0 { result.append(.heavy) }
        return result
    }
}
