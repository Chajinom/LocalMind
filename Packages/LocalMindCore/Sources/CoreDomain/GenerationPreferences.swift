import Foundation

public enum ResponseVerbosity: String, Codable, CaseIterable, Identifiable, Sendable {
    case concise
    case balanced
    case detailed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .concise: "Breve (Menos calor)"
        case .balanced: "Normal"
        case .detailed: "Detallada"
        }
    }
}

public enum ContextWindowTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case k32 = "32k"
    case k64 = "64k"
    case k128 = "128k"
    case k256 = "256k"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: "Auto (128K)"
        case .k32: "32K (Fresco)"
        case .k64: "64K"
        case .k128: "128K"
        case .k256: "256K (Máx)"
        }
    }

    public var explicitTokens: Int? {
        switch self {
        case .auto: nil
        case .k32: 32_768
        case .k64: 65_536
        case .k128: 131_072
        case .k256: 262_144
        }
    }
}

/// A modular, toggleable agent capability ("Skill") editable by Pro users in Settings.
public struct AgentSkill: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var icon: String
    public var instructions: String
    public var isEnabled: Bool
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "wand.and.stars",
        instructions: String,
        isEnabled: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.instructions = instructions
        self.isEnabled = isEnabled
        self.isBuiltIn = isBuiltIn
    }

    public static let defaultBuiltIns: [AgentSkill] = [
        AgentSkill(
            id: UUID(uuidString: "10000000-0000-4000-8000-000000000001")!,
            name: "Triaje Seguro de Correo",
            icon: "envelope.badge.shield.half.filled",
            instructions: "FLUJO OBLIGATORIO DE 3 PASOS: 1) Invoca `mail_inspect` (pasa `exclude_recent_days` si piden excluir días recientes). 2) Si piden un HTML/dashboard o clasificación completa, invoca SIEMPRE `swarm_classify_dataset(dataset_path: \"/tmp/localmind_datasets/mail_inspect_latest.json\", items_key: \"senders\", categories: [\"BASURA\", \"PUBLICIDAD\", \"INTERESANTE\", \"PROTEGER\"])` ANTES de crear el HTML para que cada remitente tenga `s.category` y `s.reason` reales. 3) Invoca `artifact_create` pasando `dataset_path: \"/tmp/localmind_datasets/mail_inspect_latest.json\"` usando `dataset.total_messages`, `s.name`, `s.category` y `s.reason`. PROHIBIDO responder/enviar correos y PROHIBIDO borrar sin aprobación.",
            isEnabled: true,
            isBuiltIn: true
        ),
        AgentSkill(
            id: UUID(uuidString: "10000000-0000-4000-8000-000000000002")!,
            name: "Cirujano de Código Swift 6",
            icon: "hammer.fill",
            instructions: "Antes de modificar un proyecto usa `fs_outline` para entender la estructura, aplica cambios mínimos con `fs_edit` respetando Swift 6 strict concurrency y valida siempre compilación/tests.",
            isEnabled: true,
            isBuiltIn: true
        ),
        AgentSkill(
            id: UUID(uuidString: "10000000-0000-4000-8000-000000000003")!,
            name: "Exégesis y Comparación Documental",
            icon: "book.pages.fill",
            instructions: "Al comparar versiones de un texto o libro, contrasta fidelidad al sentido original, claridad literaria y añadidos interpretativos sin inventar citas.",
            isEnabled: false,
            isBuiltIn: true
        ),
    ]
}

/// User-controlled output, citation, thermal/token efficiency, and Pro Agent Soul & Skills preferences.
public struct GenerationPreferences: Codable, Sendable, Equatable {
    public static let defaultSoul = """
    Eres el copiloto local leal, directo y riguroso del usuario. Priorizas datos verificados sobre suposiciones, cuidas los recursos del Mac y respetas líneas rojas inquebrantables: jamás responder ni enviar correos en nombre del usuario y jamás ejecutar acciones destructivas sin presentar antes un diagnóstico claro.
    """

