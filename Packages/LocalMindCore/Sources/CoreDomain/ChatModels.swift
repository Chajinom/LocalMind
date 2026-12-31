import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ChatRole: String, Codable, Sendable, CaseIterable {
    case system
    case user
    case assistant
    case tool
}

public enum MessageStatus: String, Codable, Sendable {
    case pending
    case streaming
    case completed
    case failed
}

public enum ToolPermissionTier: String, Codable, Sendable {
    case greenAuto
    case yellowSession
    case redExplicitApproval
    case interactiveQuestion
}

public enum AgentStepStatus: String, Codable, Sendable {
    case running
    case awaitingApproval
    case awaitingUserInput
    case completed
    case denied
    case failed
}

public struct AgentToolStep: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var toolCallID: String
    public var toolName: String
    public var argumentsJSON: String
    public var permissionTier: ToolPermissionTier
    public var status: AgentStepStatus
    public var summary: String
    public var previewDetail: String?
    public var options: [String]?
    public var output: String?
    public var durationMs: Int?

    public init(
        id: UUID = UUID(),
        toolCallID: String,
        toolName: String,
        argumentsJSON: String,
        permissionTier: ToolPermissionTier = .greenAuto,
        status: AgentStepStatus = .running,
        summary: String = "",
        previewDetail: String? = nil,
        options: [String]? = nil,
        output: String? = nil,
        durationMs: Int? = nil
    ) {
        self.id = id
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.permissionTier = permissionTier
        self.status = status
        self.summary = summary
        self.previewDetail = previewDetail
        self.options = options
        self.output = output
        self.durationMs = durationMs
    }
}

public struct ChatAttachment: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case image
        case document
        case directory
    }

    public let id: UUID
    public var kind: Kind
    public var displayName: String
    public var filePath: String?
    public var fileSizeBytes: Int64
    /// Ephemeral compressed `data:image/jpeg;base64,...` kept ONLY in memory for live multimodal vision (`mmproj`),
    /// stripped before SQLite persistence so chat history never bloats disk with duplicated photos.
    public var ephemeralImageDataURI: String?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        displayName: String,
        filePath: String? = nil,
        fileSizeBytes: Int64 = 0,
        ephemeralImageDataURI: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.filePath = filePath
        self.fileSizeBytes = fileSizeBytes
        self.ephemeralImageDataURI = ephemeralImageDataURI
    }

    public var strippedForPersistence: ChatAttachment {
        var copy = self
        copy.ephemeralImageDataURI = nil
        return copy
    }

    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "tif", "bmp"
    ]

    /// Returns an in-memory data URI, or reloads and compresses the image from `filePath` on disk
    /// when `ephemeralImageDataURI` was stripped for SQLite persistence or loaded via `fs_read`.
    public func resolvedImageDataURI(maxDimension: Int = 1280) -> String? {
        if let existing = ephemeralImageDataURI, !existing.isEmpty {
            return existing
        }
        guard kind == .image, let path = filePath, !path.isEmpty else { return nil }
        return Self.encodeImageFileToDataURI(atPath: path, maxDimension: maxDimension)
    }

    public static func encodeImageFileToDataURI(atPath path: String, maxDimension: Int = 1280) -> String? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let mutable = NSMutableData()
                if let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) {
                    let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
                    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
                    if CGImageDestinationFinalize(dest), mutable.length > 0 {
                        return "data:image/jpeg;base64," + (mutable as Data).base64EncodedString()
                    }
                }
            }
        }

        // Fallback for small raw web-compatible image files
        let ext = url.pathExtension.lowercased()
        let mime: String?
        switch ext {
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "webp": mime = "image/webp"
        case "gif": mime = "image/gif"
        default: mime = nil
        }
        if let mime,
           let raw = try? Data(contentsOf: url),
           !raw.isEmpty,
           raw.count <= 4 * 1024 * 1024 {
            return "data:\(mime);base64," + raw.base64EncodedString()
        }
        return nil
    }
}

public struct ChatMessage: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let role: ChatRole
    public var content: String
    public var thinking: String?
    public var status: MessageStatus
    public var toolCalls: [ToolCallRequest]?
    public var toolCallID: String?
    public var toolName: String?
    public var agentSteps: [AgentToolStep]
    public var attachments: [ChatAttachment]
    public var responseComponents: [LiveResponseComponent]
    public var usage: GenerationUsage?
    public var modelLabel: String?

    public init(
        id: UUID = UUID(),
        role: ChatRole,
        content: String,
        thinking: String? = nil,
        status: MessageStatus = .completed,
        toolCalls: [ToolCallRequest]? = nil,
        toolCallID: String? = nil,
        toolName: String? = nil,
        agentSteps: [AgentToolStep] = [],
        attachments: [ChatAttachment] = [],
        responseComponents: [LiveResponseComponent] = [],
        usage: GenerationUsage? = nil,
        modelLabel: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.thinking = thinking
        self.status = status
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.agentSteps = agentSteps
        self.attachments = attachments
        self.responseComponents = responseComponents
        self.usage = usage
        self.modelLabel = modelLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.role = try c.decode(ChatRole.self, forKey: .role)
        self.content = try c.decode(String.self, forKey: .content)
        self.thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        self.status = try c.decodeIfPresent(MessageStatus.self, forKey: .status) ?? .completed
        self.toolCalls = try c.decodeIfPresent([ToolCallRequest].self, forKey: .toolCalls)
        self.toolCallID = try c.decodeIfPresent(String.self, forKey: .toolCallID)
        self.toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        self.agentSteps = try c.decodeIfPresent([AgentToolStep].self, forKey: .agentSteps) ?? []
        self.attachments = try c.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        self.responseComponents = try c.decodeIfPresent([LiveResponseComponent].self, forKey: .responseComponents) ?? []
        self.usage = try c.decodeIfPresent(GenerationUsage.self, forKey: .usage)
        self.modelLabel = try c.decodeIfPresent(String.self, forKey: .modelLabel)
    }
}

