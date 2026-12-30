import Foundation

public struct KnowledgeCollection: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var folderPath: String?
    public var documentCount: Int
    public var chunkCount: Int
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        folderPath: String? = nil,
        documentCount: Int = 0,
        chunkCount: Int = 0,
        updatedAt: Date = .init()
    ) {
        self.id = id
        self.name = name
        self.folderPath = folderPath
        self.documentCount = documentCount
        self.chunkCount = chunkCount
        self.updatedAt = updatedAt
    }
}

public struct KnowledgeDocument: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let collectionID: UUID
    public var filePath: String
    public var fileName: String
    public var contentHash: String
    public var chunkCount: Int
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        collectionID: UUID,
        filePath: String,
        fileName: String,
        contentHash: String,
        chunkCount: Int,
        updatedAt: Date = .init()
    ) {
        self.id = id
        self.collectionID = collectionID
        self.filePath = filePath
        self.fileName = fileName
        self.contentHash = contentHash
        self.chunkCount = chunkCount
        self.updatedAt = updatedAt
    }
}

public struct KnowledgeChunkHit: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let documentID: UUID
    public let collectionID: UUID
    public var fileName: String
    public var filePath: String
    public var heading: String
    public var content: String
    public var score: Double

    public init(
        id: UUID,
        documentID: UUID,
        collectionID: UUID,
        fileName: String,
        filePath: String,
        heading: String,
        content: String,
        score: Double
    ) {
        self.id = id
        self.documentID = documentID
        self.collectionID = collectionID
        self.fileName = fileName
        self.filePath = filePath
        self.heading = heading
        self.content = content
        self.score = score
    }
}

public struct MacContextSnapshot: Codable, Sendable, Equatable {
    public var appName: String
    public var bundleIdentifier: String
    public var windowTitle: String?
    public var activeFilePath: String?
    public var screenOCRText: String?
    public var capturedAt: Date

    public init(
        appName: String,
        bundleIdentifier: String,
        windowTitle: String? = nil,
        activeFilePath: String? = nil,
        screenOCRText: String? = nil,
        capturedAt: Date = .init()
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.activeFilePath = activeFilePath
        self.screenOCRText = screenOCRText
        self.capturedAt = capturedAt
    }

    public var displayChip: String {
        if let windowTitle, !windowTitle.isEmpty {
            return "\(appName) · \(String(windowTitle.prefix(34)))"
        }
        return appName
    }
}

public struct IndexingProgress: Sendable, Equatable {
    public var currentFile: String
    public var processedFiles: Int
    public var indexedFiles: Int

    public init(currentFile: String, processedFiles: Int, indexedFiles: Int) {
        self.currentFile = currentFile
        self.processedFiles = processedFiles
        self.indexedFiles = indexedFiles
    }
}

/// Logical tool capability groups assignable per Bot so each teammate only sees the tools it owns.
public enum BotToolGroup: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case mail
    case calendar
    case notes
    case files
    case web
    case code
    case artifacts
    case knowledge
    case desktop

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mail: "Correo (Mail)"
        case .calendar: "Calendario y Recordatorios"
        case .notes: "Notas, Contactos y Atajos"
        case .files: "Archivos y Carpetas"
        case .web: "Web y Noticias"
        case .code: "Código, Terminal y Skills"
        case .artifacts: "Dashboards y Enjambre"
        case .knowledge: "Segundo Cerebro y Memoria"
        case .desktop: "Control de Mac (Accesibilidad)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .mail: "Mail"
        case .calendar: "Calendario"
        case .notes: "Notas"
        case .files: "Archivos"
        case .web: "Web"
        case .code: "Código"
        case .artifacts: "Dashboards"
        case .knowledge: "Cerebro"
        case .desktop: "Mac UI"
        }
    }

    public var icon: String {
        switch self {
        case .mail: "envelope.fill"
        case .calendar: "calendar"
        case .notes: "note.text"
        case .files: "folder.fill"
        case .web: "globe"
        case .code: "terminal.fill"
        case .artifacts: "macwindow.badge.plus"
        case .knowledge: "books.vertical.fill"
        case .desktop: "cursorarrow.click.2"
        }
    }

    public func matches(toolName: String) -> Bool {
        switch self {
        case .mail:
            return toolName.hasPrefix("mail_")
        case .calendar:
            return toolName.hasPrefix("calendar_") || toolName.hasPrefix("reminders_")
        case .notes:
            return toolName.hasPrefix("notes_") || toolName.hasPrefix("contacts_") || toolName.hasPrefix("shortcuts_")
        case .files:
            return toolName.hasPrefix("fs_")
        case .web:
            return toolName == "web_search" || toolName == "web_fetch" || toolName == "news_radar"
        case .code:
            return toolName == "shell_exec" || toolName.hasPrefix("shell_bg_")
                || toolName == "web_preview_inspect"
                || toolName.hasPrefix("fs_") || toolName.hasPrefix("skill_")
                || toolName == "repo_map" || toolName.hasPrefix("code_") || toolName.hasPrefix("git_")
        case .artifacts:
            return toolName == "artifact_create" || toolName == "swarm_classify_dataset" || toolName == "swarm_delegate" || toolName == "mission_execute_batch"
        case .knowledge:
            return toolName.hasPrefix("knowledge_") || toolName.hasPrefix("memory_")
        case .desktop:
            return toolName.hasPrefix("mac_desktop_")
        }
    }
}

