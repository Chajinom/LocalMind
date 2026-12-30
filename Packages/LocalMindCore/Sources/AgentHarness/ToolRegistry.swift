import Foundation
import CoreDomain

public struct ToolDescriptor: Sendable {
    public let name: String
    public let description: String
    public let parametersJSON: String
    public let permissionTier: ToolPermissionTier

    public init(
        name: String,
        description: String,
        parametersJSON: String,
        permissionTier: ToolPermissionTier
    ) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
        self.permissionTier = permissionTier
    }

    public var definition: ToolDefinition {
        ToolDefinition(name: name, description: description, parametersJSON: parametersJSON)
    }
}

public protocol AgentTool: Sendable {
    var descriptor: ToolDescriptor { get }
    func summarize(arguments: [String: Any]) -> (summary: String, preview: String?)
    func execute(arguments: [String: Any]) async throws -> String
}

public struct ToolRegistry: Sendable {
    private var toolsByName: [String: any AgentTool] = [:]
    private var orderedNames: [String] = []

    public init(tools: [any AgentTool] = BuiltInTools.all()) {
        for tool in tools {
            register(tool)
        }
    }

    public mutating func register(_ tool: any AgentTool) {
        let name = tool.descriptor.name
        if toolsByName[name] == nil {
            orderedNames.append(name)
        }
        toolsByName[name] = tool
    }

    public func tool(named name: String) -> (any AgentTool)? {
        toolsByName[name]
    }

    public var definitions: [ToolDefinition] {
        orderedNames.compactMap { toolsByName[$0]?.descriptor.definition }
    }

    /// Context-preserving Tool Slimming: keeps Memory + RAG + Search + Read tools always available,
    /// and includes heavy mutation/shell tools only when the conversation involves files, code, paths, or commands.
    public func slimmedDefinitions(forUserText text: String, forceAll: Bool = false) -> [ToolDefinition] {
        if forceAll { return definitions }
        let lower = text.lowercased()
        let engineeringSignals = [
            "/", "~", ".swift", ".py", ".md", ".json", ".txt", ".pdf", ".html", ".css", ".js", ".mp4", ".mov",
            "archivo", "carpeta", "directorio", "código", "codigo", "script", "comando", "terminal", "bash", "shell",
            "edita", "crea", "escribe", "compila", "test", "git", "http://", "https://", "indexa",
            "file", "folder", "code", "run", "edit", "compara", "biblia", "capítulo", "capitulo",
            "misión", "mision", "lote", "libro", "paso a paso", "analiza", "limpia", "depura", "papelera", "borra", "trash",
            "web", "página", "pagina", "sitio", "portafolio", "portfolio", "video", "videos",
            "miniatura", "miniaturas", "imagen", "imágenes", "imagenes", "foto", "fotos",
            "javascript", "react", "vite", "npm", "node", "proyecto", "proyectos",
            "servidor", "server", "localhost", "instala", "instalar", "agregué", "agregue", "subí", "subi",
            "arregla", "repara", "diseño", "diseno", "fondo", "galería", "galeria", "preview", "vista previa",
            "abre ", "abrir ", "ventana", "clic", "click", "pantalla", "escritorio", "safari", "chrome",
            "finder", "calculadora", "textedit", "controla", "pulsa", "presiona", "mac_desktop"
        ]
        let needsEngineeringSuite = engineeringSignals.contains { lower.contains($0) }
        if needsEngineeringSuite {
            return definitions
        }
        let lightweightSet: Set<String> = [
            "memory_save", "memory_search", "memory_replace", "memory_delete", "memory_list_paths",
            "knowledge_search", "news_radar", "web_search", "web_fetch", "web_preview_inspect", "code_verify",
            "mail_inspect", "mail_search_messages", "mail_read_message", "mail_create_draft",
            "calendar_events", "calendar_create_event", "reminders_list", "reminders_create", "reminders_complete",
            "contacts_search", "notes_list", "notes_read", "notes_create", "shortcuts_list", "shortcuts_run",
            "swarm_classify_dataset", "artifact_create", "skill_list", "skill_forge", "skill_run",
            "workflow_list", "workflow_create", "workflow_run",
            "repo_map", "git_inspect",
            "fs_outline", "fs_list", "fs_read", "swarm_delegate", "delegate_to_bot", "ask_user"
        ]
        return orderedNames
            .filter { lightweightSet.contains($0) }
            .compactMap { toolsByName[$0]?.descriptor.definition }
    }

    /// Authoritative per-Bot tool filtering layered on top of context-preserving Tool Slimming.
    /// Ensures each teammate Bot only sees the tool groups granted to it, and only the Orchestrator sees `delegate_to_bot`.
    /// When `compactLocalCoding` is true (local 4B–14B coding models), trims non-coding bloat tools so TTFT drops ~3x and tool precision jumps.
    public func filteredDefinitions(
        forUserText text: String,
        persona: AgentPersona,
        hasTeammates: Bool,
        forceAll: Bool = false,
        compactLocalCoding: Bool = false
    ) -> [ToolDefinition] {
        if compactLocalCoding && persona.id == AgentPersona.constructorBotID {
            let leanCodingSet: Set<String> = [
                "repo_map", "fs_list", "fs_read", "fs_search", "fs_edit", "fs_write",
                "code_patch", "code_verify", "web_preview_inspect",
                "shell_exec", "git_inspect", "agent_plan", "ask_user"
            ]
            return orderedNames
                .filter { leanCodingSet.contains($0) }
                .compactMap { toolsByName[$0]?.descriptor.definition }
        }

        // When a specialist has explicit tool groups, skip generic slimming so all of its granted tools (e.g. `fs_edit`, `shell_exec` for Constructor) are immediately available on turn 0.
        let base: [ToolDefinition] = persona.allowedToolGroups.isEmpty
            ? slimmedDefinitions(forUserText: text, forceAll: forceAll)
            : definitions

        return base.filter { def in
            let name = def.function.name
            if name == "delegate_to_bot" {
                return persona.isOrchestrator && hasTeammates
            }
            return persona.allowsTool(named: name)
        }
    }
}