public struct Conversation: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "",
        createdAt: Date = .init(),
        updatedAt: Date = .init()
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum ConversationTitler {
    /// Zero-latency heuristic cleaner that strips conversational greetings/fillers ("amigo querido dame un analisis de...")
    /// so the sidebar immediately shows the real topic instead of "amigo querido dame un a...".
    public static func instantSmartTitle(from rawUserText: String, attachmentNames: [String] = []) -> String {
        // Collapse any inline absolute paths (/Users/.../01_GEN_pericopas_v28.md) down to their clean basename
        let pathCollapsed = rawUserText.replacingOccurrences(
            of: #"(?:~|/Users|/var|/private|/Volumes|/tmp)(?:/[^\s"'<>]+)+"#,
            with: "",
            options: .regularExpression
        )
        var inlineFileNames: [String] = attachmentNames
        if inlineFileNames.isEmpty,
           let m = rawUserText.range(of: #"(?:~|/Users|/var|/private|/Volumes|/tmp)(?:/[^\s"'<>]+)+"#, options: .regularExpression) {
            let p = String(rawUserText[m])
            let base = (p as NSString).lastPathComponent
            if !base.isEmpty { inlineFileNames.append(base) }
        }

        var text = pathCollapsed
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"[:;][dDpP\)\(]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b(ja){2,}[a-z]*\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let prefixPatterns = [
            #"^(?:hola|buenos?\s+d[ií]as|buenas?\s+(?:tardes|noches)|hey|oye|ey)\b[\s,!¡\.]*"#,
            #"^(?:querido\s+)?amigo(?:\s+(?:querido|m[ií]o))?\b[\s,!¡\.]*"#,
            #"^(?:por\s+favor|please|plis)\b[\s,!¡\.]*"#,
            #"^(?:me\s+(?:puedes|podr[ií]as|quieres|ayudas\s+a)|puedes|podr[ií]as|quiero\s+que(?:\s+me)?|necesito\s+que(?:\s+me)?|ay[uú]dame\s+a)\b[\s,]*"#,
            #"^(?:dame|darme|dime|decirme|hazme|hacerme|traeme|tr[aá]eme|mu[eé]strame|busca|buscar|analiza|haz)\b[\s,]*"#,
            #"^(?:un\s+(?:an[aá]lisis|resumen|informe|vistazo|reporte)\s+(?:sobre|de)|una\s+lista\s+de)\b[\s,]*"#,
            #"^(?:las\s+|los\s+|el\s+|la\s+|unos?\s+|unas?\s+)"#,
        ]

        var changed = true
        var passes = 0
        while changed && passes < 6 {
            changed = false
            passes += 1
            for pat in prefixPatterns {
                if let r = text.range(of: pat, options: [.regularExpression, .caseInsensitive]) {
                    let candidate = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if candidate.count >= 4 {
                        text = candidate
                        changed = true
                    }
                }
            }
        }

        // Strip trailing polite closers ("por favor", "gracias")
        text = text.replacingOccurrences(
            of: #"[\s,\.!\?¿¡]*(?:por\s+favor|muchas\s+gracias|gracias|please)[\s\.!\?]*$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".,:;!?¿¡-")))

        if let firstFile = inlineFileNames.first {
            let genericDocPhrases = ["este documento", "este archivo", "esta imagen", "esta foto", "esta carpeta", "esto"]
            for phrase in genericDocPhrases {
                text = text.replacingOccurrences(of: phrase, with: firstFile, options: .caseInsensitive)
            }
            if text.isEmpty || text.count < 5 {
                text = firstFile
            } else if !text.lowercased().contains(firstFile.lowercased()) && text.count <= 20 {
                text = "\(text) · \(firstFile)"
            }
        }

        if text.isEmpty {
            text = inlineFileNames.first ?? "Nueva conversación"
        }

        if text.count > 38 {
            let slice = String(text.prefix(38))
            if let lastSpace = slice.lastIndex(of: " "), slice.distance(from: slice.startIndex, to: lastSpace) >= 18 {
                text = String(slice[..<lastSpace])
            } else {
                text = slice
            }
        }

        guard let first = text.first else { return "Nueva conversación" }
        return String(first).uppercased() + text.dropFirst()
    }

    public static func sanitizeGeneratedTitle(_ raw: String) -> String? {
        var cleaned = raw
            .replacingOccurrences(of: "<think>[\\s\\S]*?</think>", with: "", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        cleaned = cleaned
            .replacingOccurrences(of: #"^(?:t[ií]tulo|title|asunto)\s*:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'«»*#_`.,:;!¡?¿- "))
        guard cleaned.count >= 3 else { return nil }
        if cleaned.count > 42 {
            let slice = String(cleaned.prefix(42))
            cleaned = slice.lastIndex(of: " ").map { String(slice[..<$0]) } ?? slice
        }
        return String(cleaned.prefix(1)).uppercased() + cleaned.dropFirst()
    }
}