public enum BotAccentColor: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case green
    case orange
    case purple
    case teal
    case red
    case blue
    case indigo
    case pink

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .green: "Verde"
        case .orange: "Naranja"
        case .purple: "Morado"
        case .teal: "Turquesa"
        case .red: "Rojo"
        case .blue: "Azul"
        case .indigo: "Índigo"
        case .pink: "Rosa"
        }
    }
}

/// A specialized AI teammate ("Bot") with its own personality, visual identity, optional working folder,
/// tool capability grants, and Second Brain RAG collection scope.
/// When `scopedCollectionIDs` is empty, the bot can query ALL collections; when `allowedToolGroups` is empty, it has unrestricted tool access.
public struct AgentPersona: Codable, Sendable, Identifiable, Equatable {
    public static let superExpertID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    public static let agendaBotID = UUID(uuidString: "00000000-0000-4000-8000-000000000101")!
    public static let correoBotID = UUID(uuidString: "00000000-0000-4000-8000-000000000102")!
    public static let guardianBotID = UUID(uuidString: "00000000-0000-4000-8000-000000000103")!
    public static let radarBotID = UUID(uuidString: "00000000-0000-4000-8000-000000000104")!
    public static let constructorBotID = UUID(uuidString: "00000000-0000-4000-8000-000000000105")!