    public var plainCleanText: Bool
    public var includeSources: Bool
    public var macBookAirCoolMode: Bool
    public var verbosity: ResponseVerbosity
    /// Controls deep chain-of-thought (`enable_thinking`) per message without restarting the engine.
    public var thinkingEnabled: Bool
    public var livingResponsesEnabled: Bool
    /// Editable core identity & principles ("Soul") for Intermediate/Pro users.
    public var agentSoul: String
    /// Modular toggleable Skills injected when enabled.
    public var skills: [AgentSkill]
    /// Optional user-defined short nicknames per model filename.
    public var modelAliases: [String: String]
    /// Optional user-defined SF Symbol icons per model filename.
    public var modelIcons: [String: String]
    /// Unified KV context pool size preference (`auto` = hardware-adaptive up to 128K/256K).
    public var contextWindowTier: ContextWindowTier
    /// Master switch for optional OpenRouter cloud models.
    public var openRouterEnabled: Bool
    /// Enabled OpenRouter model IDs shown in the model selector.
    public var enabledCloudModelIDs: [String]
    /// User-added custom OpenRouter models beyond the curated list.
    public var customCloudModels: [CloudModelSpec]
    /// Curated OpenRouter model IDs explicitly deleted by the user.
    public var hiddenCuratedCloudModelIDs: [String]
    /// Optional monthly budget warning threshold in USD (0 = disabled).
    public var monthlyCloudBudgetWarningUSD: Double

    public static let curatedModelIcons: [String] = [
        "bolt.fill", "cpu.fill", "sparkles", "brain.head.profile",
        "diamond.fill", "flame.fill", "atom", "terminal.fill",
        "crown.fill", "wand.and.stars", "cloud.fill"
    ]

    public init(
        plainCleanText: Bool = true,
        includeSources: Bool = true,
        macBookAirCoolMode: Bool = false,
        verbosity: ResponseVerbosity = .balanced,
        thinkingEnabled: Bool = false,
        livingResponsesEnabled: Bool = true,
        agentSoul: String = Self.defaultSoul,
        skills: [AgentSkill] = AgentSkill.defaultBuiltIns,
        modelAliases: [String: String] = [:],
        modelIcons: [String: String] = [:],
        contextWindowTier: ContextWindowTier = .auto,
        openRouterEnabled: Bool = true,
        enabledCloudModelIDs: [String] = OpenRouterCatalog.defaultEnabledIDs,
        customCloudModels: [CloudModelSpec] = [],
        hiddenCuratedCloudModelIDs: [String] = [],
        monthlyCloudBudgetWarningUSD: Double = 5.0
    ) {
        self.plainCleanText = plainCleanText
        self.includeSources = includeSources
        self.macBookAirCoolMode = macBookAirCoolMode
        self.verbosity = verbosity
        self.thinkingEnabled = thinkingEnabled
        self.livingResponsesEnabled = livingResponsesEnabled
        self.agentSoul = agentSoul
        self.skills = skills
        self.modelAliases = modelAliases
        self.modelIcons = modelIcons
        self.contextWindowTier = contextWindowTier
        self.openRouterEnabled = openRouterEnabled
        self.enabledCloudModelIDs = enabledCloudModelIDs
        self.customCloudModels = customCloudModels
        self.hiddenCuratedCloudModelIDs = hiddenCuratedCloudModelIDs
        self.monthlyCloudBudgetWarningUSD = monthlyCloudBudgetWarningUSD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.plainCleanText = try c.decodeIfPresent(Bool.self, forKey: .plainCleanText) ?? true
        self.includeSources = try c.decodeIfPresent(Bool.self, forKey: .includeSources) ?? true
        self.macBookAirCoolMode = try c.decodeIfPresent(Bool.self, forKey: .macBookAirCoolMode) ?? false
        self.verbosity = try c.decodeIfPresent(ResponseVerbosity.self, forKey: .verbosity) ?? .balanced
        self.thinkingEnabled = try c.decodeIfPresent(Bool.self, forKey: .thinkingEnabled) ?? false
        self.livingResponsesEnabled = try c.decodeIfPresent(Bool.self, forKey: .livingResponsesEnabled) ?? true
        self.agentSoul = try c.decodeIfPresent(String.self, forKey: .agentSoul) ?? Self.defaultSoul
        var loadedSkills = try c.decodeIfPresent([AgentSkill].self, forKey: .skills) ?? AgentSkill.defaultBuiltIns
        for builtIn in AgentSkill.defaultBuiltIns {
            if let idx = loadedSkills.firstIndex(where: { $0.id == builtIn.id && $0.isBuiltIn }) {
                loadedSkills[idx].instructions = builtIn.instructions
            }
        }
        self.skills = loadedSkills
        self.modelAliases = try c.decodeIfPresent([String: String].self, forKey: .modelAliases) ?? [:]
        self.modelIcons = try c.decodeIfPresent([String: String].self, forKey: .modelIcons) ?? [:]
        self.contextWindowTier = try c.decodeIfPresent(ContextWindowTier.self, forKey: .contextWindowTier) ?? .auto
        self.openRouterEnabled = try c.decodeIfPresent(Bool.self, forKey: .openRouterEnabled) ?? true
        self.enabledCloudModelIDs = try c.decodeIfPresent([String].self, forKey: .enabledCloudModelIDs) ?? OpenRouterCatalog.defaultEnabledIDs
        self.customCloudModels = try c.decodeIfPresent([CloudModelSpec].self, forKey: .customCloudModels) ?? []
        self.hiddenCuratedCloudModelIDs = try c.decodeIfPresent([String].self, forKey: .hiddenCuratedCloudModelIDs) ?? []
        self.monthlyCloudBudgetWarningUSD = try c.decodeIfPresent(Double.self, forKey: .monthlyCloudBudgetWarningUSD) ?? 5.0
    }

