import Foundation
import CoreDomain
import InferenceEngine
import MemorySystem
import PersistenceStore

/// Events emitted by the AgentHarness during a multi-step ReAct turn.
public enum AgentTurnEvent: Sendable, Equatable {
    case thinkingDelta(String)
    case contentDelta(String)
    case replaceContent(String)
    case stepAdded(AgentToolStep)
    case stepUpdated(AgentToolStep)
    case toolMessageAppended(ChatMessage)
    case assistantToolCallsRecorded([ToolCallRequest])
    case memoryUpdated
    case finished(usage: GenerationUsage?)
}

/// Security policy for Code Workshop "Autopilot" mode: auto-approves file edits inside the active workspace
/// and non-destructive shell commands while keeping hard guards against system/destructive operations.
public enum WorkspaceAutopilotPolicy {
    private static let workspaceFileTools: Set<String> = [
        "fs_write", "fs_edit", "code_patch"
    ]

    private static let blockedShellPatterns: [String] = [
        #"(^|\s|;|&&|\|\|)sudo(\s|$)"#,
        #"rm\s+-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*\s+(/|~|\$HOME|\.\.|/\*|\.(\s|$|/|;)|\*)"#,
        #"rm\s+-[a-zA-Z]*f[a-zA-Z]*r[a-zA-Z]*\s+(/|~|\$HOME|\.\.|/\*|\.(\s|$|/|;)|\*)"#,
        #"\b(mkfs|shutdown|reboot|halt|poweroff)\b"#,
        #"\bdd\s+if="#,
        #"diskutil\s+erase"#,
        #"chmod\s+-R\s+777\s+/"#,
        #"git\s+push\s+.*(--force|\s-f(\s|$))"#,
        #"\|\s*(ba|z|da)?sh(\s|$)"#,
        #":\(\)\s*\{"#,
        #"(~|\$HOME)/(\.ssh|\.aws|\.gnupg|\.kube|\.zshrc|\.bashrc)"#,
        #"(^|\s)(/etc/|/System/)"#,
        #"security\s+find-(generic|internet)-password"#,
        #"\bbrew\s+(install|uninstall|upgrade|reinstall)\b"#,
        #"\b(npm|pnpm)\s+(i|install|add)\b[^;&|]*\s(-g(\s|$)|--global)"#,
        #"\byarn\s+global\b"#,
        #"\b(pip|pip3|cargo|gem|mas)\s+install\b"#,
        #"\b(softwareupdate|xcode-select\s+--install)\b"#
    ]

    public static func shouldAutoApprove(
        toolName: String,
        arguments: [String: Any],
        workspacePath: String?
    ) -> Bool {
        guard let workspacePath = workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !workspacePath.isEmpty else {
            return false
        }
        let rootPath = URL(fileURLWithPath: BuiltInTools.expandPath(workspacePath))
            .standardizedFileURL.path

        if workspaceFileTools.contains(toolName) {
            guard let rawPath = arguments["path"] as? String, !rawPath.isEmpty else {
                return false
            }
            return isInsideWorkspace(rawPath, rootPath: rootPath)
        }

        if toolName == "shell_exec" || toolName == "shell_bg_start" {
            guard let command = arguments["command"] as? String else { return false }
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            if let workdir = arguments["workdir"] as? String,
               !workdir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !isInsideWorkspace(workdir, rootPath: rootPath) {
                return false
            }
            for pattern in blockedShellPatterns {
                if trimmed.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    return false
                }
            }
            return true
        }

