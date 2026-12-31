import Foundation

public enum LiveResponseComponentKind: String, Codable, Sendable {
    case clockCard
    case newsDigest
}

public enum LiveResponseIntent: String, Codable, Sendable {
    case clock
    case newsDigest
}

public struct LiveNewsItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public var summary: String?
    public var source: String?
    public var sourceURL: String?
    public var articleURL: String?
    public var publishedAt: Date?
    public var publishedLabel: String?

    public init(
        id: UUID = UUID(),
        title: String,
        summary: String? = nil,
        source: String? = nil,
        sourceURL: String? = nil,
        articleURL: String? = nil,
        publishedAt: Date? = nil,
        publishedLabel: String? = nil
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.source = source
        self.sourceURL = sourceURL
        self.articleURL = articleURL
        self.publishedAt = publishedAt
        self.publishedLabel = publishedLabel
    }
}

public struct LiveNewsSection: Codable, Sendable, Equatable {
    public var title: String
    public var items: [LiveNewsItem]

    public init(title: String, items: [LiveNewsItem]) {
        self.title = title
        self.items = items
    }
}

public struct LiveNewsDigestPayload: Codable, Sendable, Equatable {
    public var country: String
    public var generatedAt: Date
    public var sections: [LiveNewsSection]

    public init(country: String, generatedAt: Date = Date(), sections: [LiveNewsSection]) {
        self.country = country
        self.generatedAt = generatedAt
        self.sections = sections
    }

    public func markdownFallback(maxItemsPerSection: Int = 3) -> String {
        sections.compactMap { section in
            let rows = section.items.prefix(maxItemsPerSection).map { item in
                let published = item.publishedAt?.formatted(.relative(presentation: .named)) ?? item.publishedLabel
                let meta = [item.source, published]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                return "- \(item.title)" + (meta.isEmpty ? "" : " — \(meta)")
            }
            guard !rows.isEmpty else { return nil }
            return "### \(section.title)\n" + rows.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

public struct LiveResponseComponent: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var kind: LiveResponseComponentKind
    public var props: [String: String]

    public init(
        id: UUID = UUID(),
        kind: LiveResponseComponentKind,
        props: [String: String] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.props = props
    }

    public static func newsDigest(payload: LiveNewsDigestPayload) -> LiveResponseComponent? {
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return LiveResponseComponent(
            kind: .newsDigest,
            props: ["payload": String(decoding: data, as: UTF8.self)]
        )
    }

    public var decodedNewsDigestPayload: LiveNewsDigestPayload? {
        guard kind == .newsDigest, let raw = props["payload"] else { return nil }
        return try? JSONDecoder().decode(LiveNewsDigestPayload.self, from: Data(raw.utf8))
    }
}

public enum LiveResponsePlanner {
    public static func components(
        forUserText text: String,
        enabled: Bool,
        timeZone: TimeZone = .current
    ) -> [LiveResponseComponent] {
        guard enabled else { return [] }
        guard isDirectClockQuery(text) else { return [] }

        return [
            LiveResponseComponent(
                kind: .clockCard,
                props: [
                    "timezone": timeZone.identifier,
                    "style": "digital",
                ]
            )
        ]
    }

    public static func directIntent(forUserText text: String) -> LiveResponseIntent? {
        if isDirectClockQuery(text) { return .clock }
        if isDirectNewsQuery(text) { return .newsDigest }
        return nil
    }

    public static func isDirectClockQuery(_ text: String) -> Bool {
        let normalized = normalizedIntentText(text)
        guard normalized.count <= 80 else { return false }
        let filler = #"(?:(?:hola|oye|ey|gordito|amigo|por favor|please|dime)\s+)*"#
        let suffix = #"(?:\s+(?:ahora|right now|por favor|please))*"#
        let spanish = #"^"# + filler + #"(?:que hora es|que horas son|hora actual|hora local|fecha y hora actual)"# + suffix + #"$"#
        let english = #"^"# + filler + #"(?:what time is it|current time|time now|local time)"# + suffix + #"$"#
        return normalized.range(of: spanish, options: .regularExpression) != nil
            || normalized.range(of: english, options: .regularExpression) != nil
    }

    public static func isDirectNewsQuery(_ text: String) -> Bool {
        let normalized = normalizedIntentText(text)
        guard normalized.count <= 120 else { return false }
        let hasNewsTerm = ["noticias", "news", "actualidad", "titulares", "headlines"]
            .contains { normalized.contains($0) }
        guard hasNewsTerm else { return false }
        let hasFreshnessTerm = ["hoy", "today", "latest", "ultimas", "ahora", "current", "relevantes", "top"]
            .contains { normalized.contains($0) }
        if hasFreshnessTerm { return true }
        return normalized.hasPrefix("noticias")
            || normalized.hasPrefix("news")
            || normalized.hasPrefix("dame noticias")
            || normalized.hasPrefix("que noticias")
            || normalized.hasPrefix("what news")
    }

    public static func newsTopics(forUserText text: String) -> [String] {
        let normalized = normalizedIntentText(text)
        var topics: [String] = []

        if normalized.contains("colombia") { topics.append("Colombia actualidad") }
        if normalized.contains("mundo") || normalized.contains("world") || normalized.contains("internacional") {
            topics.append("Mundo actualidad")
        }
        if normalized.contains("tecnolog") || normalized.contains("tech") || normalized.contains("inteligencia artificial") || normalized.contains(" ai") {
            topics.append("Tecnología inteligencia artificial")
        }
        if normalized.contains("apple") { topics.append("Apple") }
        if normalized.contains("deporte") || normalized.contains("futbol") || normalized.contains("sports") {
            topics.append("Deportes")
        }
        if normalized.contains("econom") || normalized.contains("mercado") || normalized.contains("market") {
            topics.append("Economía y mercados")
        }

        if topics.isEmpty {
            topics = ["Actualidad", "Mundo actualidad", "Tecnología"]
        }
        var unique: [String] = []
        for topic in topics where !unique.contains(topic) {
            unique.append(topic)
        }
        return Array(unique.prefix(4))
    }

    private static func normalizedIntentText(_ text: String) -> String {
        let folded = text
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
    }
}
