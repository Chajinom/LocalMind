import Foundation

public struct CloudModelSpec: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var displayName: String
    public var providerName: String
    public var summary: String
    public var promptPricePerMillion: Double
    public var completionPricePerMillion: Double
    public var contextLength: Int
    public var isMultimodal: Bool

    public init(
        id: String,
        displayName: String,
        providerName: String,
        summary: String = "",
        promptPricePerMillion: Double,
        completionPricePerMillion: Double,
        contextLength: Int = 128_000,
        isMultimodal: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.providerName = providerName
        self.summary = summary
        self.promptPricePerMillion = promptPricePerMillion
        self.completionPricePerMillion = completionPricePerMillion
        self.contextLength = contextLength
        self.isMultimodal = isMultimodal
    }

    public var isFree: Bool {
        promptPricePerMillion == 0 && completionPricePerMillion == 0
    }

    public func toLocalModel() -> LocalModel {
        let deterministicID = Self.stableUUID(for: id)
        let safeEncoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let virtualURL = URL(string: "openrouter://model/\(safeEncoded)") ?? URL(fileURLWithPath: "/openrouter/\(id)")
        return LocalModel(
            id: deterministicID,
            displayName: displayName,
            registryTag: id,
            fileURL: virtualURL,
            fileSizeBytes: 0,
            architecture: Self.inferArchitecture(from: id),
            source: .cloudOpenRouter,
            estimatedVRAMBytes: 0,
            hardwareFit: .comfortable,
            isMultimodal: isMultimodal,
            contextLength: contextLength,
            promptPricePerMillion: promptPricePerMillion,
            completionPricePerMillion: completionPricePerMillion
        )
    }

    private static func inferArchitecture(from modelID: String) -> ArchitectureFamily {
        let low = modelID.lowercased()
        if low.contains("gemma") || low.contains("gemini") { return .gemma }
        if low.contains("deepseek") { return .deepseek }
        if low.contains("qwen") { return .qwen }
        if low.contains("llama") { return .llama }
        if low.contains("mistral") { return .mistral }
        return .unknown
    }

    public static func stableUUID(for seed: String) -> UUID {
        var hash1: UInt64 = 14695981039346656037
        var hash2: UInt64 = 1099511628211
        for byte in seed.utf8 {
            hash1 ^= UInt64(byte)
            hash1 = hash1 &* 1099511628211
            hash2 = (hash2 &* 16777619) ^ UInt64(byte)
        }
        let bytes: [UInt8] = [
            UInt8((hash1 >> 56) & 0xff), UInt8((hash1 >> 48) & 0xff),
            UInt8((hash1 >> 40) & 0xff), UInt8((hash1 >> 32) & 0xff),
            UInt8((hash1 >> 24) & 0xff), UInt8((hash1 >> 16) & 0xff),
            UInt8(((hash1 >> 8) & 0x0f) | 0x40), UInt8(hash1 & 0xff),
            UInt8(((hash2 >> 56) & 0x3f) | 0x80), UInt8((hash2 >> 48) & 0xff),
            UInt8((hash2 >> 40) & 0xff), UInt8((hash2 >> 32) & 0xff),
            UInt8((hash2 >> 24) & 0xff), UInt8((hash2 >> 16) & 0xff),
            UInt8((hash2 >> 8) & 0xff), UInt8(hash2 & 0xff),
        ]
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

public enum OpenRouterCatalog {
    public static let defaultEnabledIDs: [String] = [
        "google/gemini-3-flash-preview",
        "google/gemini-2.5-flash-lite",
        "deepseek/deepseek-v3.2",
    ]

    public static let curatedModels: [CloudModelSpec] = [
        CloudModelSpec(
            id: "google/gemini-3-flash-preview",
            displayName: "Gemini 3 Flash",
            providerName: "Google",
            summary: "Equilibrio ideal para crear páginas web, código y agentes con gran contexto (1M).",
            promptPricePerMillion: 0.50,
            completionPricePerMillion: 3.00,
            contextLength: 1_048_576,
            isMultimodal: true
        ),
        CloudModelSpec(
            id: "google/gemini-2.5-flash-lite",
            displayName: "Gemini 2.5 Flash Lite",
            providerName: "Google",
            summary: "Ultra económico para iteraciones rápidas y borradores largos.",
            promptPricePerMillion: 0.10,
            completionPricePerMillion: 0.40,
            contextLength: 1_048_576,
            isMultimodal: true
        ),
        CloudModelSpec(
            id: "deepseek/deepseek-v3.2",
            displayName: "DeepSeek V3.2",
            providerName: "DeepSeek",
            summary: "Excelente en código y herramientas a precio mínimo.",
            promptPricePerMillion: 0.26,
            completionPricePerMillion: 0.38,
            contextLength: 163_840,
            isMultimodal: false
        ),
        CloudModelSpec(
            id: "google/gemini-3.1-pro-preview",
            displayName: "Gemini 3.1 Pro",
            providerName: "Google",
            summary: "Máxima calidad de diseño, arquitectura y proyectos complejos.",
            promptPricePerMillion: 2.00,
            completionPricePerMillion: 12.00,
            contextLength: 1_048_576,
            isMultimodal: true
        ),
        CloudModelSpec(
            id: "anthropic/claude-haiku-4.5",
            displayName: "Claude Haiku 4.5",
            providerName: "Anthropic",
            summary: "Rápido y preciso en código y redacción con costo moderado.",
            promptPricePerMillion: 1.00,
            completionPricePerMillion: 5.00,
            contextLength: 200_000,
            isMultimodal: true
        ),
        CloudModelSpec(
            id: "anthropic/claude-sonnet-4.6",
            displayName: "Claude Sonnet 4.6",
            providerName: "Anthropic",
            summary: "Nivel frontera en ingeniería y prosa (más costoso).",
            promptPricePerMillion: 3.00,
            completionPricePerMillion: 15.00,
            contextLength: 1_000_000,
            isMultimodal: true
        ),
    ]
}

public struct CloudCostRecord: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var modelID: String
    public var modelDisplayName: String
    public var conversationID: UUID?
    public var promptTokens: Int
    public var completionTokens: Int
    public var costUSD: Double
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        modelID: String,
        modelDisplayName: String,
        conversationID: UUID? = nil,
        promptTokens: Int,
        completionTokens: Int,
        costUSD: Double,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.conversationID = conversationID
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.costUSD = costUSD
        self.createdAt = createdAt
    }
}