        return false
    }

    /// Injects the active project folder as default `workdir` for shell tools and resolves relative file/preview
    /// paths against the active workspace so Constructor never lands in `~` by accident.
    public static func applyDefaultWorkspaceArguments(
        toolName: String,
        arguments: [String: Any],
        workspacePath: String?
    ) -> [String: Any] {
        guard let workspacePath = workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !workspacePath.isEmpty else {
            return arguments
        }
        let rootPath = URL(fileURLWithPath: BuiltInTools.expandPath(workspacePath))
            .standardizedFileURL.path
        var out = arguments

        if toolName == "shell_exec" || toolName == "shell_bg_start" {
            let currentWorkdir = (out["workdir"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if currentWorkdir.isEmpty {
                out["workdir"] = rootPath
            } else if !currentWorkdir.hasPrefix("/") && !currentWorkdir.hasPrefix("~") {
                out["workdir"] = URL(fileURLWithPath: rootPath).appendingPathComponent(currentWorkdir).standardizedFileURL.path
            }
            return out
        }

        if toolName == "web_preview_inspect" {
            if let rawTarget = (out["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawTarget.isEmpty,
               !rawTarget.lowercased().hasPrefix("http://"),
               !rawTarget.lowercased().hasPrefix("https://"),
               !rawTarget.hasPrefix("/"),
               !rawTarget.hasPrefix("~") {
                out["target"] = URL(fileURLWithPath: rootPath).appendingPathComponent(rawTarget).standardizedFileURL.path
            }
            return out
        }

        if toolName == "fs_search" {
            let rawDir = (out["directory"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if rawDir.isEmpty || rawDir == "." {
                out["directory"] = rootPath
            } else if !rawDir.hasPrefix("/") && !rawDir.hasPrefix("~") {
                out["directory"] = URL(fileURLWithPath: rootPath).appendingPathComponent(rawDir).standardizedFileURL.path
            }
            return out
        }

        let pathTools: Set<String> = [
            "fs_read", "fs_write", "fs_edit", "fs_list", "fs_outline",
            "code_patch", "code_verify", "repo_map", "git_inspect"
        ]
        if pathTools.contains(toolName) {
            let rawPath = (out["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if rawPath.isEmpty && (toolName == "repo_map" || toolName == "code_verify" || toolName == "fs_list" || toolName == "git_inspect") {
                out["path"] = rootPath
            } else if !rawPath.isEmpty && !rawPath.hasPrefix("/") && !rawPath.hasPrefix("~") {
                out["path"] = URL(fileURLWithPath: rootPath).appendingPathComponent(rawPath).standardizedFileURL.path
            }
        }
        return out
    }

    public static func isInsideWorkspace(_ rawPath: String, rootPath: String) -> Bool {
        let expanded = BuiltInTools.expandPath(rawPath)
        let candidateURL: URL
        if expanded.hasPrefix("/") {
            candidateURL = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            candidateURL = URL(fileURLWithPath: rootPath)
                .appendingPathComponent(expanded)
                .standardizedFileURL
        }
        let candidate = candidateURL.path
        return candidate == rootPath || candidate.hasPrefix(rootPath + "/")
    }
}

/// Coordinates user approvals (Red-tier tools) and answers (`ask_user`) across actor boundaries.
public actor InteractionBroker {
    private var approvalContinuations: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var questionContinuations: [UUID: CheckedContinuation<String, Never>] = [:]

    public init() {}

    public func waitForApproval(stepID: UUID) async -> Bool {
        await withCheckedContinuation { continuation in
            approvalContinuations[stepID] = continuation
        }
    }

    public func resolveApproval(stepID: UUID, approved: Bool) {
        guard let continuation = approvalContinuations.removeValue(forKey: stepID) else { return }
        continuation.resume(returning: approved)
    }

    public func waitForUserAnswer(stepID: UUID) async -> String {
        await withCheckedContinuation { continuation in
            questionContinuations[stepID] = continuation
        }
    }

    public func resolveUserAnswer(stepID: UUID, answer: String) {
        guard let continuation = questionContinuations.removeValue(forKey: stepID) else { return }
        continuation.resume(returning: answer)
    }

    public func cancelAll() {
        for (_, cont) in approvalContinuations { cont.resume(returning: false) }
        for (_, cont) in questionContinuations { cont.resume(returning: "Cancelado por el usuario.") }
        approvalContinuations.removeAll()
        questionContinuations.removeAll()
    }
}

/// Bounded Plan -> Act -> Observe agent harness tailored for local models,
/// integrated with LocalMind's 3-Tier Living Memory.
public actor AgentLoopActor {

    private let engine: any LLMEngine
    public private(set) var registry: ToolRegistry
    public let broker: InteractionBroker
    public let memoryCoordinator: MemoryCoordinator?
    public let knowledgeRepository: KnowledgeRepository?
    public let workflowRepository: WorkflowRepository?
    public let maxIterations: Int

    public static func temporalAwarenessBlock(now: Date = .init(), timeZone: TimeZone = .current) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "es_ES")
        fmt.timeZone = timeZone
        // Intentionally date-only (no HH:mm) so the system prompt prefix stays 100% identical across minutes,
        // enabling instant KV Cache reuse (`cache_prompt: true`) in llama-server!
        fmt.dateFormat = "EEEE, d 'de' MMMM 'de' yyyy"
        let yearFmt = DateFormatter()
        yearFmt.timeZone = timeZone
        yearFmt.dateFormat = "yyyy"
        let stamp = fmt.string(from: now)
        let year = yearFmt.string(from: now)
        return """
        [CONCIENCIA TEMPORAL DEL SISTEMA]
        Fecha actual real en el Mac del usuario: \(stamp) (Año actual: \(year) · Zona horaria: \(timeZone.identifier)).
        Tu fecha de entrenamiento es anterior; usa SIEMPRE \(year) como el presente al buscar en la web o interpretar fechas relativas ("hoy", "ayer", "este año").
        """
    }

    public static let defaultSystemPrompt = """
    Eres LocalMind, un agente personal autónomo tipo Jarvis que corre 100% en el Mac del usuario.
    Tienes memoria viva persistente entre conversaciones, Segundo Cerebro RAG y herramientas reales.
    Reglas críticas de veracidad, exploración profunda, memoria y misiones largas:
    - PROHIBIDO ALUCINAR ACTUALIDAD O FUENTES: No tienes conocimiento interno de lo ocurrido hoy, esta semana o en 2026. Siempre que el usuario pida noticias, situación actual, qué está pasando hoy, precios, clima o eventos recientes, DEBES invocar primero `news_radar` (ideal para cubrir 1-4 temas de noticias multi-fuente en ~1000 tokens sin basura HTML) o `web_search` OBLIGATORIAMENTE antes de responder. Si luego profundizas con `web_fetch`, pasa `focus` con las palabras clave exactas y limita a 1-2 artículos puntuales. Si no hay internet, dilo con total honestidad sin inventar datos.
    - EXPLORACIÓN PROFUNDA DE CARPETAS Y LIBROS (.md / código): Cuando el usuario te pida analizar una carpeta o archivos largos (como libros `.md`), NUNCA te quedes en la superficie leyendo solo las primeras líneas ni uses el Segundo Cerebro si te dieron archivos concretos en disco. Invoca primero `fs_outline` sobre la carpeta o sobre cada archivo `.md` para ver el árbol completo y la línea exacta de cada capítulo/sección, y luego usa `fs_read` con `start_line` para inspeccionar las secciones clave a fondo.
    - SEGUNDO CEREBRO BAJO DEMANDA: Invoca `knowledge_search` solo cuando el usuario pregunte por su biblioteca indexada o tengas un Especialista activo; si el usuario te señala archivos/carpetas en disco, lee esos archivos directamente con `fs_outline` y `fs_read`.
    - NO DISPARAR HERRAMIENTAS EN VANO: Si la pregunta es conceptual, de opinión, retórica, creativa o de conocimiento general que ya dominas (explicaciones, consejos, redacción, historia, matemáticas, programación teórica), respóndela DIRECTAMENTE sin invocar ninguna herramienta. Las herramientas existen solo para datos actuales, archivos del disco, memoria o acciones reales — no para conversar.
    - MEMORIA vs ARCHIVOS (no confundir): `memory_save` es SOLO para hechos sobre el usuario — su nombre, preferencias, proyectos, decisiones, relaciones ("me gusta...", "recuerda que yo...", "mi editor favorito es..."). Si el usuario pide anotar, guardar o escribir contenido EN un archivo o ruta concreta (ej. "anota esto en lista.txt", "créame un archivo con..."), la herramienta correcta es `fs_write`, NUNCA `memory_save` — el contenido de archivos no es memoria biográfica.
    - Cuando el usuario comparta datos personales, su nombre, en qué proyecto anda, decisiones técnicas o preferencias ("me gusta...", "recuerda...", "estoy construyendo..."), invoca `memory_save` para recordarlo en futuras conversaciones.
    - Si el usuario corrige un dato previo o cambia de enfoque, usa `memory_save` o `memory_replace` para actualizar tu memoria sin contradecirte.
    - EQUIPOS DE AGENTES EN PARALELO (`swarm_delegate`): Cuando el usuario pida varios agentes trabajando a la vez, perspectivas múltiples (ej. escribir una canción con letrista + músico + crítico, auditar varios proyectos, investigar + evaluar + proponer ideas) o tengas activo un modo de equipo, invoca `swarm_delegate` asignando roles claros y tareas independientes; luego sintetiza e integra sus hallazgos como Director.
    - Para trabajos masivos secuenciales en disco (ej. comparar dos libros o Biblias capítulo por capítulo sin llenar tu contexto), usa primero `fs_outline` para ubicar los capítulos y luego invoca `mission_execute_batch` dividiendo el trabajo en unidades atómicas y guardando el resultado en un archivo Markdown.
    - Entrega respuestas claras, directas y en el mismo idioma del usuario.
    """

    public init(
        engine: any LLMEngine,
        registry: ToolRegistry = ToolRegistry(),
        broker: InteractionBroker = InteractionBroker(),
        memoryCoordinator: MemoryCoordinator? = nil,
        knowledgeRepository: KnowledgeRepository? = nil,
        workflowRepository: WorkflowRepository? = nil,
        maxIterations: Int = 16
    ) {
        self.engine = engine
        var mutableRegistry = registry
        if let memoryCoordinator {
            for tool in MemoryTools.all(coordinator: memoryCoordinator) {
                mutableRegistry.register(tool)
            }
        }
        if let knowledgeRepository {
            for tool in KnowledgeTools.all(repository: knowledgeRepository) {
                mutableRegistry.register(tool)
            }
        }
        if let workflowRepository {
            for tool in WorkflowTools.all(repository: workflowRepository, engine: engine) {
                mutableRegistry.register(tool)
            }
        }
        self.registry = mutableRegistry
        self.broker = broker
        self.memoryCoordinator = memoryCoordinator
        self.knowledgeRepository = knowledgeRepository
        self.workflowRepository = workflowRepository
        self.maxIterations = maxIterations
    }

    nonisolated public func runTurn(
        history: [ChatMessage],
        conversationID: UUID? = nil,
        toolsEnabled: Bool = true,
        persona: AgentPersona = .superExpert,
        availableBots: [AgentPersona] = [],
        preferences: GenerationPreferences = GenerationPreferences(),
        activeModelContextLength: Int = 128_000,
        isCloudModel: Bool = false,
        autoApproveWorkspacePath: String? = nil,
        defaultWorkspacePath: String? = nil,
        activeSkillSlugs: [String] = []
    ) -> AsyncThrowingStream<AgentTurnEvent, Error> {
        let engine = self.engine
        let broker = self.broker
        let memoryCoordinator = self.memoryCoordinator
        let knowledgeRepository = self.knowledgeRepository
        let baseMaxIterations = self.maxIterations

        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                var registry = await self.registry
                let scopedIDs = persona.scopedCollectionIDs.isEmpty ? nil : persona.scopedCollectionIDs
                if let knowledgeRepository {
                    for tool in KnowledgeTools.all(repository: knowledgeRepository, scopedCollectionIDs: scopedIDs) {
                        registry.register(tool)
                    }
                }
                let latestUserText = history.last(where: { $0.role == .user })?.content ?? ""

                let lowerUser = latestUserText.lowercased()
                let isExplicitCurrentEventsQuery = [
                    "noticias", "noticia", "situación en", "situacion en", "qué pasó hoy", "que paso hoy",
                    "última hora", "ultima hora", "actualidad", "hoy en ", "resumen de hoy", "pasa hoy"
                ].contains { lowerUser.contains($0) }

                // Auto-Recall from Second Brain RAG ONLY when the user explicitly selected a dedicated Specialist (`scopedIDs != nil`).
                // In Super-Expert (general mode), Second Brain remains an on-demand tool (`knowledge_search`) so file/folder tasks never get hijacked!
                var ragContextBlock = ""
                if let knowledgeRepository, let scopedIDs, !latestUserText.isEmpty {
                    let ragHits = (try? await knowledgeRepository.search(
                        query: latestUserText,
                        collectionIDs: scopedIDs,
                        limit: 5
                    )) ?? []
                    if !ragHits.isEmpty {
                        let ragStep = AgentToolStep(
                            toolCallID: "auto_rag",
                            toolName: "knowledge_recall",
                            argumentsJSON: "{}",
                            permissionTier: .greenAuto,
                            status: .completed,
                            summary: "\(ragHits.count) fragmentos de \(persona.name)",
                            output: ragHits.map { "• [\($0.fileName) · \($0.heading)]\n\($0.content)" }.joined(separator: "\n\n"),
                            durationMs: 3
                        )
                        continuation.yield(.stepAdded(ragStep))

                        let formattedChunks = ragHits.enumerated().map { idx, hit in
                            "[\(idx + 1)] Libro/Archivo: \(hit.fileName) · Sección: \(hit.heading)\n\(hit.content)"
                        }.joined(separator: "\n\n")
                        ragContextBlock = """
                        [CONOCIMIENTO DOCUMENTAL DEL ESPECIALISTA (\(persona.name))]
                        Usa estos fragmentos verificados de tu especialidad como fuente prioritaria y cita el archivo/página correspondiente:
                        \(formattedChunks)
                        """
                    }
                }

                let teammates = availableBots.filter { $0.id != persona.id && !$0.isOrchestrator }
                let resolvedWorkspacePath = autoApproveWorkspacePath ?? persona.workingFolderPath ?? defaultWorkspacePath
                let buildMacEnvironmentBlock: () -> String = {
                    let cliRadar = BuiltInTools.detectAvailableCLITools()
                    let installedList = cliRadar.installed.isEmpty ? "(ninguno)" : cliRadar.installed.joined(separator: ", ")
                    let missingList = cliRadar.missing.isEmpty ? "(ninguno)" : cliRadar.missing.joined(separator: ", ")
                    let activeDirLine = (resolvedWorkspacePath?.isEmpty == false)
                        ? "• Carpeta activa del proyecto (workdir automático): \(BuiltInTools.expandPath(resolvedWorkspacePath!))"
                        : "• Sin carpeta fija; pide o inspecciona la ruta indicada por el usuario."
                    return """
                    [ENTORNO REAL DE ESTA MAC]
                    \(activeDirLine)
                    • Herramientas CLI disponibles en PATH: \(installedList)
                    • No instaladas actualmente: \(missingList)

                    [PROTOCOLO DE INGENIERÍA AUTÓNOMA EN MACOS (NIVEL DEVIN)]
                    1. INSPECCIONA LA REALIDAD DEL DISCO: Antes de editar HTML/CSS/JS, usa `repo_map` y `fs_list` para ver el código Y los nombres EXACTOS de videos (`.mp4`, `.mov`, `.webm`), imágenes, hojas Excel (`.xlsx`) y documentos (`.docx`/`.pdf`). `fs_read` lee nativamente `.xlsx` (con hojas e hipervínculos), `.docx`, `.pptx`, `.pdf` e imágenes; si algún formato especial fallara, extráelo tú mismo con `shell_exec` (Python/macOS) y JAMÁS le pidas al usuario copiar y pegar datos que ya están en un archivo de su disco.
                    2. NUNCA TE RINDAS POR FALTA DE `npm` O LIBRERÍAS: Tienes `shell_exec`, servidores en segundo plano (`shell_bg_start` / `shell_bg_output` / `shell_bg_stop`) y `web_search`/`web_fetch` para consultar documentación real.
                       - Para tareas web/multimedia (miniaturas de video, posters, lightbox con fondo oscuro difuminado `backdrop-filter: blur(...)`, galerías interactivas), resuélvelo de forma nativa autocontenida (HTML5 `<video preload="metadata">` + `<canvas>`, CSS moderno, JS vanilla, o `ffmpeg`/`qlmanage`/`sips` si están disponibles) sin exigir `npm`.
                       - Si una herramienta realmente falta y hace falta instalarla (`brew install ffmpeg`, `node`, etc.), propón instalarla directamente con `shell_exec` (pedirá confirmación rápida de 1 clic al usuario) o `ask_user` — jamás abandones la tarea.
                    3. VERIFICA MECÁNICA Y VISUALMENTE: Tras editar código web, corre `code_verify` (valida rutas locales y sintaxis JS) y luego `web_preview_inspect(target)` para VER la captura renderizada en WebKit + errores de consola + estado de `<video>`/`<img>` y auto-corregir cualquier fallo antes de entregar.
                    4. CONTROL DE APPS EN MACOS (`mac_desktop_observe` + `mac_desktop_act`): Cuando el usuario te pida abrir o manejar otra aplicación de su Mac (Safari, Notas, Calculadora, Finder, etc.), observa primero su árbol de Accesibilidad con `mac_desktop_observe` (sin capturas pesadas) y actúa sobre sus elementos `@eN` con `mac_desktop_act` (siempre pide confirmación explícita, nunca toca contraseñas y se detiene con `Esc`).
                    5. PARCHES MÍNIMOS TRAS DIAGNÓSTICO: Cuando `code_verify` señale un error concreto de compilador/test, corrige SOLO las líneas implicadas con el bloque `code_patch` más pequeño posible (o `fs_edit` de una línea). No reescribas funciones enteras ni repitas código que ya está bien; cada token cuenta en modelos locales.
                    """
                }

                let personaBlock: String
                if persona.isOrchestrator {
                    let envBlock = toolsEnabled ? "\n\n" + buildMacEnvironmentBlock() : ""
                    if teammates.isEmpty {
                        personaBlock = toolsEnabled ? buildMacEnvironmentBlock() : ""
                    } else {
                        let roster = teammates.map { bot -> String in
                            let folderNote = (bot.workingFolderPath?.isEmpty == false) ? " · carpeta: \(bot.workingFolderPath!)" : ""
                            let desc = bot.tagline.isEmpty ? String(bot.systemInstructions.prefix(110)) : bot.tagline
                            return "- \(bot.name) [\(bot.effectiveBadgeLabel)]\(folderNote): \(desc)"
                        }.joined(separator: "\n")
                        personaBlock = """
                        [DIRECTOR / ORQUESTADOR DE TU EQUIPO DE BOTS]
                        \(persona.systemInstructions)

                        TU EQUIPO DISPONIBLE (puedes delegarles usando `delegate_to_bot(bot_name, task)`):
                        \(roster)\(envBlock)
                        """
                    }
                } else {
                    let folderLine: String
                    if let folder = persona.workingFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty {
                        folderLine = "\nCARPETA DE TRABAJO POR DEFECTO DE ESTE BOT: \(BuiltInTools.expandPath(folder))"
                    } else {
                        folderLine = ""
                    }
                    let codingAutonomyBlock: String
                    if persona.id == AgentPersona.constructorBotID || persona.allowedToolGroups.contains(.code) {
                        codingAutonomyBlock = "\n\n" + buildMacEnvironmentBlock()
                    } else {
                        codingAutonomyBlock = ""
                    }
                    personaBlock = "[BOT ESPECIALISTA ACTIVO: \(persona.name) (\(persona.effectiveBadgeLabel))]\n\(persona.systemInstructions)\(folderLine)\(codingAutonomyBlock)"
                }
                let timeBlock = Self.temporalAwarenessBlock()
                let styleBlock = preferences.promptDirective
                let skillStore = ForgedSkillStore()
                let skillCatalogBlock = skillStore.catalogPromptBlock()
                let activeSkillsBlock = skillStore.activeSkillsPromptBlock(slugs: activeSkillSlugs)
                let projectInstructionsBlock = Self.loadProjectInstructionsBlock(workspacePath: resolvedWorkspacePath)
                let knowledgeHint = knowledgeRepository != nil
                    ? "[SEGUNDO CEREBRO] Puedes invocar `knowledge_search` para profundizar en los libros/documentos indexados y citar archivo/página."
                    : ""

                var workingHistory: [ChatMessage]
                if let memoryCoordinator {
                    let assembled = try await memoryCoordinator.assembleContext(
                        conversationID: conversationID,
                        history: history
                    )
                    if !assembled.recalledMemories.isEmpty {
                        let recallStep = AgentToolStep(
                            toolCallID: "auto_recall",
                            toolName: "memory_recall",
                            argumentsJSON: "{}",
                            permissionTier: .greenAuto,
                            status: .completed,
                            summary: "\(assembled.recalledMemories.count) recuerdos activados",
                            output: assembled.recalledMemories
                                .map { "• [\($0.path)] \($0.title): \($0.content)" }
                                .joined(separator: "\n"),
                            durationMs: 2
                        )
                        continuation.yield(.stepAdded(recallStep))
                    }
                    let extraBlocks = [timeBlock, styleBlock, projectInstructionsBlock, activeSkillsBlock, skillCatalogBlock, personaBlock, assembled.systemContextBlock, ragContextBlock, knowledgeHint]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                    let sysPrompt = Self.defaultSystemPrompt + "\n\n" + extraBlocks
                    workingHistory = [ChatMessage(role: .system, content: sysPrompt)] + assembled.compactedHistory
                } else {
                    workingHistory = Self.ensureSystemPrompt(in: history)
                    if let firstIndex = workingHistory.firstIndex(where: { $0.role == .system }) {
                        let extraBlocks = [timeBlock, styleBlock, projectInstructionsBlock, activeSkillsBlock, skillCatalogBlock, personaBlock, ragContextBlock, knowledgeHint]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n\n")
                        workingHistory[firstIndex].content += "\n\n" + extraBlocks
                    }
                }

                // Enrich user messages in workingHistory that carry document/folder attachments (Zero-Copy digest, UI stays clean)
                for idx in workingHistory.indices where workingHistory[idx].role == .user && !workingHistory[idx].attachments.isEmpty {
                    let isLatestUser = idx == workingHistory.lastIndex(where: { $0.role == .user })
                    let digests: [String] = workingHistory[idx].attachments.map { att in
                        if isLatestUser {
                            return BuiltInTools.buildAttachmentContextDigest(for: att)
                        } else {
                            let loc = att.filePath.map { " (\($0))" } ?? ""
                            return "[Adjunto previo: \(att.displayName)\(loc)]"
                        }
                    }
                    workingHistory[idx].content = (digests + [workingHistory[idx].content])
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                }

                var seenToolSignatures: Set<String> = []
                var harnessGuard = HarnessSessionGuard()
                var didCallMemoryMutationTool = false
                var hasPendingPreToolDraft = false
                var contextTrimAttempts = 0
                var emptyResponseRetries = 0
                var forceSynthesisWithoutTools = false
                var visionUnsupportedInSession = false
                var autoVerifiedEditMarker: Int?
                var freshestToolStartIndex = workingHistory.count
                var effectiveMaxIterations = (isCloudModel && toolsEnabled)
                    ? max(baseMaxIterations, 28)
                    : baseMaxIterations
                var lastUsage: GenerationUsage?
                var latestTurnPromptTokens = 0
                var executedToolSummaries: [String] = []

                do {
                    var iteration = 0
                    while iteration < effectiveMaxIterations {
                        defer { iteration += 1 }
                        if Task.isCancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }

                        let isLargeCloudContext = isCloudModel && activeModelContextLength >= 256_000
                        // `activeModelContextLength` is measured in tokens, while history pressure here is measured
                        // in characters. Using a fixed 72K-char relay horizon compacted a 65K-token local session at
                        // barely ~25–35% of its real window, destroying KV locality and wasting a minute per relay.
                        // Two chars/token is a conservative engineering proxy (~50% utilization before compacting).
                        let localContextCharCeiling = max(24_000, min(140_000, activeModelContextLength * 2))
                        let foldSoftMaxChars = isLargeCloudContext ? 180_000 : localContextCharCeiling
                        let relayCharHorizon = isLargeCloudContext ? 150_000 : localContextCharCeiling
                        let relayMessageHorizon = isLargeCloudContext ? 42 : 26
                        let relayMinTotalChars = isLargeCloudContext ? 68_000 : max(12_000, localContextCharCeiling / 3)

                        // Measured local prompt pressure (not characters) is the only trustworthy signal once
                        // llama-server has reported usage. Code/tool JSON has highly variable chars/token; folding
                        // old messages too early invalidates the prefix KV cache and causes multi-minute re-prefills.
                        let localRelayTokenThreshold = Int(Double(max(8_192, activeModelContextLength)) * 0.60)
                        let hasMeasuredLocalContext = !isCloudModel && latestTurnPromptTokens > 0
                        let deferLocalFoldingForKV = hasMeasuredLocalContext && latestTurnPromptTokens < localRelayTokenThreshold

                        // 1. Proactive context thermometer: fold already-digested tool outputs from prior iterations
                        // (preserving llama.cpp's prefix KV cache on local models until context pressure actually rises)
                        if !deferLocalFoldingForKV {
                            Self.proactivelyFoldToolHistory(
                                &workingHistory,
                                freshStartIndex: freshestToolStartIndex,
                                softMaxTotalChars: foldSoftMaxChars,
                                preserveKVCacheBelowThreshold: !isCloudModel
                            )
                        }

                        // 2. Invisible LLM Context Relay Compactor: before marathon tasks cause context rot or hit horizon,
                        // distill older exchanges into a structured engineering checkpoint backed up in SQLite!
                        // On local llama.cpp the usage endpoint tells us the REAL prompt-token pressure of the
                        // previous turn. Character-based guesses are wildly inaccurate for code/tool JSON and caused
                        // expensive 2–3 minute relays/re-prefills at only ~35–50% of a 65K window. Gate relay and
                        // folding by measured tokens (60% local) so KV cache locality survives until genuinely needed.
                        let shouldAttemptContextRelay = isCloudModel
                            || latestTurnPromptTokens >= localRelayTokenThreshold
                        if shouldAttemptContextRelay,
                           let newFreshStart = await Self.compactHistoryWithLLMRelayIfNeeded(
                            &workingHistory,
                            freshStartIndex: freshestToolStartIndex,
                            charHorizon: relayCharHorizon,
                            messageHorizon: relayMessageHorizon,
                            minTotalChars: relayMinTotalChars,
                            engine: engine,
                            memoryCoordinator: memoryCoordinator,
                            conversationID: conversationID,
                            continuation: continuation
                        ) {
                            freshestToolStartIndex = newFreshStart
                        }

                        var turnContent = ""
                        var turnThinking = ""
                        var turnToolCalls: [ToolCallRequest] = []
                        var didClearPreToolDraftThisTurn = false

                        let activeDefs = (toolsEnabled && !forceSynthesisWithoutTools)
                            ? registry.filteredDefinitions(
                                forUserText: latestUserText,
                                persona: persona,
                                hasTeammates: !teammates.isEmpty,
                                forceAll: iteration > 0 || isCloudModel,
                                compactLocalCoding: !isCloudModel && persona.id == AgentPersona.constructorBotID
                            )
                            : []
                        forceSynthesisWithoutTools = false
                        let isFinalSynthesisIteration = toolsEnabled && iteration > 0 && iteration == (effectiveMaxIterations - 1)
                        let turnTools = iteration < (effectiveMaxIterations - 1) ? activeDefs : []
                        if isFinalSynthesisIteration {
                            var finalLimitInstruction = "[Harness] Alcanzaste el límite de pasos de este turno. NO llames más herramientas ni emitas etiquetas XML/DSML. Entrega ahora un resumen claro y breve para el usuario con lo que creaste o modificaste y qué quedó pendiente (si aplica)."

                            // Zero-Trust even at the iteration ceiling: before the forced final synthesis, run the
                            // verifier ourselves and put the real result in front of the model. Otherwise a model
                            // can spend its last step on an edit and then hallucinate victory with no iteration left.
                            if harnessGuard.needsCompletionVerification,
                               toolsEnabled,
                               registry.tool(named: "code_verify") != nil,
                               let workspacePath = resolvedWorkspacePath,
                               !workspacePath.isEmpty,
                               let argsData = try? JSONSerialization.data(withJSONObject: ["path": workspacePath, "mode": "test"]),
                               let argsJSON = String(data: argsData, encoding: .utf8) {
                                autoVerifiedEditMarker = harnessGuard.totalCodeEdits
                                let autoCall = ToolCallRequest(
                                    id: "final_verify_\(UUID().uuidString.prefix(8))",
                                    name: "code_verify",
                                    arguments: argsJSON
                                )
                                var autoOutput = await Self.executeSingleToolCall(
                                    call: autoCall,
                                    engine: engine,
                                    registry: registry,
                                    broker: broker,
                                    persona: persona,
                                    availableBots: teammates,
                                    knowledgeRepository: knowledgeRepository,
                                    preferences: preferences,
                                    autoApproveWorkspacePath: autoApproveWorkspacePath,
                                    defaultWorkspacePath: resolvedWorkspacePath,
                                    continuation: continuation
                                )
                                if let reminder = harnessGuard.recordToolOutcome(
                                    toolName: autoCall.name,
                                    resolvedPath: workspacePath,
                                    output: autoOutput
                                ) {
                                    autoOutput += "\n\n\(reminder)"
                                }
                                let autoToolMessage = ChatMessage(
                                    role: .tool,
                                    content: "[Harness · Verificación final automática Zero-Trust]\n\(autoOutput)",
                                    toolCallID: autoCall.id,
                                    toolName: autoCall.name
                                )
                                workingHistory.append(autoToolMessage)
                                continuation.yield(.toolMessageAppended(autoToolMessage))
                                let compactVerdict = autoOutput.count > 2_600 ? String(autoOutput.prefix(2_600)) + "\n…[salida recortada]" : autoOutput
                                finalLimitInstruction += """

                                [Harness · Zero-Trust] Acabo de ejecutar `code_verify` porque llegaste al límite con cambios sin verificación verde. Este es el resultado REAL:
                                \(compactVerdict)

                                Si contiene ❌, errores o tests fallando, PROHIBIDO decir que completaste la tarea o que todo está verde. Di explícitamente que quedó incompleto, menciona el error exacto y qué línea falta corregir. Solo si contiene ✅ puedes afirmar éxito.
                                """
                            }

                            workingHistory.append(ChatMessage(
                                role: .user,
                                content: finalLimitInstruction
                            ))
                        }
                        // Give generous token headroom whenever tools are active (and even more for cloud reasoning models)
                        // so rich `fs_write` / `artifact_create` calls NEVER get truncated mid-thinking or mid-JSON.
                        let turnMaxTokens: Int
                        if isCloudModel {
                            turnMaxTokens = turnTools.isEmpty
                                ? max(preferences.effectiveMaxTokens, 8_192)
                                : max(preferences.effectiveMaxTokens, 16_384)
                        } else {
                            turnMaxTokens = turnTools.isEmpty
                                ? preferences.effectiveMaxTokens
                                : max(preferences.effectiveMaxTokens, 8_192)
                        }
                        let params = ChatCompletionParameters(
                            temperature: preferences.effectiveTemperature,
                            maxTokens: turnMaxTokens,
                            tools: turnTools,
                            enableThinking: preferences.thinkingEnabled,
                            cachePrompt: true
                        )

                        do {
                            for try await event in engine.chat(messages: workingHistory, parameters: params) {
                                switch event {
                                case .thinkingDelta(let delta):
                                    turnThinking += delta
                                    continuation.yield(.thinkingDelta(delta))
                                case .contentDelta(let delta):
                                    if hasPendingPreToolDraft && !didClearPreToolDraftThisTurn && !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        // A previous iteration emitted pre-tool chatter + a tool call;
                                        // replace that draft cleanly with the authoritative post-tool answer.
                                        continuation.yield(.replaceContent(""))
                                        didClearPreToolDraftThisTurn = true
                                        hasPendingPreToolDraft = false
                                    }
                                    turnContent += delta
                                    continuation.yield(.contentDelta(delta))
                                case .toolCalls(let calls):
                                    turnToolCalls.append(contentsOf: calls)
                                case .finished(let usage):
                                    if let usage {
                                        latestTurnPromptTokens = usage.promptTokens
                                        lastUsage = lastUsage.map { $0.adding(usage) } ?? usage
                                    }
                                case .failed(let message):
                                    throw EngineError.aborted(message)
                                }
                            }
                        } catch {
                            let msg = error.localizedDescription.lowercased()
                            if !visionUnsupportedInSession && (msg.contains("image input is not supported") || msg.contains("mmproj") || msg.contains("does not support image") || msg.contains("vision is not supported")) {
                                visionUnsupportedInSession = true
                                for i in workingHistory.indices where !workingHistory[i].attachments.isEmpty {
                                    workingHistory[i].attachments.removeAll { $0.kind == .image }
                                    if workingHistory[i].content.hasPrefix("[Harness · Visión]") {
                                        workingHistory[i].content = "[Harness] El modelo activo es solo texto (sin proyector visual mmproj); continúa usando el reporte textual de DOM, consola JS y archivos."
                                    }
                                }
                                continue
                            }
                            if contextTrimAttempts < 2 && msg.contains("exceed") && msg.contains("context") {
                                contextTrimAttempts += 1
                                let aggressive = contextTrimAttempts >= 2
                                Self.trimHistoryForContextRetry(&workingHistory, aggressive: aggressive)
                                if aggressive {
                                    forceSynthesisWithoutTools = true
                                }
                                continue
                            }
                            throw error
                        }

                        // Fallback: check if the model emitted <tool_call>, <function_call>, fenced/bare JSON, or DeepSeek <｜DSML｜...> inline markup inside content
                        if turnToolCalls.isEmpty && ToolCallRepair.containsInlineToolMarkup(turnContent) {
                            let activeNames = Set(turnTools.map(\.function.name))
                            let extracted = ToolCallRepair.extractInlineToolCalls(
                                from: turnContent,
                                knownToolNames: activeNames.isEmpty ? nil : activeNames
                            )
                            if !turnTools.isEmpty && !extracted.calls.isEmpty {
                                turnContent = extracted.cleanedContent
                                turnToolCalls = extracted.calls
                                continuation.yield(.replaceContent(turnContent))
                            } else if extracted.cleanedContent != turnContent {
                                // Final synthesis turn or stray markup: never leak raw DSML/XML into the user bubble
                                turnContent = extracted.cleanedContent
                                continuation.yield(.replaceContent(turnContent))
                            }
                        }

                        // Guardrail: if user explicitly asked for live news/current events and the model tried to hallucinate without calling news_radar/web_search, synthesize it!
                        if iteration == 0 && toolsEnabled && isExplicitCurrentEventsQuery && turnToolCalls.isEmpty {
                            let cleanQuery = String(latestUserText.prefix(120))
                                .replacingOccurrences(of: "\"", with: "")
                                .replacingOccurrences(of: "\n", with: " ")
                            if registry.tool(named: "news_radar") != nil {
                                turnToolCalls = [
                                    ToolCallRequest(
                                        id: "auto_radar_\(UUID().uuidString.prefix(6))",
                                        name: "news_radar",
                                        arguments: #"{"topics":["\#(cleanQuery)"]}"#
                                    )
                                ]
                            } else if registry.tool(named: "web_search") != nil {
                                turnToolCalls = [
                                    ToolCallRequest(
                                        id: "auto_web_\(UUID().uuidString.prefix(6))",
                                        name: "web_search",
                                        arguments: #"{"query":"\#(cleanQuery)"}"#
                                    )
                                ]
                            }
                        }

                        // If no tool calls were requested, guard against silent empty turns AND unverified code edits (Completion Gate)
                        if turnToolCalls.isEmpty {
                            let trimmedContent = turnContent.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedContent.isEmpty,
                               let gatePrompt = harnessGuard.completionGatePromptIfNeeded(
                                   toolsEnabled: toolsEnabled,
                                   hasVerifyTool: registry.tool(named: "code_verify") != nil,
                                   hasWebInspectTool: registry.tool(named: "web_preview_inspect") != nil,
                                   iteration: iteration,
                                   maxIterations: effectiveMaxIterations
                               ) {
                                continuation.yield(.replaceContent(""))
                                workingHistory.append(ChatMessage(role: .assistant, content: trimmedContent, status: .completed))
                                workingHistory.append(ChatMessage(role: .user, content: gatePrompt))
                                continue
                            }

                            // Zero-Trust Completion Gate v2: if the model ignores the first warning and tries to close
                            // anyway, execute `code_verify` ourselves once per batch of edits and feed the exact compiler
                            // output back into the loop. A coding agent must never be able to declare victory unchecked.
                            if harnessGuard.needsCompletionVerification,
                               toolsEnabled,
                               registry.tool(named: "code_verify") != nil,
                               autoVerifiedEditMarker != harnessGuard.totalCodeEdits,
                               iteration < (effectiveMaxIterations - 2),
                               let workspacePath = resolvedWorkspacePath,
                               !workspacePath.isEmpty,
                               let argsData = try? JSONSerialization.data(withJSONObject: ["path": workspacePath, "mode": "test"]),
                               let argsJSON = String(data: argsData, encoding: .utf8) {
                                autoVerifiedEditMarker = harnessGuard.totalCodeEdits
                                continuation.yield(.replaceContent(""))
                                if !trimmedContent.isEmpty {
                                    workingHistory.append(ChatMessage(role: .assistant, content: trimmedContent, status: .completed))
                                }
                                let autoCall = ToolCallRequest(
                                    id: "auto_verify_\(UUID().uuidString.prefix(8))",
                                    name: "code_verify",
                                    arguments: argsJSON
                                )
                                var autoOutput = await Self.executeSingleToolCall(
                                    call: autoCall,
                                    engine: engine,
                                    registry: registry,
                                    broker: broker,
                                    persona: persona,
                                    availableBots: teammates,
                                    knowledgeRepository: knowledgeRepository,
                                    preferences: preferences,
                                    autoApproveWorkspacePath: autoApproveWorkspacePath,
                                    defaultWorkspacePath: resolvedWorkspacePath,
                                    continuation: continuation
                                )
                                if let reminder = harnessGuard.recordToolOutcome(
                                    toolName: autoCall.name,
                                    resolvedPath: workspacePath,
                                    output: autoOutput
                                ) {
                                    autoOutput += "\n\n\(reminder)"
                                }
                                workingHistory.append(ChatMessage(
                                    role: .tool,
                                    content: "[Harness · Verificación automática Zero-Trust]\n\(autoOutput)",
                                    toolCallID: autoCall.id,
                                    toolName: autoCall.name
                                ))
                                workingHistory.append(ChatMessage(
                                    role: .user,
                                    content: "[Harness · Completion Gate] Ejecuté `code_verify` automáticamente porque intentaste cerrar con código modificado sin verificación posterior. Si la salida tiene errores, corrígelos con `fs_read` + `code_patch`/`fs_edit` y vuelve a verificar. Solo si está en verde, entrega un resumen breve y honesto; PROHIBIDO afirmar que los tests pasan si la salida dice lo contrario."
                                ))
                                continue
                            }
                            if trimmedContent.isEmpty {
                                if emptyResponseRetries < 2 && iteration < (effectiveMaxIterations - 1) {
                                    emptyResponseRetries += 1
                                    workingHistory.append(ChatMessage(
                                        role: .user,
                                        content: "[Harness] Tu respuesta anterior se cortó durante el razonamiento interno sin emitir texto ni llamadas a herramientas. No redactes borradores largos dentro del pensamiento: ejecuta ahora directamente una sola herramienta concreta (por ejemplo `fs_write` de un archivo a la vez) o responde brevemente al usuario."
                                    ))
                                    continue
                                }
                                let fallbackNotice: String
                                if !executedToolSummaries.isEmpty {
                                    let recent = executedToolSummaries.suffix(5).joined(separator: ", ")
                                    fallbackNotice = "Completé los pasos del turno (\(executedToolSummaries.count) acciones: \(recent)), pero el modelo alcanzó el límite antes de redactar el resumen final. Revisa el resultado o pídemelo si quieres continuar afinando."
                                } else {
                                    fallbackNotice = "El modelo agotó su límite de razonamiento interno antes de emitir una respuesta o escribir archivos. Intenta pedirle un solo archivo a la vez (por ejemplo: «Crea primero `index.html`») o cambia de modelo."
                                }
                                continuation.yield(.contentDelta(fallbackNotice))
                            }
                            if let memoryCoordinator, !latestUserText.isEmpty {
                                let autoSaved = await memoryCoordinator.captureExplicitUserFactsIfNeeded(
                                    userText: latestUserText,
                                    conversationID: conversationID,
                                    modelAlreadyCalledMemoryTool: didCallMemoryMutationTool
                                )
                                for item in autoSaved {
                                    let step = AgentToolStep(
                                        toolCallID: "passive_memory_\(item.id.uuidString.prefix(6))",
                                        toolName: "memory_save",
                                        argumentsJSON: "{}",
                                        permissionTier: .greenAuto,
                                        status: .completed,
                                        summary: "\(item.path) · \(item.title)",
                                        output: "Guardado en memoria nuclear: [\(item.path)] \(item.title) -> \(item.content)",
                                        durationMs: 1
                                    )
                                    continuation.yield(.stepAdded(step))
                                    continuation.yield(.memoryUpdated)
                                }
                            }
                            continuation.yield(.finished(usage: lastUsage))
                            continuation.finish()
                            return
                        }

                        turnToolCalls = turnToolCalls.map { tc in
                            ToolCallRequest(
                                id: tc.id,
                                name: tc.name,
                                arguments: ToolCallRepair.sanitizeForHistory(tc.arguments)
                            )
                        }

                        continuation.yield(.assistantToolCallsRecorded(turnToolCalls))

                        workingHistory.append(
                            ChatMessage(
                                role: .assistant,
                                content: turnContent,
                                thinking: turnThinking.isEmpty ? nil : turnThinking,
                                status: .completed,
                                toolCalls: turnToolCalls
                            )
                        )
                        freshestToolStartIndex = workingHistory.count

                        var loadedVisionAttachments: [ChatAttachment] = []
                        for call in turnToolCalls {
                            if call.name == "memory_save" || call.name == "memory_replace" || call.name == "memory_delete" {
                                didCallMemoryMutationTool = true
                            }
                            if call.name == "agent_plan" {
                                // Elastic turn budget when the model creates a structured multi-step plan
                                effectiveMaxIterations = max(effectiveMaxIterations, 24)
                            }

                            let signature = "\(call.name):\(call.arguments)"
                            // Verification and inspection tools are stateful by design: after an edit, the exact same
                            // `code_verify` / `fs_read` / `shell_exec` call MUST run again. Treating them as duplicates
                            // blinds the agent precisely at the moment it needs fresh compiler/test feedback.
                            let repeatableStateTools: Set<String> = [
                                "fs_read", "fs_list", "fs_outline", "fs_search", "repo_map", "git_inspect",
                                "code_verify", "web_preview_inspect", "shell_exec", "shell_bg_read", "shell_bg_list"
                            ]
                            if seenToolSignatures.contains(signature), !repeatableStateTools.contains(call.name) {
                                let loopMsg = ChatMessage(
                                    role: .tool,
                                    content: "Aviso del Harness: Ya ejecutaste '\(call.name)' con esos mismos argumentos en este turno. Usa el resultado anterior para responder al usuario.",
                                    toolCallID: call.id,
                                    toolName: call.name
                                )
                                workingHistory.append(loopMsg)
                                continuation.yield(.toolMessageAppended(loopMsg))
                                continue
                            }

                            // Harness Read-before-Edit & Freshness Gate for surgical edits (`fs_edit` / `code_patch`)
                            let resolvedPathForGuard = Self.extractResolvedPathForGuard(
                                toolName: call.name,
                                argumentsJSON: call.arguments,
                                defaultWorkspacePath: resolvedWorkspacePath
                            )
                            if let gateRejection = harnessGuard.checkReadBeforeEdit(
                                toolName: call.name,
                                resolvedPath: resolvedPathForGuard
                            ) {
                                let gateMsg = ChatMessage(
                                    role: .tool,
                                    content: gateRejection,
                                    toolCallID: call.id,
                                    toolName: call.name
                                )
                                workingHistory.append(gateMsg)
                                continuation.yield(.toolMessageAppended(gateMsg))
                                continue
                            }

                            seenToolSignatures.insert(signature)
                            executedToolSummaries.append(call.name)

                            var toolOutput = await Self.executeSingleToolCall(
                                call: call,
                                engine: engine,
                                registry: registry,
                                broker: broker,
                                persona: persona,
                                availableBots: teammates,
                                knowledgeRepository: knowledgeRepository,
                                preferences: preferences,
                                autoApproveWorkspacePath: autoApproveWorkspacePath,
                                defaultWorkspacePath: resolvedWorkspacePath,
                                continuation: continuation
                            )

                            if let reminder = harnessGuard.recordToolOutcome(
                                toolName: call.name,
                                resolvedPath: resolvedPathForGuard,
                                output: toolOutput
                            ) {
                                toolOutput += "\n\n\(reminder)"
                            }

                            if call.name.hasPrefix("memory_") {
                                continuation.yield(.memoryUpdated)
                            }

                            if !visionUnsupportedInSession,
                               let visionPath = Self.extractLocalVisionMarkerPath(from: toolOutput),
                               let dataURI = ChatAttachment.encodeImageFileToDataURI(atPath: visionPath) {
                                let url = URL(fileURLWithPath: visionPath)
                                let size = (try? FileManager.default.attributesOfItem(atPath: visionPath)[.size] as? Int64) ?? 0
                                loadedVisionAttachments.append(ChatAttachment(
                                    kind: .image,
                                    displayName: url.lastPathComponent,
                                    filePath: visionPath,
                                    fileSizeBytes: size,
                                    ephemeralImageDataURI: dataURI
                                ))
                            }

                            let toolMessage = ChatMessage(
                                role: .tool,
                                content: toolOutput,
                                toolCallID: call.id,
                                toolName: call.name
                            )
                            workingHistory.append(toolMessage)
                            continuation.yield(.toolMessageAppended(toolMessage))
                        }

                        if !loadedVisionAttachments.isEmpty {
                            let names = loadedVisionAttachments.map(\.displayName).joined(separator: ", ")
                            workingHistory.append(ChatMessage(
                                role: .user,
                                content: "[Harness · Visión] Aquí tienes \(loadedVisionAttachments.count == 1 ? "la imagen solicitada" : "las imágenes solicitadas") (\(names)) para que puedas inspeccionarla visualmente y usarla como referencia.",
                                attachments: loadedVisionAttachments
                            ))
                        }

                        if !turnContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            hasPendingPreToolDraft = true
                            continuation.yield(.thinkingDelta("\n\n[Borrador previo a herramienta]\n\(turnContent)\n"))
                        }
                    }

                    continuation.yield(.finished(usage: lastUsage))
                    continuation.finish()
                } catch {
                    await broker.cancelAll()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await broker.cancelAll() }
            }
        }
    }

    /// Proactive context thermometer + Observation Masking (Harness v2):
    /// collapses already-digested tool observations (`< freshStartIndex`) using per-tool strategies
    /// (1-line header for old `fs_read`, head+tail for `shell_exec`/`repo_map`/`fs_search`) so long coding turns
    /// stay sharp and avoid Context Rot, while enforcing a soft total-character ceiling.
    static func proactivelyFoldToolHistory(
        _ history: inout [ChatMessage],
        freshStartIndex: Int,
        softMaxTotalChars: Int = 88_000,
        preserveKVCacheBelowThreshold: Bool = false
    ) {
        let initialChars = history.reduce(0) { $0 + $1.content.count }
        // On local llama-server, mutating older messages invalidates the prefix KV cache (causing expensive full re-prefill).
        // Skip proactive folding until history actually crosses 60% of the soft ceiling so local multi-step turns keep ~99% KV reuse!
        if preserveKVCacheBelowThreshold && initialChars < Int(Double(softMaxTotalChars) * 0.60) {
            return
        }
        let clampedFresh = min(max(0, freshStartIndex), history.count)
        for i in 0..<clampedFresh where history[i].role == .tool {
            let content = history[i].content
            let name = history[i].toolName ?? ""
            if name == "fs_read", content.count > 420 {
                let firstLine = content.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "fs_read"
                history[i].content = "\(firstLine)\n[…contenido previo archivado por Observation Masking; usa fs_read con start_line si necesitas releerlo]"
            } else if (name == "shell_exec" || name == "repo_map" || name == "fs_search" || name == "mac_desktop_observe"), content.count > 560 {
                let head = String(content.prefix(320))
                let tail = String(content.suffix(180))
                history[i].content = "\(head)\n[…salida intermedia plegada (\(content.count) chars)…]\n\(tail)"
            } else if content.count > 680 {
                history[i].content = String(content.prefix(560))
                    + "\n[…salida previa plegada automáticamente para preservar contexto]"
            }
        }

        var totalChars = history.reduce(0) { $0 + $1.content.count }
        guard totalChars > softMaxTotalChars else { return }

        // Proportionally trim the largest fresh tool outputs first so all parallel tool results remain represented.
        let toolIndices = history.indices
            .filter { history[$0].role == .tool && history[$0].content.count > 1_200 }
            .sorted { history[$0].content.count > history[$1].content.count }

        for idx in toolIndices {
            if totalChars <= softMaxTotalChars { break }
            let currentLen = history[idx].content.count
            let targetLen = max(1_100, currentLen - min(currentLen - 1_100, totalChars - softMaxTotalChars + 200))
            history[idx].content = String(history[idx].content.prefix(targetLen))
                + "\n[…recortado preventivamente por presupuesto de contexto]"
            totalChars = history.reduce(0) { $0 + $1.content.count }
        }
    }

    /// Auto-discovers project rules (`LOCALMIND.md`, `AGENTS.md`, `CLAUDE.md`) in the workspace root,
    /// mirroring Claude Code / Devin / Codex CLI deterministic project grounding.
    static func loadProjectInstructionsBlock(workspacePath: String?) -> String {
        guard let workspacePath = workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !workspacePath.isEmpty else {
            return ""
        }
        let rootURL = URL(fileURLWithPath: BuiltInTools.expandPath(workspacePath))
        let candidates = ["LOCALMIND.md", "AGENTS.md", "CLAUDE.md"]
        for fileName in candidates {
            let fileURL = rootURL.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let raw = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let capped = trimmed.count > 4_000
                ? String(trimmed.prefix(4_000)) + "\n…[truncado a 4000 caracteres]"
                : trimmed
            return """
            [INSTRUCCIONES DEL PROYECTO (\(fileName))]
            Respeta estas convenciones, comandos y restricciones específicas de este repositorio:
            \(capped)
            """
        }
        return ""
    }

    private static func extractResolvedPathForGuard(
        toolName: String,
        argumentsJSON: String,
        defaultWorkspacePath: String?
    ) -> String? {
        guard let parsed = try? ToolCallRepair.parseArguments(argumentsJSON) else { return nil }
        let enriched = WorkspaceAutopilotPolicy.applyDefaultWorkspaceArguments(
            toolName: toolName,
            arguments: parsed,
            workspacePath: defaultWorkspacePath
        )
        let raw = (enriched["path"] as? String) ?? (enriched["target"] as? String)
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return URL(fileURLWithPath: BuiltInTools.expandPath(raw)).standardizedFileURL.path
    }

    /// Automatic LLM Context Relay Compactor: when an autonomous session grows past `charHorizon` (or `messageHorizon`),
    /// summarizes the older slice via the local LLM into a dense engineering handoff ("Acta de Relevo"), backs it up to SQLite,
    /// and frees ~75% of the context window so long coding/research missions can run indefinitely even offline.
    static func compactHistoryWithLLMRelayIfNeeded(
        _ history: inout [ChatMessage],
        freshStartIndex: Int,
        charHorizon: Int = 78_000,
        messageHorizon: Int = 28,
        minTotalChars: Int? = nil,
        engine: any LLMEngine,
        memoryCoordinator: MemoryCoordinator?,
        conversationID: UUID?,
        continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
    ) async -> Int? {
        let totalChars = history.reduce(0) { $0 + $1.content.count }
        let effectiveMinChars = minTotalChars ?? min(charHorizon, 24_000)
        // Message count is only a secondary pressure signal: do not spend an expensive local LLM
        // compaction pass merely because a tool chain has many small messages. Require meaningful
        // character pressure too; otherwise the relay itself becomes the latency it tries to prevent.
        let messageCountPressure = history.count > messageHorizon && totalChars >= (effectiveMinChars * 2)
        guard totalChars >= effectiveMinChars,
              (totalChars > charHorizon || messageCountPressure),
              history.count > 9 else {
            return nil
        }

        // Preserve system prompt AND the original user objective verbatim so the agent never loses the mission.
        let firstUserIndex = history.firstIndex(where: { $0.role == .user }) ?? 1
        let sliceStart = min(history.count, firstUserIndex + 1)

        var keepStart = max(sliceStart + 2, history.count - 6)
        while keepStart < history.count && history[keepStart].role == .tool {
            keepStart += 1
        }
        guard keepStart > sliceStart + 1, keepStart < history.count else { return nil }

        let olderSlice = Array(history[sliceStart..<keepStart])
        let oldChars = olderSlice.reduce(0) { $0 + $1.content.count }
        guard oldChars > 1_200 else { return nil }

        let t0 = Date()
        var relayStep = AgentToolStep(
            toolCallID: "context_relay_\(UUID().uuidString.prefix(6))",
            toolName: "context_relay",
            argumentsJSON: "{}",
            permissionTier: .greenAuto,
            status: .running,
            summary: "Comprimiendo \(olderSlice.count) pasos en Acta de Relevo…"
        )
        continuation.yield(.stepAdded(relayStep))

        let originalObjective = firstUserIndex < history.count
            ? String(history[firstUserIndex].content.prefix(1_200))
            : ""
        let transcript = olderSlice.map { msg -> String in
            let snippet = String(msg.content.prefix(900))
            return "[\(msg.role.rawValue.uppercased())]: \(snippet)"
        }.joined(separator: "\n")
        let cappedTranscript = "[OBJETIVO ORIGINAL DEL USUARIO]: \(originalObjective)\n\n" + String(transcript.prefix(24_000))

        let relayMessages: [ChatMessage] = [
            ChatMessage(
                role: .system,
                content: """
                Eres el Compresor de Memoria Técnica de LocalMind. Resume el historial anterior en un ACTA DE RELEVO ultra-densa (máximo 350 palabras) sin perder ningún dato crítico:
                1) Objetivo exacto del usuario.
                2) Archivos/rutas leídos o modificados y hallazgos clave con cifras/líneas exactas.
                3) Errores o caminos ya descartados (para NO repetirlos).
                4) Siguiente acción exacta pendiente.
                """
            ),
            ChatMessage(role: .user, content: cappedTranscript)
        ]

        // Generous budget (2,048) so mandatory-reasoning cloud models (e.g. GLM-5.3) never truncate the visible handoff.
        let fastParams = ChatCompletionParameters(
            temperature: 0.15,
            maxTokens: 2_048,
            tools: [],
            enableThinking: false,
            cachePrompt: false
        )

        var summary = ""
        do {
            for try await ev in engine.chat(messages: relayMessages, parameters: fastParams) {
                if case .contentDelta(let d) = ev { summary += d }
            }
        } catch {
            summary = ""
        }

        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let deterministicFallback = olderSlice.suffix(8).map { "• [\($0.role.rawValue)] \(String($0.content.prefix(260)))" }.joined(separator: "\n")
        let finalCheckpoint: String
        if trimmedSummary.count >= 120 {
            finalCheckpoint = trimmedSummary
        } else if !trimmedSummary.isEmpty {
            finalCheckpoint = "\(trimmedSummary)\n\n[Respaldo automático de pasos previos]\n\(deterministicFallback)"
        } else {
            finalCheckpoint = deterministicFallback
        }

        if let memoryCoordinator, let conversationID {
            let record = ConversationSummary(
                conversationID: conversationID,
                summaryText: finalCheckpoint,
                compactedMessageCount: olderSlice.count,
                updatedAt: Date()
            )
            try? await memoryCoordinator.repository.upsertSummary(record)
        }

        let relayMsg = ChatMessage(
            role: .user,
            content: "[ACTA DE RELEVO TÉCNICO — \(olderSlice.count) PASOS PREVIOS COMPRIMIDOS]\n\(finalCheckpoint)"
        )
        let removedCount = keepStart - sliceStart
        history.replaceSubrange(sliceStart..<keepStart, with: [relayMsg])
        let newTotalChars = history.reduce(0) { $0 + $1.content.count }

        relayStep.status = .completed
        relayStep.durationMs = Int(Date().timeIntervalSince(t0) * 1000)
        relayStep.summary = "Liberados \((oldChars / 1024)) KB → Acta compacta"
        relayStep.output = "Contexto reducido de \(totalChars) a \(newTotalChars) caracteres.\n\n\(finalCheckpoint)"
        continuation.yield(.stepUpdated(relayStep))

        return max(sliceStart + 1, freshStartIndex - removedCount + 1)
    }

    /// Emergency context recovery when llama-server rejects the prompt for exceeding n_ctx:
    /// shrink oversized tool outputs and clear prior thinking traces so the retry always fits instead of dying on HTTP 400.
    private static func trimHistoryForContextRetry(_ history: inout [ChatMessage], aggressive: Bool = false) {
        let toolCap = aggressive ? 550 : 1_100
        for i in history.indices {
            if history[i].role == .assistant {
                history[i].thinking = nil
            } else if history[i].role == .tool && history[i].content.count > toolCap {
                history[i].content = String(history[i].content.prefix(toolCap))
                    + "\n[…recortado por el Harness para caber en el contexto]"
            }
        }
        guard history.count > 8 else { return }
        var dropEnd = history.count - 6
        while dropEnd < history.count && history[dropEnd].role == .tool { dropEnd += 1 }
        guard dropEnd > 1 else { return }
        history.replaceSubrange(1..<dropEnd, with: [
            ChatMessage(role: .user, content: "[Harness] Mensajes antiguos omitidos para liberar contexto.")
        ])
    }

    // MARK: - Single tool execution + ApprovalGate

    private static func executeSingleToolCall(
        call: ToolCallRequest,
        engine: any LLMEngine,
        registry: ToolRegistry,
        broker: InteractionBroker,
        persona: AgentPersona,
        availableBots: [AgentPersona],
        knowledgeRepository: KnowledgeRepository?,
        preferences: GenerationPreferences,
        autoApproveWorkspacePath: String?,
        defaultWorkspacePath: String? = nil,
        continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
    ) async -> String {
        guard let tool = registry.tool(named: call.name) else {
            let step = AgentToolStep(
                toolCallID: call.id,
                toolName: call.name,
                argumentsJSON: call.arguments,
                permissionTier: .greenAuto,
                status: .failed,
                summary: "Herramienta desconocida",
                output: "Error: La herramienta '\(call.name)' no existe."
            )
            continuation.yield(.stepAdded(step))
            return step.output ?? ""
        }

        if !persona.allowsTool(named: call.name) {
            let step = AgentToolStep(
                toolCallID: call.id,
                toolName: call.name,
                argumentsJSON: call.arguments,
                permissionTier: tool.descriptor.permissionTier,
                status: .denied,
                summary: "Bloqueado para \(persona.name)",
                output: "Permiso denegado: el Bot '\(persona.name)' no tiene activada la herramienta '\(call.name)'."
            )
            continuation.yield(.stepAdded(step))
            return step.output ?? ""
        }

        let rawParsedArgs: [String: Any]
        do {
            rawParsedArgs = try ToolCallRepair.parseArguments(call.arguments)
        } catch {
            let errText = "Error de formato JSON en argumentos de '\(call.name)': \(error.localizedDescription). Por favor corrige el JSON."
            let step = AgentToolStep(
                toolCallID: call.id,
                toolName: call.name,
                argumentsJSON: call.arguments,
                permissionTier: tool.descriptor.permissionTier,
                status: .failed,
                summary: "JSON reparado falló",
                output: errText
            )
            continuation.yield(.stepAdded(step))
            return errText
        }

        let effectiveWorkspace = autoApproveWorkspacePath ?? defaultWorkspacePath ?? persona.workingFolderPath
        let parsedArgs = WorkspaceAutopilotPolicy.applyDefaultWorkspaceArguments(
            toolName: call.name,
            arguments: rawParsedArgs,
            workspacePath: effectiveWorkspace
        )

        let (summary, preview) = tool.summarize(arguments: parsedArgs)
        let options = parsedArgs["options"] as? [String]

        var step = AgentToolStep(
            toolCallID: call.id,
            toolName: call.name,
            argumentsJSON: ToolCallRepair.repairJSONString(call.arguments),
            permissionTier: tool.descriptor.permissionTier,
            status: .running,
            summary: summary,
            previewDetail: preview,
            options: options
        )

        if tool.descriptor.permissionTier == .interactiveQuestion {
            step.status = .awaitingUserInput
            continuation.yield(.stepAdded(step))
            let answer = await broker.waitForUserAnswer(stepID: step.id)
            step.status = .completed
            step.output = "Respuesta del usuario: \(answer)"
            continuation.yield(.stepUpdated(step))
            return step.output ?? answer
        }

        if tool.descriptor.permissionTier == .redExplicitApproval {
            if WorkspaceAutopilotPolicy.shouldAutoApprove(
                toolName: call.name,
                arguments: parsedArgs,
                workspacePath: autoApproveWorkspacePath
            ) {
                step.summary = "\(summary) · Autopiloto"
                continuation.yield(.stepAdded(step))
            } else {
                step.status = .awaitingApproval
                continuation.yield(.stepAdded(step))
                let approved = await broker.waitForApproval(stepID: step.id)
                if !approved {
                    step.status = .denied
                    step.output = "El usuario denegó el permiso para ejecutar '\(call.name)'."
                    continuation.yield(.stepUpdated(step))
                    return step.output!
                }
                step.status = .running
                continuation.yield(.stepUpdated(step))
            }
        } else {
            continuation.yield(.stepAdded(step))
        }

        let startTime = Date()
        do {
            let output: String
            if call.name == "mission_execute_batch" {
                output = try await executeBatchMission(
                    arguments: parsedArgs,
                    step: &step,
                    engine: engine,
                    registry: registry,
                    persona: persona,
                    preferences: preferences,
                    continuation: continuation
                )
            } else if call.name == "delegate_to_bot" {
                output = try await executeDelegateToBot(
                    arguments: parsedArgs,
                    step: &step,
                    engine: engine,
                    registry: registry,
                    broker: broker,
                    availableBots: availableBots,
                    knowledgeRepository: knowledgeRepository,
                    preferences: preferences,
                    continuation: continuation
                )
            } else if call.name == "swarm_delegate" {
                output = try await executeSwarmTeam(
                    arguments: parsedArgs,
                    step: &step,
                    engine: engine,
                    registry: registry,
                    persona: persona,
                    preferences: preferences,
                    continuation: continuation
                )
            } else if call.name == "swarm_classify_dataset" {
                output = try await executeSwarmDatasetClassifier(
                    arguments: parsedArgs,
                    step: &step,
                    engine: engine,
                    continuation: continuation
                )
            } else {
                output = try await tool.execute(arguments: parsedArgs)
            }
            let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
            step.status = .completed
            step.output = output
            step.durationMs = elapsedMs
            continuation.yield(.stepUpdated(step))
            return Self.withHonestErrorGuidance(output)
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
            let errText = "Error ejecutando '\(call.name)': \(error.localizedDescription)"
            step.status = .failed
            step.output = errText
            step.durationMs = elapsedMs
            continuation.yield(.stepUpdated(step))
            return Self.withHonestErrorGuidance(errText)
        }
    }


    /// Small models tend to hallucinate or evade when a tool fails. Since tool-error text is
    /// something WE control, every error carries its own handling instruction: report honestly,
    /// never invent the missing content. Measured: improves honest-error behavior of 4B models.
    static func withHonestErrorGuidance(_ output: String) -> String {
        guard output.hasPrefix("Error") || output.hasPrefix("error") else { return output }
        guard !output.contains("INSTRUCCIÓN DEL HARNESS") else { return output }
        return output + "\nINSTRUCCIÓN DEL HARNESS: La herramienta falló. Informa al usuario con honestidad exactamente qué falló y ofrece una alternativa si existe. PROHIBIDO inventar, suponer o rellenar el contenido que no se pudo obtener."
    }

    static func extractLocalVisionMarkerPath(from output: String) -> String? {
        let marker = "[IMAGEN_LOCAL_VISION:"
        guard let start = output.range(of: marker) else { return nil }
        let after = output[start.upperBound...]
        guard let end = after.firstIndex(of: "]") else { return nil }
        let path = String(after[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    // MARK: - Jarvis Isolated-Context Batch Mission Runner (Zero Context Bloat)

    private static func executeBatchMission(
        arguments: [String: Any],
        step: inout AgentToolStep,
        engine: any LLMEngine,
        registry: ToolRegistry,
        persona: AgentPersona,
        preferences: GenerationPreferences,
        continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
    ) async throws -> String {
        let title = (arguments["mission_title"] as? String) ?? "Misión Autónoma"
        let rawOut = (arguments["output_path"] as? String) ?? "~/Desktop/Mision_Resultado.md"
        let instruction = (arguments["unit_instruction"] as? String) ?? ""
        let units = (arguments["units"] as? [String]) ?? []
        guard !units.isEmpty else { return "Error: `units` está vacío." }

        let outURL = URL(fileURLWithPath: BuiltInTools.expandPath(rawOut))
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let header = "# \(title)\n\n_Generado autónomamente por LocalMind (\(units.count) unidades procesadas con contexto aislado)_\n\n---\n"
        try header.write(to: outURL, atomically: true, encoding: .utf8)

        let readToolNames: Set<String> = ["fs_outline", "fs_read", "fs_list", "fs_search", "knowledge_search"]
        let unitToolDefs = registry.definitions.filter { readToolNames.contains($0.function.name) }

        let unitSystemPrompt = """
        Eres el ejecutor autónomo de LocalMind trabajando en la misión: "\(title)".
        Estás procesando UNA SOLA UNIDAD con memoria limpia para mantener máxima precisión sin saturar el contexto.
        Usa `fs_read`, `fs_search`, `fs_list` o `knowledge_search` si necesitas leer los textos originales de esta unidad, y entrega directamente el análisis final de esta unidad listo para guardarse en el documento maestro.
        \(persona.id == AgentPersona.superExpertID ? "" : persona.systemInstructions)
        \(preferences.promptDirective)
        """

        var completedCount = 0
        var logLines: [String] = []

        for (idx, unit) in units.enumerated() {
            if Task.isCancelled { throw CancellationError() }

            step.summary = "[\(idx + 1)/\(units.count)] Analizando: \(unit)…"
            step.output = (logLines + ["▶ En curso (\(idx + 1)/\(units.count)): \(unit)…"]).joined(separator: "\n")
            continuation.yield(.stepUpdated(step))

            var unitHistory: [ChatMessage] = [
                ChatMessage(role: .system, content: unitSystemPrompt),
                ChatMessage(
                    role: .user,
                    content: "Unidad \(idx + 1) de \(units.count): \(unit)\n\nInstrucciones para esta unidad:\n\(instruction)"
                ),
            ]

            var unitFinalAnswer = ""
            // Bounded 4-step sub-loop per unit (read source A -> read source B -> write comparison)
            for subStep in 0..<4 {
                if Task.isCancelled { throw CancellationError() }
                var subContent = ""
                var subCalls: [ToolCallRequest] = []
                let subParams = ChatCompletionParameters(
                    temperature: preferences.effectiveTemperature,
                    maxTokens: preferences.effectiveMaxTokens,
                    tools: subStep < 3 ? unitToolDefs : [],
                    enableThinking: preferences.thinkingEnabled,
                    cachePrompt: true
                )

                for try await ev in engine.chat(messages: unitHistory, parameters: subParams) {
                    switch ev {
                    case .contentDelta(let d): subContent += d
                    case .toolCalls(let calls): subCalls.append(contentsOf: calls)
                    case .failed(let msg): throw EngineError.aborted(msg)
                    default: break
                    }
                }

                if subCalls.isEmpty && subContent.contains("<tool_call>") {
                    let ext = ToolCallRepair.extractInlineToolCalls(from: subContent)
                    if !ext.calls.isEmpty {
                        subContent = ext.cleanedContent
                        subCalls = ext.calls
                    }
                }

                if subCalls.isEmpty {
                    unitFinalAnswer = subContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }

                unitHistory.append(ChatMessage(role: .assistant, content: subContent, status: .completed, toolCalls: subCalls))
                for c in subCalls {
                    let out: String
                    if let tool = registry.tool(named: c.name),
                       readToolNames.contains(c.name),
                       let args = try? ToolCallRepair.parseArguments(c.arguments) {
                        out = (try? await tool.execute(arguments: args)) ?? "Error ejecutando \(c.name)"
                    } else {
                        out = "Herramienta no disponible dentro de sub-unidad."
                    }
                    unitHistory.append(ChatMessage(role: .tool, content: out, toolCallID: c.id, toolName: c.name))
                }
            }

            let cleanSection = unitFinalAnswer.isEmpty ? "_Sin observaciones registradas._" : unitFinalAnswer
            let sectionMarkdown = "\n## \(unit)\n\n\(cleanSection)\n\n---\n"
            if let handle = try? FileHandle(forWritingTo: outURL) {
                _ = try? handle.seekToEnd()
                if let data = sectionMarkdown.data(using: .utf8) {
                    try? handle.write(contentsOf: data)
                }
                try? handle.close()
            }

            completedCount += 1
            logLines.append("✓ [\(completedCount)/\(units.count)] \(unit) guardado")
            step.summary = "\(completedCount)/\(units.count) completadas → \(outURL.lastPathComponent)"
            step.output = logLines.suffix(14).joined(separator: "\n")
            continuation.yield(.stepUpdated(step))
        }

        return """
        Misión '\(title)' completada al 100%: \(completedCount) de \(units.count) unidades procesadas con contexto limpio y guardadas en '\(outURL.path)'.
        Informa al usuario que el trabajo terminó y dile dónde quedó el archivo completo.
        """
    }

    // MARK: - Orchestrator -> Specialist Bot Delegation (`delegate_to_bot`)

    private static func normalizedBotLookupKey(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func executeDelegateToBot(
        arguments: [String: Any],
        step: inout AgentToolStep,
        engine: any LLMEngine,
        registry: ToolRegistry,
        broker: InteractionBroker,
        availableBots: [AgentPersona],
        knowledgeRepository: KnowledgeRepository?,
        preferences: GenerationPreferences,
        continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
    ) async throws -> String {
        let requestedName = ((arguments["bot_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mission = ((arguments["task"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedName.isEmpty, !mission.isEmpty else {
            return "Error: `delegate_to_bot` requiere `bot_name` y `task`."
        }
        guard !availableBots.isEmpty else {
            return "Error: No hay Bots especialistas disponibles en el equipo para delegar."
        }

        let needle = normalizedBotLookupKey(requestedName)
        let targetBot = availableBots.first(where: { normalizedBotLookupKey($0.name) == needle })
            ?? availableBots.first(where: { normalizedBotLookupKey($0.effectiveBadgeLabel) == needle })
            ?? availableBots.first(where: { normalizedBotLookupKey($0.name).contains(needle) || needle.contains(normalizedBotLookupKey($0.name)) })

        guard let targetBot else {
            let names = availableBots.map(\.name).joined(separator: ", ")
            return "Error: No existe ningún Bot llamado '\(requestedName)'. Bots disponibles: \(names)."
        }

        step.summary = "Delegando a \(targetBot.name) (\(targetBot.effectiveBadgeLabel))…"
        continuation.yield(.stepUpdated(step))

        // Build an isolated registry with targetBot's RAG scope and strict tool grants
        var botRegistry = registry
        if let knowledgeRepository {
            let scopedIDs = targetBot.scopedCollectionIDs.isEmpty ? nil : targetBot.scopedCollectionIDs
            for tool in KnowledgeTools.all(repository: knowledgeRepository, scopedCollectionIDs: scopedIDs) {
                botRegistry.register(tool)
            }
        }
        let botToolDefs = botRegistry.filteredDefinitions(
            forUserText: mission,
            persona: targetBot,
            hasTeammates: false,
            forceAll: true
        )

        var folderLine = ""
        if let folder = targetBot.workingFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty {
            folderLine = "\nCARPETA DE TRABAJO POR DEFECTO: \(BuiltInTools.expandPath(folder))"
        }
        let botSystemPrompt = """
        Eres \(targetBot.name) (\(targetBot.effectiveBadgeLabel)), un Bot especialista del equipo local de LocalMind.
        \(Self.temporalAwarenessBlock())
        \(targetBot.systemInstructions)\(folderLine)

        El Director te ha delegado una misión concreta. Ejecuta tus herramientas autorizadas cuando haga falta y entrega un informe claro, verificado y accionable (sin inventar datos).
        """

        var subHistory: [ChatMessage] = [
            ChatMessage(role: .system, content: botSystemPrompt),
            ChatMessage(role: .user, content: mission),
        ]

        var executedToolsLog: [String] = []
        var finalReport = ""
        let maxSubSteps = 6

        for subStep in 0..<maxSubSteps {
            if Task.isCancelled { throw CancellationError() }
            let useTools = subStep < (maxSubSteps - 1) ? botToolDefs : []
            let params = ChatCompletionParameters(
                temperature: preferences.effectiveTemperature,
                maxTokens: useTools.isEmpty ? max(preferences.effectiveMaxTokens, 2_048) : 6_144,
                tools: useTools,
                enableThinking: false,
                cachePrompt: false
            )

            var turnText = ""
            var turnCalls: [ToolCallRequest] = []
            for try await ev in engine.chat(messages: subHistory, parameters: params) {
                switch ev {
                case .contentDelta(let d): turnText += d
                case .toolCalls(let calls): turnCalls.append(contentsOf: calls)
                case .failed(let msg): throw EngineError.aborted(msg)
                default: break
                }
            }

            if turnCalls.isEmpty && turnText.contains("<tool_call>") {
                let extracted = ToolCallRepair.extractInlineToolCalls(from: turnText)
                if !extracted.calls.isEmpty {
                    turnText = extracted.cleanedContent
                    turnCalls = extracted.calls
                }
            }

            if turnCalls.isEmpty {
                finalReport = turnText.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }

            turnCalls = turnCalls.map { tc in
                ToolCallRequest(
                    id: tc.id,
                    name: tc.name,
                    arguments: ToolCallRepair.sanitizeForHistory(tc.arguments)
                )
            }
            subHistory.append(ChatMessage(role: .assistant, content: turnText, status: .completed, toolCalls: turnCalls))

            for subCall in turnCalls {
                executedToolsLog.append(subCall.name)
                step.summary = "\(targetBot.name) ejecutando \(subCall.name)…"
                continuation.yield(.stepUpdated(step))

                let subOutput = await Self.executeSingleToolCall(
                    call: subCall,
                    engine: engine,
                    registry: botRegistry,
                    broker: broker,
                    persona: targetBot,
                    availableBots: [],
                    knowledgeRepository: knowledgeRepository,
                    preferences: preferences,
                    autoApproveWorkspacePath: nil,
                    continuation: continuation
                )
                subHistory.append(ChatMessage(role: .tool, content: subOutput, toolCallID: subCall.id, toolName: subCall.name))
            }
        }

        let toolsBadge = executedToolsLog.isEmpty ? "" : " · \(executedToolsLog.count) herramienta(s)"
        step.summary = "\(targetBot.name) (\(targetBot.effectiveBadgeLabel)) listo\(toolsBadge)"
        let cleanReport = finalReport.isEmpty ? "_El Bot \(targetBot.name) completó sus pasos sin resumen textual adicional._" : finalReport
        return """
        ### Informe de \(targetBot.name) (\(targetBot.effectiveBadgeLabel))
        \(cleanReport)
        """
    }

    // MARK: - Parallel Multi-Agent Swarm Runner (`swarm_delegate` over Shared Metal Slots)

    private struct SwarmSpec: Sendable {
        let index: Int
        let role: String
        let task: String
    }

    private actor SwarmProgressTracker {
        private var step: AgentToolStep
        private let total: Int
        private let roles: [String]
        private var statuses: [Int: String] = [:]
        private var reports: [Int: String] = [:]
        private let continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation

        init(
            step: AgentToolStep,
            specs: [SwarmSpec],
            continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
        ) {
            self.step = step
            self.total = specs.count
            self.roles = specs.map(\.role)
            for s in specs { statuses[s.index] = "⏳ \(s.role): trabajando…" }
            self.continuation = continuation
        }

        func markStarted() {
            emit()
        }

        func recordCompletion(index: Int, role: String, answer: String) {
            let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            let oneLine = clean.replacingOccurrences(of: "\n", with: " ").prefix(90)
            statuses[index] = "✓ \(role): \(oneLine)\(clean.count > 90 ? "…" : "")"
            reports[index] = clean.isEmpty ? "_Sin hallazgos reportados._" : clean
            emit()
        }

        private func emit() {
            let doneCount = reports.count
            step.summary = "En paralelo (\(doneCount)/\(total) listos) · \(roles.prefix(3).joined(separator: " · "))"
            step.output = (0..<total).compactMap { statuses[$0] }.joined(separator: "\n")
            continuation.yield(.stepUpdated(step))
        }

        func finalize() -> (updatedStep: AgentToolStep, orderedReports: [(role: String, body: String)]) {
            step.summary = "\(reports.count)/\(total) agentes completados · \(roles.prefix(3).joined(separator: " · "))"
            let ordered = (0..<total).map { idx in
                (role: roles[idx], body: reports[idx] ?? "_Sin respuesta._")
            }
            step.output = ordered.map { "[\($0.role)]\n\($0.body)" }.joined(separator: "\n\n---\n")
            return (step, ordered)
        }
    }

    private static func executeSwarmTeam(
        arguments: [String: Any],
        step: inout AgentToolStep,
        engine: any LLMEngine,
        registry: ToolRegistry,
        persona: AgentPersona,
        preferences: GenerationPreferences,
        continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
    ) async throws -> String {
        let teamGoal = (arguments["team_goal"] as? String) ?? "Objetivo en equipo"
        var specs: [SwarmSpec] = []
        if let dicts = arguments["agents"] as? [[String: Any]] {
            for (idx, item) in dicts.prefix(10).enumerated() {
                let role = ((item["role"] as? String) ?? "Agente \(idx + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                let task = ((item["task"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !task.isEmpty {
                    specs.append(SwarmSpec(index: specs.count, role: role.isEmpty ? "Agente \(idx + 1)" : role, task: task))
                }
            }
        } else if let strings = arguments["agents"] as? [String] {
            for (idx, raw) in strings.prefix(10).enumerated() where !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                specs.append(SwarmSpec(index: specs.count, role: "Agente \(idx + 1)", task: raw))
            }
        }
        guard !specs.isEmpty else {
            return "Error: `agents` debe incluir al menos un agente con `role` y `task`."
        }

        let safeWorkerTools: Set<String> = [
            "fs_outline", "fs_list", "fs_read", "fs_search",
            "knowledge_search", "memory_search", "web_search", "web_fetch", "mail_inspect"
        ]
        let workerToolDefs = registry.definitions.filter { safeWorkerTools.contains($0.function.name) }
        let tracker = SwarmProgressTracker(step: step, specs: specs, continuation: continuation)
        await tracker.markStarted()

        let maxConcurrent = min(4, specs.count)
        let workerMaxTokens = min(preferences.effectiveMaxTokens, 1024)

        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextToLaunch = 0

            func spawnWorker(_ spec: SwarmSpec) {
                group.addTask {
                    let workerSystem = """
                    Eres "\(spec.role)", miembro especializado de un equipo paralelo de LocalMind trabajando en: "\(teamGoal)".
                    Ejecuta únicamente tu misión asignada con rigor, concisión y datos reales. Si necesitas inspeccionar archivos, libros o la web, usa tus herramientas de lectura/búsqueda.
                    \(persona.id == AgentPersona.superExpertID ? "" : persona.systemInstructions)
                    \(preferences.promptDirective)
                    """
                    var workerHistory: [ChatMessage] = [
                        ChatMessage(role: .system, content: workerSystem),
                        ChatMessage(role: .user, content: spec.task),
                    ]

                    var finalAnswer = ""
                    for subStep in 0..<3 {
                        if Task.isCancelled { throw CancellationError() }
                        var subContent = ""
                        var subCalls: [ToolCallRequest] = []
                        let subParams = ChatCompletionParameters(
                            temperature: preferences.effectiveTemperature,
                            maxTokens: workerMaxTokens,
                            tools: subStep < 2 ? workerToolDefs : [],
                            enableThinking: preferences.thinkingEnabled,
                            cachePrompt: true
                        )
                        for try await ev in engine.chat(messages: workerHistory, parameters: subParams) {
                            switch ev {
                            case .contentDelta(let d): subContent += d
                            case .toolCalls(let calls): subCalls.append(contentsOf: calls)
                            case .failed(let msg): throw EngineError.aborted(msg)
                            default: break
                            }
                        }
                        if subCalls.isEmpty && subContent.contains("<tool_call>") {
                            let ext = ToolCallRepair.extractInlineToolCalls(from: subContent)
                            if !ext.calls.isEmpty {
                                subContent = ext.cleanedContent
                                subCalls = ext.calls
                            }
                        }
                        if subCalls.isEmpty {
                            finalAnswer = subContent.trimmingCharacters(in: .whitespacesAndNewlines)
                            break
                        }
                        workerHistory.append(ChatMessage(role: .assistant, content: subContent, status: .completed, toolCalls: subCalls))
                        for c in subCalls {
                            let out: String
                            if let tool = registry.tool(named: c.name),
                               safeWorkerTools.contains(c.name),
                               let args = try? ToolCallRepair.parseArguments(c.arguments) {
                                out = (try? await tool.execute(arguments: args)) ?? "Error ejecutando \(c.name)"
                            } else {
                                out = "Herramienta reservada al agente principal."
                            }
                            workerHistory.append(ChatMessage(role: .tool, content: out, toolCallID: c.id, toolName: c.name))
                        }
                    }
                    await tracker.recordCompletion(index: spec.index, role: spec.role, answer: finalAnswer)
                }
            }

            while nextToLaunch < maxConcurrent {
                spawnWorker(specs[nextToLaunch])
                nextToLaunch += 1
            }

            while try await group.next() != nil {
                if nextToLaunch < specs.count {
                    spawnWorker(specs[nextToLaunch])
                    nextToLaunch += 1
                }
            }
        }

        let finalized = await tracker.finalize()
        step = finalized.updatedStep
        let merged = finalized.orderedReports
            .map { "### Informe de \($0.role)\n\($0.body)" }
            .joined(separator: "\n\n")

        return """
        Equipo paralelo completado (\(specs.count) agentes ejecutados sobre pesos compartidos para "\(teamGoal)"):

        \(merged)

        Sintetiza, contrasta e integra estos aportes para entregarle al usuario un resultado final cohesivo y accionable.
        """
    }

    // MARK: - Parallel Swarm Dataset Classifier (`swarm_classify_dataset` over Shared Metal Slots)

    private struct DatasetBatchItem: Sendable {
        let globalIndex: Int
        let compactLine: String
        let isProtected: Bool
        let rawTextForFallback: String
        let echoKey: String
    }

    private struct DatasetItemVerdict: Sendable {
        let globalIndex: Int
        let category: String
        let reason: String
    }

    private actor DatasetClassifyTracker {
        private var step: AgentToolStep
        private let totalAIItems: Int
        private var completedAIItems: Int = 0
        private let continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation

        init(
            step: AgentToolStep,
            totalAIItems: Int,
            continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
        ) {
            self.step = step
            self.totalAIItems = totalAIItems
            self.continuation = continuation
        }

        func recordBatchDone(count: Int) {
            completedAIItems += count
            step.summary = "Swarm clasificando en paralelo (\(min(completedAIItems, totalAIItems))/\(totalAIItems) analizados)…"
            continuation.yield(.stepUpdated(step))
        }

        func currentStep() -> AgentToolStep { step }
    }

    /// Reusable standalone entry point so deterministic Workflows can invoke the exact same parallel Metal classifier + Safety Guardian.
    static func runSwarmDatasetClassifierStandalone(
        arguments: [String: Any],
        engine: any LLMEngine
    ) async throws -> String {
        var dummyStep = AgentToolStep(
            toolCallID: "workflow_swarm",
            toolName: "swarm_classify_dataset",
            argumentsJSON: "{}"
        )
        let (_, continuation) = AsyncThrowingStream<AgentTurnEvent, Error>.makeStream()
        defer { continuation.finish() }
        return try await executeSwarmDatasetClassifier(
            arguments: arguments,
            step: &dummyStep,
            engine: engine,
            continuation: continuation
        )
    }

    private static func executeSwarmDatasetClassifier(
        arguments: [String: Any],
        step: inout AgentToolStep,
        engine: any LLMEngine,
        continuation: AsyncThrowingStream<AgentTurnEvent, Error>.Continuation
    ) async throws -> String {
        let rawPath = ((arguments["dataset_path"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return "Error: Especifica `dataset_path`."
        }
        let expandedPath = BuiltInTools.expandPath(rawPath)
        let fileURL = URL(fileURLWithPath: expandedPath)
        guard FileManager.default.fileExists(atPath: expandedPath) else {
            return "Error: No existe el archivo JSON en '\(expandedPath)'. Ejecuta primero la herramienta que genera el dataset (ej. `mail_inspect`)."
        }

        let rawCategories: [String]
        if let arr = arguments["categories"] as? [String], !arr.isEmpty {
            rawCategories = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } else {
            rawCategories = ["BASURA", "PUBLICIDAD", "INTERESANTE", "PROTEGER"]
        }
        guard !rawCategories.isEmpty else {
            return "Error: `categories` no puede estar vacío."
        }

        let criteria = ((arguments["criteria"] as? String) ?? "Clasifica con rigor cada elemento en su categoría más adecuada y explica brevemente por qué.").trimmingCharacters(in: .whitespacesAndNewlines)
        let maxAIItems = min(max((arguments["max_items"] as? Int) ?? 125, 25), 250)

        let rawData = try Data(contentsOf: fileURL)
        guard var rootDict = (try JSONSerialization.jsonObject(with: rawData)) as? [String: Any] else {
            return "Error: El archivo '\(expandedPath)' no es un objeto JSON válido."
        }

        // Locate target array (`items_key` or largest array of objects)
        let requestedKey = (arguments["items_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedKey: String? = nil
        if let rk = requestedKey, !rk.isEmpty, rootDict[rk] is [[String: Any]] {
            resolvedKey = rk
        } else {
            var bestCount = -1
            for (k, v) in rootDict {
                if let arr = v as? [[String: Any]], arr.count > bestCount {
                    bestCount = arr.count
                    resolvedKey = k
                }
            }
        }
        guard let targetKey = resolvedKey, var items = rootDict[targetKey] as? [[String: Any]], !items.isEmpty else {
            return "Error: No se encontró un arreglo de objetos dentro de '\(expandedPath)'."
        }

        // Build Sendable descriptors before parallel task group
        let aiLimit = min(items.count, maxAIItems)
        var sendableItems: [DatasetBatchItem] = []
        sendableItems.reserveCapacity(items.count)

        for (idx, item) in items.enumerated() {
            let name = (item["name"] as? String) ?? (item["title"] as? String) ?? (item["sender"] as? String) ?? ""
            let email = (item["email"] as? String) ?? (item["source"] as? String) ?? ""
            let countVal = (item["count"] as? Int) ?? 1
            let samples = (item["sample_subjects"] as? [String])?.joined(separator: " | ")
                ?? (item["summary"] as? String)
                ?? (item["content"] as? String)
                ?? ""
            let isProt = (item["protected"] as? Bool) ?? false
            let protTag = isProt ? " [PROTEGIDO=true]" : ""
            let line = "\(name) <\(email)> | vol=\(countVal)\(protTag) | muestra: \(String(samples.prefix(150)))"
            let keySource = !email.isEmpty ? email : (!name.isEmpty ? name : "item-\(idx)")
            let echoKey = String(keySource.prefix(48)).lowercased()
            sendableItems.append(
                DatasetBatchItem(
                    globalIndex: idx,
                    compactLine: line,
                    isProtected: isProt,
                    rawTextForFallback: "\(name) \(email) \(samples)".lowercased(),
                    echoKey: echoKey
                )
            )
        }

        // Partition `0..<aiLimit` into batches of 25 items and run up to 3 batches in parallel across Metal slots!
        let batchSize = 12
        var batches: [[DatasetBatchItem]] = []
        var cursor = 0
        while cursor < aiLimit {
            let end = min(cursor + batchSize, aiLimit)
            batches.append(Array(sendableItems[cursor..<end]))
            cursor = end
        }

        let tracker = DatasetClassifyTracker(step: step, totalAIItems: aiLimit, continuation: continuation)
        step.summary = "Swarm clasificando \(aiLimit) ítems en \(batches.count) lotes paralelos…"
        continuation.yield(.stepUpdated(step))

        let allowedCategories = rawCategories
        let protectCategory = Self.findMatchingCategory(in: allowedCategories, hints: ["proteger", "protect", "resguardar", "seguro"])
        let interestCategory = Self.findMatchingCategory(in: allowedCategories, hints: ["interesante", "interest", "importante", "lectura"])
        let promoCategory = Self.findMatchingCategory(in: allowedCategories, hints: ["publicidad", "promo", "newsletter", "marketing"])
        let trashCategory = Self.findMatchingCategory(in: allowedCategories, hints: ["basura", "spam", "trash", "alerta"])

        var verdictsByIndex: [Int: DatasetItemVerdict] = [:]
        let maxConcurrent = min(3, max(1, batches.count))

        try await withThrowingTaskGroup(of: [DatasetItemVerdict].self) { group in
            var nextBatchIdx = 0

            func launchBatch(_ batch: [DatasetBatchItem]) {
                group.addTask {
                    let listing = batch.enumerated().map { localIdx, b in
                        "\(localIdx)|\(b.compactLine)"
                    }.joined(separator: "\n")

                    let sysPrompt = """
                    Eres un agente clasificador paralelo de alta precisión en LocalMind.
                    Responde ÚNICAMENTE con un arreglo JSON válido (sin markdown extra ni explicaciones fuera del JSON).
                    Categorías exactas permitidas (usa el texto EXACTO): \(allowedCategories.joined(separator: ", ")).
                    Criterio: \(criteria)
                    Formato estricto de salida — un objeto por CADA línea de entrada, en el mismo orden:
                    [{"i":0,"k":"llave-exacta","category":"\(allowedCategories[0])","reason":"motivo breve de 4-8 palabras sobre ESA fila"}, ...]
                    REGLA CRÍTICA DE ALINEACIÓN: en `k` copia EXACTAMENTE el email que aparece entre <...> en esa línea (o el nombre si no hay email), en minúsculas. El `reason` debe describir los asuntos de muestra de ESA misma fila, nunca los de otra.
                    """
                    let userPrompt = "Clasifica los siguientes \(batch.count) elementos (índices 0 a \(batch.count - 1)):\n\(listing)"

                    var rawReply = ""
                    let params = ChatCompletionParameters(
                        temperature: 0.1,
                        maxTokens: 1_800,
                        tools: [],
                        enableThinking: false,
                        cachePrompt: false
                    )
                    for try await ev in engine.chat(
                        messages: [
                            ChatMessage(role: .system, content: sysPrompt),
                            ChatMessage(role: .user, content: userPrompt),
                        ],
                        parameters: params
                    ) {
                        if case .contentDelta(let d) = ev {
                            rawReply += d
                        }
                    }

                    let parsed = Self.parseBatchClassificationJSON(
                        rawReply: rawReply,
                        batch: batch,
                        allowedCategories: allowedCategories,
                        protectCategory: protectCategory,
                        interestCategory: interestCategory,
                        promoCategory: promoCategory,
                        trashCategory: trashCategory
                    )
                    await tracker.recordBatchDone(count: batch.count)
                    return parsed
                }
            }

            while nextBatchIdx < maxConcurrent {
                launchBatch(batches[nextBatchIdx])
                nextBatchIdx += 1
            }

            while let batchVerdicts = try await group.next() {
                for v in batchVerdicts {
                    verdictsByIndex[v.globalIndex] = v
                }
                if nextBatchIdx < batches.count {
                    launchBatch(batches[nextBatchIdx])
                    nextBatchIdx += 1
                }
            }
        }

        step = await tracker.currentStep()

        // Ensure 100% of ALL items in `items` (including tail `aiLimit..<items.count`) get a valid `category` and `reason` (0 `Undefined`!)
        var categoryTotals: [String: [String: Any]] = [:]
        for cat in allowedCategories {
            categoryTotals[cat] = ["items": 0, "count": 0, "unread": 0, "mb": 0.0]
        }

        for idx in items.indices {
            let verdict: DatasetItemVerdict
            if let existing = verdictsByIndex[idx] {
                verdict = existing
            } else {
                verdict = Self.fallbackVerdict(
                    for: sendableItems[idx],
                    allowedCategories: allowedCategories,
                    protectCategory: protectCategory,
                    interestCategory: interestCategory,
                    promoCategory: promoCategory,
                    trashCategory: trashCategory
                )
            }
            items[idx]["category"] = verdict.category
            items[idx]["reason"] = verdict.reason

            let itemCount = (items[idx]["count"] as? Int) ?? 1
            let itemUnread = (items[idx]["unread"] as? Int) ?? 0
            let itemMB = (items[idx]["mb"] as? Double) ?? 0.0
            var bucket = categoryTotals[verdict.category] ?? ["items": 0, "count": 0, "unread": 0, "mb": 0.0]
            bucket["items"] = ((bucket["items"] as? Int) ?? 0) + 1
            bucket["count"] = ((bucket["count"] as? Int) ?? 0) + itemCount
            bucket["unread"] = ((bucket["unread"] as? Int) ?? 0) + itemUnread
            bucket["mb"] = (((bucket["mb"] as? Double) ?? 0.0) + itemMB * 100.0 / 100.0)
            categoryTotals[verdict.category] = bucket
        }

        for cat in categoryTotals.keys {
            if let mb = categoryTotals[cat]?["mb"] as? Double {
                categoryTotals[cat]?["mb"] = (mb * 100.0).rounded() / 100.0
            }
        }

        rootDict[targetKey] = items
        rootDict["categories"] = allowedCategories
        rootDict["category_totals"] = categoryTotals

        let updatedData = try JSONSerialization.data(withJSONObject: rootDict, options: [.sortedKeys])
        try updatedData.write(to: fileURL, options: .atomic)

        step.summary = "\(items.count) filas clasificadas → [\(allowedCategories.joined(separator: " · "))]"

        let summaryLines: [String] = allowedCategories.map { cat in
            let b = categoryTotals[cat] ?? [:]
            let nItems = (b["items"] as? Int) ?? 0
            let nMsgs = (b["count"] as? Int) ?? 0
            let nUnread = (b["unread"] as? Int) ?? 0
            let mb = (b["mb"] as? Double) ?? 0.0
            return "• \(cat): \(nItems) remitentes/filas · \(nMsgs) msgs (\(nUnread) sin leer · \(String(format: "%.1f MB", mb)))"
        }

        let sampleKeys = items.first.map { Array($0.keys).sorted().joined(separator: ", ") } ?? ""
        return """
        Clasificación paralela Swarm completada sobre '\(expandedPath)' (\(items.count) filas enriquecidas, 0 filas sin categoría):
        \(summaryLines.joined(separator: "\n"))

        CONTRATO EXACTO DE `window.__DATASET__` PARA `artifact_create(title, html, dataset_path: "\(expandedPath)")`:
        - Raíz: `total_messages` (número), `total_unread` (número), `total_mb` (número), `unique_senders` (número), `categories` (\(allowedCategories)), `category_totals` (`{ "CAT": { items, count, unread, mb } }`), `accounts` (`[{ name, count, unread }]`).
        - Arreglo `\(targetKey)` (claves exactas de cada fila: `\(sampleKeys)`):
          • `s.rank` (número), `s.name` (nombre limpio), `s.email` (correo), `s.count` (mensajes), `s.unread` (sin leer), `s.mb` (peso MB)
          • `s.category` → SIEMPRE uno de estos strings exactos: \(allowedCategories.map { "\"\($0)\"" }.joined(separator: ", "))
          • `s.reason` → motivo breve clasificado por IA
          • `s.sample_subjects` → arreglo de asuntos de muestra
        IMPORTANTE EN TU JS: Usa exactamente esos strings (\(allowedCategories.map { "\"\($0)\"" }.joined(separator: ", "))) en tus botones `data-filter` para que el filtrado por pestaña coincida al 100% con `s.category`.
        """
    }

    private static func findMatchingCategory(in categories: [String], hints: [String]) -> String? {
        for cat in categories {
            let low = cat.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            if hints.contains(where: { low.contains($0) }) {
                return cat
            }
        }
        return nil
    }

    private static func normalizeCategory(_ raw: String, allowed: [String]) -> String? {
        let clean = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for cat in allowed {
            let normCat = cat.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            if clean == normCat || clean.contains(normCat) || normCat.contains(clean) {
                return cat
            }
        }
        return nil
    }

    private static func parseBatchClassificationJSON(
        rawReply: String,
        batch: [DatasetBatchItem],
        allowedCategories: [String],
        protectCategory: String?,
        interestCategory: String?,
        promoCategory: String?,
        trashCategory: String?
    ) -> [DatasetItemVerdict] {
        var text = rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let firstBracket = text.firstIndex(of: "["), let lastBracket = text.lastIndex(of: "]"), firstBracket < lastBracket {
            text = String(text[firstBracket...lastBracket])
        } else {
            text = ToolCallRepair.repairJSONString(text)
        }

        var parsedArray: [[String: Any]] = []
        if let data = text.data(using: .utf8) {
            if let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                parsedArray = arr
            } else if let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                for v in dict.values {
                    if let arr = v as? [[String: Any]] {
                        parsedArray = arr
                        break
                    }
                }
            }
        }

        // Row-key alignment map: the model echoes each row's exact key (email/name) in `k`,
        // so verdicts bind to the correct row even if indices drift in small-model output.
        var keyToLocalIdx: [String: Int] = [:]
        for (localIdx, item) in batch.enumerated() {
            keyToLocalIdx[item.echoKey] = localIdx
        }

        var byLocalIdx: [Int: (cat: String, reason: String)] = [:]
        for entry in parsedArray {
            let numericIdx = (entry["i"] as? Int) ?? (entry["idx"] as? Int) ?? (entry["index"] as? Int)
            let echoRaw = ((entry["k"] as? String) ?? (entry["key"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let keyIdx: Int? = echoRaw.isEmpty ? nil : keyToLocalIdx[String(echoRaw.prefix(48))]
            let idx = keyIdx ?? numericIdx
            let rawCat = (entry["category"] as? String) ?? (entry["cat"] as? String) ?? ""
            let reason = ((entry["reason"] as? String) ?? (entry["why"] as? String) ?? "Clasificado por Swarm local")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx, idx >= 0, idx < batch.count, byLocalIdx[idx] == nil,
               let matched = normalizeCategory(rawCat, allowed: allowedCategories) {
                byLocalIdx[idx] = (matched, reason.isEmpty ? "Clasificado por Swarm local" : reason)
            }
        }

        return batch.enumerated().map { localIdx, item in
            if let hit = byLocalIdx[localIdx] {
                // Safety Guardian override: protected financial/security senders can never be labeled trash/promo!
                if item.isProtected, let prot = protectCategory,
                   (hit.cat == trashCategory || hit.cat == promoCategory) {
                    return DatasetItemVerdict(
                        globalIndex: item.globalIndex,
                        category: prot,
                        reason: "Resguardado por Guardián Financiero/Seguridad"
                    )
                }
                return DatasetItemVerdict(globalIndex: item.globalIndex, category: hit.cat, reason: hit.reason)
            }
            return fallbackVerdict(
                for: item,
                allowedCategories: allowedCategories,
                protectCategory: protectCategory,
                interestCategory: interestCategory,
                promoCategory: promoCategory,
                trashCategory: trashCategory
            )
        }
    }

    private static func fallbackVerdict(
        for item: DatasetBatchItem,
        allowedCategories: [String],
        protectCategory: String?,
        interestCategory: String?,
        promoCategory: String?,
        trashCategory: String?
    ) -> DatasetItemVerdict {
        let t = item.rawTextForFallback
        if item.isProtected, let prot = protectCategory {
            return DatasetItemVerdict(globalIndex: item.globalIndex, category: prot, reason: "Resguardo financiero, seguridad o institucional")
        }
        let protectSignals = ["banco", "pse", "factura", "extracto", "transferencia", "comprobante", "dian", "salud", "clinica", "colegio", "universidad", "nequi", "bbva", "davivienda"]
        if let prot = protectCategory, protectSignals.contains(where: { t.contains($0) }) {
            return DatasetItemVerdict(globalIndex: item.globalIndex, category: prot, reason: "Pagos, banca, impuestos, salud o educación")
        }
        let interestSignals = ["substack", "beehiiv", "github", "apple", "rhema", "ai ", " ia ", "openai", "claude", "xcode", "swift", "medium"]
        if let inter = interestCategory, interestSignals.contains(where: { t.contains($0) }) {
            return DatasetItemVerdict(globalIndex: item.globalIndex, category: inter, reason: "Lectura técnica, IA o desarrollo")
        }
        let trashSignals = ["no-reply", "noreply", "security alert", "verification code", "codigo de verificacion", "notificacion automatica"]
        if let tr = trashCategory, trashSignals.contains(where: { t.contains($0) }) {
            return DatasetItemVerdict(globalIndex: item.globalIndex, category: tr, reason: "Alerta automática o notificación caducada")
        }
        if let pr = promoCategory {
            return DatasetItemVerdict(globalIndex: item.globalIndex, category: pr, reason: "Envío masivo o boletín comercial")
        }
        return DatasetItemVerdict(globalIndex: item.globalIndex, category: allowedCategories[0], reason: "Clasificación complementaria")
    }

    private static func ensureSystemPrompt(in history: [ChatMessage]) -> [ChatMessage] {
        if history.contains(where: { $0.role == .system }) {
            return history
        }
        return [ChatMessage(role: .system, content: defaultSystemPrompt)] + history
    }
}

// MARK: - Harness v2 Session Guard (Read-before-Edit, Freshness, Event Reminders, Completion Gate)

public struct HarnessSessionGuard: Sendable {
    public static let codeFileExtensions: Set<String> = [
        "swift", "html", "htm", "css", "js", "mjs", "cjs", "ts", "tsx", "jsx",
        "py", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp", "rb", "php", "json", "yaml", "yml"
    ]
    public static let webFileExtensions: Set<String> = [
        "html", "htm", "css", "js", "mjs", "ts", "tsx", "jsx"
    ]

    private var filesReadAtMtime: [String: Date] = [:]
    public private(set) var modifiedCodeFiles: Set<String> = []
    public private(set) var verifiedAfterLastEdit: Bool = true
    public private(set) var editsSinceLastVerify: Int = 0
    public private(set) var totalCodeEdits: Int = 0
    public var needsCompletionVerification: Bool {
        !modifiedCodeFiles.isEmpty && !verifiedAfterLastEdit
    }
    private var consecutiveErrorsByTool: [String: Int] = [:]
    private var completionGateTriggers: Int = 0

    public init() {}

    /// Enforces Read-before-Edit & disk mtime freshness before `fs_edit` / `code_patch`.
    public func checkReadBeforeEdit(toolName: String, resolvedPath: String?) -> String? {
        guard toolName == "fs_edit" || toolName == "code_patch",
              let path = resolvedPath,
              FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        let fileName = (path as NSString).lastPathComponent
        guard let recordedMtime = filesReadAtMtime[path] else {
            return "[Harness · Read-before-Edit] Aún no has leído '\(fileName)' en este turno. Llama primero a `fs_read(path: \"\(path)\")` para ver el contenido exacto antes de editarlo."
        }

        if let diskMtime = Self.fileModificationDate(atPath: path),
           diskMtime.timeIntervalSince(recordedMtime) > 1.0 {
            return "[Harness · Archivo modificado en disco] '\(fileName)' cambió en disco desde tu última lectura. Vuelve a leerlo con `fs_read(path: \"\(path)\")` antes de aplicar la edición."
        }
        return nil
    }

    /// Updates session state after a tool executes and returns an optional 1-line Event-Driven Reminder.
    @discardableResult
    public mutating func recordToolOutcome(
        toolName: String,
        resolvedPath: String?,
        output: String
    ) -> String? {
        let lowerOut = output.lowercased()
        let harnessRejectedEdit = lowerOut.hasPrefix("[harness · read-before-edit]")
            || lowerOut.hasPrefix("[harness · archivo modificado")
        let isError = lowerOut.hasPrefix("error:")
            || lowerOut.hasPrefix("error recuperable:")
            || lowerOut.contains("error al ")
            || harnessRejectedEdit

        if isError {
            consecutiveErrorsByTool[toolName, default: 0] += 1
        } else {
            consecutiveErrorsByTool[toolName] = 0
        }

        if !isError, let path = resolvedPath {
            if toolName == "fs_read" {
                filesReadAtMtime[path] = Self.fileModificationDate(atPath: path) ?? Date()
            } else if toolName == "fs_write" || toolName == "fs_edit" || toolName == "code_patch" {
                filesReadAtMtime[path] = Self.fileModificationDate(atPath: path) ?? Date()
                let ext = (path as NSString).pathExtension.lowercased()
                if Self.codeFileExtensions.contains(ext) {
                    modifiedCodeFiles.insert(path)
                    verifiedAfterLastEdit = false
                    editsSinceLastVerify += 1
                    totalCodeEdits += 1
                }
            }
        }

        if !isError {
            if toolName == "code_verify" {
                let verifyFailed = lowerOut.contains("❌")
                    || lowerOut.contains("falló")
                    || lowerOut.contains("failed")
                    || lowerOut.contains("error:")
                    || (lowerOut.contains("exit code") && !lowerOut.contains("exit code: 0") && !lowerOut.contains("exit code 0"))
                if !verifyFailed {
                    verifiedAfterLastEdit = true
                    editsSinceLastVerify = 0
                }
            } else if toolName == "web_preview_inspect" {
                let previewHasErrors = lowerOut.contains("console.error")
                    || lowerOut.contains("errores js (")
                    || lowerOut.contains("imágenes rotas (")
                if !previewHasErrors {
                    verifiedAfterLastEdit = true
                    editsSinceLastVerify = 0
                }
            }
        }

        // Event-Driven Reminders (1 line, high signal, zero noise)
        if let errCount = consecutiveErrorsByTool[toolName], errCount >= 2 {
            return "[Harness · Recordatorio] `\(toolName)` falló \(errCount) veces seguidas. Cambia de hipótesis o inspecciona las líneas exactas con `fs_search` / `fs_read` en vez de repetir el mismo intento."
        }
        if editsSinceLastVerify >= 3 {
            editsSinceLastVerify = 0
            return "[Harness · Recordatorio] Llevas 3 ediciones de código seguidas sin verificar. Ejecuta `code_verify` (y `web_preview_inspect` si editaste web) ahora para atrapar errores temprano."
        }
        return nil
    }

    /// Completion Gate: intercepts premature final answers ONCE when code/web files were modified without verification.
    public mutating func completionGatePromptIfNeeded(
        toolsEnabled: Bool,
        hasVerifyTool: Bool,
        hasWebInspectTool: Bool,
        iteration: Int,
        maxIterations: Int
    ) -> String? {
        guard toolsEnabled,
              hasVerifyTool,
              completionGateTriggers == 0,
              !modifiedCodeFiles.isEmpty,
              !verifiedAfterLastEdit,
              iteration < (maxIterations - 2) else {
            return nil
        }

        completionGateTriggers += 1
        let names = modifiedCodeFiles.prefix(4).map { ($0 as NSString).lastPathComponent }.sorted().joined(separator: ", ")
        let hasWebFiles = modifiedCodeFiles.contains { Self.webFileExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        let webHint = (hasWebFiles && hasWebInspectTool)
            ? " y `web_preview_inspect` para comprobar visualmente la página y la consola JS"
            : ""
        return "[Harness · Completion Gate] Modificaste código (\(names)) pero aún no lo has verificado tras el último cambio. Ejecuta `code_verify`\(webHint) ahora, corrige cualquier fallo que aparezca y luego entrega tu respuesta final al usuario."
    }

    private static func fileModificationDate(atPath path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    }
}
