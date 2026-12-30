import Foundation

public enum MemoryCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case identity
    case preferences
    case project
    case decision
    case episode

    public var id: String { rawValue }

    public var defaultPathPrefix: String {
        switch self {
        case .identity: "/user/identity"
        case .preferences: "/user/preferences"
        case .project: "/projects"
        case .decision: "/decisions"
        case .episode: "/episodes"
        }
    }
}

public struct MemoryItem: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var path: String
    public var category: MemoryCategory
    public var title: String
    public var content: String
    public var importance: Int
    public var isPinned: Bool
    public var supersededByID: UUID?
    public var sourceConversationID: UUID?
    public let createdAt: Date
    public var updatedAt: Date
    public var lastAccessedAt: Date?

    public init(
        id: UUID = UUID(),
        path: String,
        category: MemoryCategory = .identity,
        title: String,
        content: String,
        importance: Int = 3,
        isPinned: Bool = false,
        supersededByID: UUID? = nil,
        sourceConversationID: UUID? = nil,
        createdAt: Date = .init(),
        updatedAt: Date = .init(),
        lastAccessedAt: Date? = nil
    ) {
        self.id = id
        self.path = Self.normalizePath(path, fallbackCategory: category)
        self.category = category
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        self.importance = min(5, max(1, importance))
        self.isPinned = isPinned
        self.supersededByID = supersededByID
        self.sourceConversationID = sourceConversationID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastAccessedAt = lastAccessedAt
    }

    public var isActive: Bool {
        supersededByID == nil
    }

    public var isCoreTier1: Bool {
        isActive && (isPinned || importance >= 4 || category == .identity)
    }

    public static func normalizePath(_ raw: String, fallbackCategory: MemoryCategory = .identity) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty else { return fallbackCategory.defaultPathPrefix }
        let withLeading = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        let cleaned = withLeading.replacingOccurrences(of: "//+", with: "/", options: .regularExpression)
        if cleaned.count > 1 && cleaned.hasSuffix("/") {
            return String(cleaned.dropLast())
        }
        return cleaned
    }
}

public struct MemorySearchResult: Codable, Sendable, Identifiable, Equatable {
    public var item: MemoryItem
    public var score: Double
    public var matchedByLexical: Bool
    public var matchedByVector: Bool

    public var id: UUID { item.id }

    public init(
        item: MemoryItem,
        score: Double,
        matchedByLexical: Bool = false,
        matchedByVector: Bool = false
    ) {
        self.item = item
        self.score = score
        self.matchedByLexical = matchedByLexical
        self.matchedByVector = matchedByVector
    }
}

public struct MemoryPathSummary: Codable, Sendable, Identifiable, Equatable {
    public var path: String
    public var activeCount: Int
    public var sampleTitles: [String]

    public var id: String { path }

    public init(path: String, activeCount: Int, sampleTitles: [String]) {
        self.path = path
        self.activeCount = activeCount
        self.sampleTitles = sampleTitles
    }
}

public struct ConversationSummary: Codable, Sendable, Equatable {
    public let conversationID: UUID
    public var summaryText: String
    public var compactedMessageCount: Int
    public var updatedAt: Date

    public init(
        conversationID: UUID,
        summaryText: String,
        compactedMessageCount: Int,
        updatedAt: Date = .init()
    ) {
        self.conversationID = conversationID
        self.summaryText = summaryText
        self.compactedMessageCount = compactedMessageCount
        self.updatedAt = updatedAt
    }
}