public struct CloudModelBreakdown: Sendable, Identifiable, Equatable {
    public var id: String { modelID }
    public var modelID: String
    public var modelDisplayName: String
    public var turnsCount: Int
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalCostUSD: Double

    public init(
        modelID: String,
        modelDisplayName: String,
        turnsCount: Int,
        promptTokens: Int,
        completionTokens: Int,
        totalCostUSD: Double
    ) {
        self.modelID = modelID
        self.modelDisplayName = modelDisplayName
        self.turnsCount = turnsCount
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalCostUSD = totalCostUSD
    }
}

public struct CloudUsageSummary: Sendable, Equatable {
    public var todayUSD: Double
    public var monthUSD: Double
    public var allTimeUSD: Double
    public var totalPromptTokens: Int
    public var totalCompletionTokens: Int
    public var totalTurns: Int
    public var byModel: [CloudModelBreakdown]

    public static let empty = CloudUsageSummary(
        todayUSD: 0,
        monthUSD: 0,
        allTimeUSD: 0,
        totalPromptTokens: 0,
        totalCompletionTokens: 0,
        totalTurns: 0,
        byModel: []
    )

    public init(
        todayUSD: Double,
        monthUSD: Double,
        allTimeUSD: Double,
        totalPromptTokens: Int,
        totalCompletionTokens: Int,
        totalTurns: Int,
        byModel: [CloudModelBreakdown]
    ) {
        self.todayUSD = todayUSD
        self.monthUSD = monthUSD
        self.allTimeUSD = allTimeUSD
        self.totalPromptTokens = totalPromptTokens
        self.totalCompletionTokens = totalCompletionTokens
        self.totalTurns = totalTurns
        self.byModel = byModel
    }
}

public struct OpenRouterCreditsInfo: Sendable, Equatable {
    public var totalCreditsUSD: Double
    public var totalUsageUSD: Double

    public var remainingUSD: Double {
        max(0, totalCreditsUSD - totalUsageUSD)
    }

    public init(totalCreditsUSD: Double, totalUsageUSD: Double) {
        self.totalCreditsUSD = totalCreditsUSD
        self.totalUsageUSD = totalUsageUSD
    }
}

public enum CloudCostFormatter {
    public static func formatUSD(_ amount: Double) -> String {
        if amount == 0 { return "$0.00" }
        if amount < 0.0001 { return String(format: "$%.5f", amount) }
        if amount < 0.01 { return String(format: "$%.4f", amount) }
        if amount < 1.0 { return String(format: "$%.3f", amount) }
        return String(format: "$%.2f", amount)
    }

    public static func formatRatePair(promptPerMillion: Double, completionPerMillion: Double) -> String {
        if promptPerMillion == 0 && completionPerMillion == 0 {
            return "Gratis"
        }
        let inStr = promptPerMillion < 1 ? String(format: "$%.2f", promptPerMillion) : String(format: "$%.2f", promptPerMillion)
        let outStr = completionPerMillion < 1 ? String(format: "$%.2f", completionPerMillion) : String(format: "$%.2f", completionPerMillion)
        return "\(inStr)/\(outStr) · 1M"
    }

    public static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