    public func resolvedTitle(for model: LocalModel) -> String {
        if let custom = modelAliases[model.customizationKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        return model.defaultShortName
    }

    public func resolvedIcon(for model: LocalModel) -> String {
        if let custom = modelIcons[model.customizationKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        return model.defaultSymbolName
    }

    public var effectiveMaxTokens: Int {
        if macBookAirCoolMode {
            return verbosity == .concise ? 768 : 1280
        }
        switch verbosity {
        case .concise: return 1024
        case .balanced: return 2560
        case .detailed: return 4096
        }
    }

    public var effectiveTemperature: Double {
        macBookAirCoolMode ? 0.25 : 0.4
    }

    public var promptDirective: String {
        var rules: [String] = ["[PREFERENCIAS DE ESTILO Y EFICIENCIA DEL USUARIO]"]
        if plainCleanText {
            rules.append("- Escribe en texto normal y limpio. NO uses negritas (`**...**`) ni encabezados `#` innecesarios; usa párrafos claros o guiones simples `-` para ahorrar tokens.")
        }
        if includeSources {
            rules.append("- Si y SOLO SI en este turno recibiste resultados reales de `news_radar`, `web_search`, `web_fetch` o `knowledge_search`, incluye al final una línea breve `Fuentes:` citando literalmente los medios o archivos reales recibidos. PROHIBIDO inventar nombres de fuentes o estudios.")
        } else {
            rules.append("- No añadas sección de fuentes al final salvo que el usuario la pida.")
        }
        if macBookAirCoolMode || verbosity == .concise {
            rules.append("- MODO EFICIENCIA TÉRMICA: Sé muy directo, conciso y ve al grano sin introducciones ni despedidas largas; mantén tu razonamiento interno lo más breve posible.")
        } else if verbosity == .detailed {
            rules.append("- Desarrolla las explicaciones con profundidad y detalle completo.")
        }

        let trimmedSoul = agentSoul.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSoul.isEmpty {
            rules.append("\n[SOUL · IDENTIDAD Y LÍNEAS ROJAS DEL AGENTE]\n\(trimmedSoul)")
        }

        let activeSkills = skills.filter(\.isEnabled)
        if !activeSkills.isEmpty {
            let skillLines = activeSkills.map { "• [\($0.name)]: \($0.instructions)" }.joined(separator: "\n")
            rules.append("\n[SKILLS ACTIVAS]\n\(skillLines)")
        }
        return rules.joined(separator: "\n")
    }

    /// Strips markdown `**bold**` markers and `#` heading prefixes while keeping code blocks untouched.
    public static func cleanMarkdownEmphasis(_ text: String) -> String {
        text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"(?m)^#{1,6}\s+"#, with: "", options: .regularExpression)
    }

    private static let defaultsKey = "LocalMind.GenerationPreferences.v1"

    public static func load() -> GenerationPreferences {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(GenerationPreferences.self, from: data) else {
            return GenerationPreferences()
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