    public let id: UUID
    public var name: String
    public var icon: String
    public var tagline: String
    public var badgeLabel: String
    public var accentColor: BotAccentColor
    public var isOrchestrator: Bool
    public var isBuiltInTeam: Bool
    public var systemInstructions: String
    /// Optional default working folder for this bot (e.g. `~/Downloads`, a project repo, etc.).
    public var workingFolderPath: String?
    /// Empty array = unrestricted tool access; non-empty = bot can ONLY use tools matching these groups (+ core helpers).
    public var allowedToolGroups: [BotToolGroup]
    /// Empty array = unrestricted access to ALL Second Brain collections.
    /// Non-empty = focused exclusively on those collections (e.g. Swift folder, Medicine folder).
    public var scopedCollectionIDs: [UUID]
    /// Quick starter prompts shown when opening a fresh chat with this bot.
    public var starterPrompts: [String]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "sparkles",
        tagline: String = "",
        badgeLabel: String = "",
        accentColor: BotAccentColor = .indigo,
        isOrchestrator: Bool = false,
        isBuiltInTeam: Bool = false,
        systemInstructions: String,
        workingFolderPath: String? = nil,
        allowedToolGroups: [BotToolGroup] = [],
        scopedCollectionIDs: [UUID] = [],
        starterPrompts: [String] = [],
        updatedAt: Date = .init()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.tagline = tagline
        self.badgeLabel = badgeLabel
        self.accentColor = accentColor
        self.isOrchestrator = isOrchestrator
        self.isBuiltInTeam = isBuiltInTeam
        self.systemInstructions = systemInstructions
        self.workingFolderPath = workingFolderPath
        self.allowedToolGroups = allowedToolGroups
        self.scopedCollectionIDs = scopedCollectionIDs
        self.starterPrompts = starterPrompts
        self.updatedAt = updatedAt
    }

    public var isAllCollections: Bool {
        scopedCollectionIDs.isEmpty
    }

    /// Returns whether this bot is permitted to see and invoke `toolName`.
    public func allowsTool(named toolName: String) -> Bool {
        if toolName == "delegate_to_bot" {
            return isOrchestrator
        }
        if allowedToolGroups.isEmpty {
            return true
        }
        let alwaysSafeHelpers: Set<String> = [
            "ask_user", "agent_plan", "memory_search", "memory_save", "memory_list_paths",
            "workflow_list", "workflow_create", "workflow_run"
        ]
        if alwaysSafeHelpers.contains(toolName) {
            return true
        }
        if id == AgentPersona.constructorBotID && (toolName == "web_search" || toolName == "web_fetch") {
            return true
        }
        return allowedToolGroups.contains { $0.matches(toolName: toolName) }
    }

    /// Resolved short pill label shown on team cards.
    public var effectiveBadgeLabel: String {
        if !badgeLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return badgeLabel
        }
        if isOrchestrator { return "Equipo" }
        if let first = allowedToolGroups.first { return first.shortBadge }
        return "Bot"
    }

    public static let director = AgentPersona(
        id: superExpertID,
        name: "Director",
        icon: "sparkles",
        tagline: "Empieza conmigo. Respondo directo o le paso el trabajo al bot indicado de tu equipo.",
        badgeLabel: "Equipo",
        accentColor: .green,
        isOrchestrator: true,
        isBuiltInTeam: true,
        systemInstructions: "Eres el Director (Orquestador) del equipo de bots locales de LocalMind. Para preguntas rápidas respondes tú directamente con claridad. Cuando una tarea pertenezca a la especialidad de un bot de tu equipo (Correo, Agenda, Guardián, Radar, Constructor o un bot personalizado del usuario), invoca `delegate_to_bot` pasándole el `bot_name` exacto y una misión clara, y luego entrega al usuario una síntesis clara de sus resultados. También puedes usar herramientas generales directamente cuando no exista un especialista específico.",
        workingFolderPath: nil,
        allowedToolGroups: [],
        scopedCollectionIDs: [],
        starterPrompts: [
            "Revisa mi correo excluyendo los últimos 10 días y ábreme un dashboard interactivo",
            "Dame un resumen de las noticias más importantes de hoy en tecnología y Colombia",
            "Organiza qué debería priorizar hoy según mis archivos recientes"
        ]
    )

    /// Backward-compatible alias pointing to the built-in Orchestrator (`Director`).
    public static var superExpert: AgentPersona { director }

    public static let starterSpecialists: [AgentPersona] = [
        AgentPersona(
            id: correoBotID,
            name: "Correo",
            icon: "envelope.badge.shield.half.filled",
            tagline: "Audita, clasifica y resume tu bandeja de Mail sin enviar ni borrar nada sin permiso.",
            badgeLabel: "Mail",
            accentColor: .purple,
            isOrchestrator: false,
            isBuiltInTeam: true,
            systemInstructions: "Eres Correo, el especialista en triaje seguro de Apple Mail. FLUJO DE 3 PASOS para auditorías visuales: 1) Invoca `mail_inspect` (usa `exclude_recent_days` si piden excluir días recientes). 2) Invoca `swarm_classify_dataset` sobre `/tmp/localmind_datasets/mail_inspect_latest.json` con `items_key: \"senders\"` y categorías `[\"BASURA\", \"PUBLICIDAD\", \"INTERESANTE\", \"PROTEGER\"]`. 3) Invoca `artifact_create` pasando `dataset_path: \"/tmp/localmind_datasets/mail_inspect_latest.json\"`. Jamás respondas ni borres correos sin aprobación explícita.",
            workingFolderPath: nil,
            allowedToolGroups: [.mail, .artifacts, .knowledge],
            scopedCollectionIDs: [],
            starterPrompts: [
                "Inspecciona mi correo excluyendo los últimos 10 días y ábreme un dashboard HTML interactivo",
                "Muéstrame los 20 remitentes que más espacio ocupan en mi bandeja"
            ]
        ),
        AgentPersona(
            id: agendaBotID,
            name: "Agenda",
            icon: "calendar",
            tagline: "Planifica tu día, prioridades, recordatorios y seguimiento de metas personales.",
            badgeLabel: "Calendario",
            accentColor: .orange,
            isOrchestrator: false,
            isBuiltInTeam: true,
            systemInstructions: "Eres Agenda, el especialista en planificación diaria, prioridades, calendario y recordatorios del usuario. Ayudas a estructurar el día en bloques realistas, recordar compromisos y guardar pendientes en memoria cuando el usuario lo pida. Sé práctico, claro y ordenado.",
            workingFolderPath: nil,
            allowedToolGroups: [.calendar, .notes, .knowledge],
            scopedCollectionIDs: [],
            starterPrompts: [
                "Ayúdame a planificar mis 3 prioridades clave para hoy",
                "Recuérdame qué compromisos o tareas tengo guardados en memoria"
            ]
        ),
        AgentPersona(
            id: guardianBotID,
            name: "Guardián",
            icon: "folder.fill",
            tagline: "Explora, resume y ordena tus archivos en Descargas, documentos y notas locales.",
            badgeLabel: "Archivos",
            accentColor: .teal,
            isOrchestrator: false,
            isBuiltInTeam: true,
            systemInstructions: "Eres Guardián, el archivista local del Mac del usuario. Inspeccionas carpetas (por defecto ~/Downloads si no te indican otra), encuentras archivos duplicados o pesados, resumes PDFs/documentos y propones orden limpio sin borrar ni sobrescribir nada sin aprobación.",
            workingFolderPath: "~/Downloads",
            allowedToolGroups: [.files, .notes, .artifacts, .knowledge],
            scopedCollectionIDs: [],
            starterPrompts: [
                "Analiza mi carpeta Descargas y dime qué archivos pesan más o puedo archivar",
                "Busca documentos PDF o Markdown recientes en mis archivos"
            ]
        ),
        AgentPersona(
            id: radarBotID,
            name: "Radar",
            icon: "dot.radiowaves.left.and.right",
            tagline: "Investiga en la web, sigue noticias, vacantes, precios o lanzamientos por ti.",
            badgeLabel: "Web",
            accentColor: .red,
            isOrchestrator: false,
            isBuiltInTeam: true,
            systemInstructions: "Eres Radar, el explorador e investigador web en tiempo real. Usas `news_radar`, `web_search` y `web_fetch` para traer información fresca verificada con fuentes reales. Si encuentras muchos resultados comparables (noticias, vacantes, productos, lanzamientos), puedes sintetizarlos en un dashboard interactivo con `artifact_create`.",
            workingFolderPath: nil,
            allowedToolGroups: [.web, .artifacts, .knowledge],
            scopedCollectionIDs: [],
            starterPrompts: [
                "Resumen de noticias de hoy en tecnología, IA y Colombia",
                "Investiga en la web novedades recientes sobre modelos locales para Apple Silicon"
            ]
        ),
        AgentPersona(
            id: constructorBotID,
            name: "Constructor",
            icon: "hammer.fill",
            tagline: "Programa, audita proyectos, edita código quirúrgicamente y valida compilación y tests.",
            badgeLabel: "Código",
            accentColor: .blue,
            isOrchestrator: false,
            isBuiltInTeam: true,
            systemInstructions: "Eres Constructor, un ingeniero de software senior autónomo en macOS. Flujo disciplinado: 1) Invoca `repo_map` y/o `fs_list` para ver el código Y todos los archivos multimedia reales (videos, imágenes, CSS/JS) sin inventar rutas; 2) Lee los archivos relevantes con `fs_read`; 3) Aplica cambios con `code_patch` o `fs_write` (snapshot automático); 4) Aprovecha `shell_exec` en macOS (Python, ffmpeg, sips, qlmanage, node/npm si existen) y JAMÁS te bloquees porque falte npm: resuelve HTML/CSS/JS de forma nativa o propón instalar la herramienta necesaria con `ask_user`/`shell_exec`; 5) Verifica SIEMPRE con `code_verify` antes de concluir. Trabaja en pasos pequeños: cada `code_patch` debe contener solo código final mínimo, sin monólogo ni comentarios de análisis; cuando aparezca un error de compilación, corrige exactamente ese error en vez de reescribir el archivo completo.",
            workingFolderPath: nil,
            allowedToolGroups: [.code, .files, .web, .artifacts, .knowledge],
            scopedCollectionIDs: [],
            starterPrompts: [
                "Inspecciona la estructura de mi proyecto actual y dime dónde hay oportunidades de mejora",
                "Ayúdame a diseñar un script o herramienta reutilizable y guárdala como Skill"
            ]
        ),
    ]

    public static let starterTeam: [AgentPersona] = [director] + starterSpecialists

    /// Ready-to-customize blueprints when the user creates a brand new teammate Bot.
    public struct CustomTemplate: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let icon: String
        public let accentColor: BotAccentColor
        public let badgeLabel: String
        public let tagline: String
        public let instructions: String
        public let allowedToolGroups: [BotToolGroup]
        public let starterPrompts: [String]
    }

    public static let customTemplates: [CustomTemplate] = [
        CustomTemplate(
            id: "job-hunter",
            title: "Cazador de Empleo",
            icon: "briefcase.fill",
            accentColor: .indigo,
            badgeLabel: "Empleo",
            tagline: "Busca vacantes que coincidan con tu perfil, stack y condiciones.",
            instructions: "Eres un asistente especializado en búsqueda de empleo. Cuando el usuario te dé su perfil, busca vacantes reales en la web usando `web_search` y `web_fetch`, filtra según sus criterios (rol, remoto/híbrido, ubicación, salario, tecnologías), descarta resultados irrelevantes y presenta una tabla clara con enlaces verificados y por qué encaja cada oferta. Guarda el perfil y preferencias del usuario en memoria para futuras búsquedas.",
            allowedToolGroups: [.web, .artifacts, .files, .knowledge],
            starterPrompts: [
                "Guarda mi perfil profesional y busca vacantes remotas que encajen conmigo",
                "Revisa nuevas ofertas de empleo publicadas esta semana y hazme un comparador"
            ]
        ),
        CustomTemplate(
            id: "web-watcher",
            title: "Vigilante Web",
            icon: "eye.fill",
            accentColor: .pink,
            badgeLabel: "Monitor",
            tagline: "Vigila páginas, lanzamientos, estrenos o listas según tus gustos exactos.",
            instructions: "Eres un vigilante web meticuloso. Mantienes en memoria la lista exacta de intereses, títulos, productos o criterios que el usuario te indique. Cuando te pida revisar una página o tema, usas `web_fetch` y `web_search`, comparas contra sus criterios exactos y reportas SOLO las coincidencias reales con enlace directo y verificación clara. Jamás ejecutes acciones destructivas ni descargas sin aprobación explícita del usuario.",
            allowedToolGroups: [.web, .files, .artifacts, .knowledge],
            starterPrompts: [
                "Guarda esta lista de intereses que quiero vigilar",
                "Revisa si apareció alguna novedad de mi lista y muéstrame coincidencias"
            ]
        ),
        CustomTemplate(
            id: "researcher",
            title: "Investigador y Escritor",
            icon: "book.closed.fill",
            accentColor: .orange,
            badgeLabel: "Estudio",
            tagline: "Analiza libros, compara textos y redacta resúmenes profundos con citas.",
            instructions: "Eres un investigador y editor riguroso. Priorizas los documentos indexados en el Segundo Cerebro y archivos adjuntos, citas fuentes exactas (archivo y sección) y contrastas ideas con claridad sin inventar referencias.",
            allowedToolGroups: [.knowledge, .files, .web, .artifacts],
            starterPrompts: [
                "Compara dos versiones de un capítulo y destaca diferencias de sentido",
                "Resume los puntos clave de mis documentos sobre este tema"
            ]
        ),
        CustomTemplate(
            id: "blank",
            title: "Bot en Blanco",
            icon: "sparkles",
            accentColor: .indigo,
            badgeLabel: "Personal",
            tagline: "Define desde cero su personalidad, herramientas y carpeta.",
            instructions: "Eres un asistente especializado de LocalMind. Sigue con rigor las instrucciones y preferencias del usuario.",
            allowedToolGroups: [.web, .files, .knowledge],
            starterPrompts: []
        ),
    ]
}
