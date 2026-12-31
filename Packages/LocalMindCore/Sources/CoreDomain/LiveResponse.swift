import Foundation

public enum LiveResponseComponentKind: String, Codable, Sendable {
    case clockCard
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
