import Foundation
import CoreDomain
import PersistenceStore
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

// MARK: - Live Progress Events

public enum WorkflowRunEvent: Sendable {
    case stepStarted(index: Int, total: Int, step: WorkflowStep)
    case stepCompleted(index: Int, total: Int, log: WorkflowStepLog)
    case finished(WorkflowRunRecord)
}

// MARK: - Deterministic Workflow Runner

public struct WorkflowRunner: Sendable {
    public let engine: any LLMEngine
    public let registry: ToolRegistry
    public let availableBots: [AgentPersona]
    public let workflowRepository: WorkflowRepository?
    public let autoOpenArtifacts: Bool

    public init(
        engine: any LLMEngine,
        registry: ToolRegistry = ToolRegistry(),
        availableBots: [AgentPersona] = AgentPersona.starterTeam,
        workflowRepository: WorkflowRepository? = nil,
        autoOpenArtifacts: Bool = true
    ) {
        self.engine = engine
        self.registry = registry
        self.availableBots = availableBots
        self.workflowRepository = workflowRepository
        self.autoOpenArtifacts = autoOpenArtifacts
    }

    public static func todayStamp(_ now: Date = .init()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es_ES")
        df.timeZone = .current
        df.dateFormat = "EEEE, d 'de' MMMM 'de' yyyy"
        return df.string(from: now)
    }

    /// Replaces `{{today}}`, `{{input}}`, and `{{steps.<id>.output}}` placeholders deterministically.
    public static func renderTemplate(
        _ template: String,
        input: String,
        stepOutputs: [String: String],
        escapeForJSONString: Bool = false,
        now: Date = .init()
    ) -> String {
        func encode(_ val: String) -> String {
            guard escapeForJSONString else { return val }
            return val
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\t", with: "\\t")
        }

        var result = template
            .replacingOccurrences(of: "{{today}}", with: encode(todayStamp(now)))
            .replacingOccurrences(of: "{{input}}", with: encode(input))

        for (stepID, output) in stepOutputs {
            result = result.replacingOccurrences(of: "{{steps.\(stepID).output}}", with: encode(output))
        }
        return result
    }

    /// Executes a JavaScript snippet deterministically via JavaScriptCore with `input` and `steps` injected.
    public static func executeJSCode(source: String, input: String, stepOutputs: [String: String]) -> (ok: Bool, output: String) {
        #if canImport(JavaScriptCore)
        guard let ctx = JSContext() else {
            return (false, "No se pudo inicializar JavaScriptCore.")
        }
        var caughtError: String?
        ctx.exceptionHandler = { _, exc in
            caughtError = exc?.toString() ?? "Error de JavaScript"
        }
        ctx.setObject(input, forKeyedSubscript: "input" as NSString)
        ctx.setObject(stepOutputs, forKeyedSubscript: "steps" as NSString)

        let evalResult = ctx.evaluateScript(source)
        if let err = caughtError {
            return (false, "Error JS: \(err)")
        }

        // If user defined `function run(input, steps)`, invoke it cleanly.
        if let runFn = ctx.objectForKeyedSubscript("run"), !runFn.isUndefined, !runFn.isNull {
            let called = runFn.call(withArguments: [input, stepOutputs])
            if let err = caughtError {
                return (false, "Error en run(): \(err)")
            }
            return (true, stringifyJSValue(called))
        }
        return (true, stringifyJSValue(evalResult))
        #else
        return (false, "JavaScriptCore no disponible en esta plataforma.")
        #endif
    }

    #if canImport(JavaScriptCore)
    private static func stringifyJSValue(_ value: JSValue?) -> String {
        guard let value, !value.isUndefined, !value.isNull else { return "" }
        if value.isString { return value.toString() ?? "" }
        if value.isObject, let obj = value.toObject(), JSONSerialization.isValidJSONObject(obj),
           let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return value.toString() ?? ""
    }
    #endif

    /// Streams step-by-step deterministic execution of `workflow` and persists the resulting `WorkflowRunRecord`.
    public func run(
        workflow: WorkflowDefinition,
        input: String? = nil,
        allowRedTierTools: Bool = false
    ) -> AsyncThrowingStream<WorkflowRunEvent, Error> {
        let effectiveInput = (input?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? input!.trimmingCharacters(in: .whitespacesAndNewlines)
            : workflow.defaultInput

        let runner = self
        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                var record = WorkflowRunRecord(
                    workflowID: workflow.id,
                    workflowName: workflow.name,
                    startedAt: Date(),
                    status: .running
                )
                var outputsByStepID: [String: String] = [:]
                var lastOutput = ""
                var producedArtifactPath: String? = nil
                var overallFailed = false

                for (idx, step) in workflow.steps.enumerated() {
                    if Task.isCancelled {
                        record.status = .failed
                        record.finishedAt = Date()
                        record.finalOutput = "Cancelado por el usuario."
                        try? await runner.workflowRepository?.recordRun(record)
                        continuation.finish(throwing: CancellationError())
                        return
                    }

                    continuation.yield(.stepStarted(index: idx, total: workflow.steps.count, step: step))
                    let stepStart = Date()
                    let stepOutcome = await runner.executeStep(
                        step,
                        workflowTitle: workflow.name,
                        input: effectiveInput,
                        stepOutputs: outputsByStepID,
                        allowRedTierTools: allowRedTierTools
                    )
                    let durationMs = Int(Date().timeIntervalSince(stepStart) * 1000)

                    let log = WorkflowStepLog(
                        stepID: step.id,
                        stepName: step.name,
                        kind: step.kind,
                        status: stepOutcome.ok ? .completed : .failed,
                        output: stepOutcome.output,
                        durationMs: durationMs
                    )
                    record.stepLogs.append(log)
                    outputsByStepID[step.id] = stepOutcome.output
                    lastOutput = stepOutcome.output
                    if let art = stepOutcome.artifactPath {
                        producedArtifactPath = art
                    }
                    continuation.yield(.stepCompleted(index: idx, total: workflow.steps.count, log: log))

                    if !stepOutcome.ok && !step.continueOnError {
                        overallFailed = true
                        break
                    }
                }

                record.finishedAt = Date()
                record.status = overallFailed ? .failed : .completed
                record.finalOutput = lastOutput
                record.artifactPath = producedArtifactPath

                try? await runner.workflowRepository?.recordRun(record)
                continuation.yield(.finished(record))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func executeStep(
        _ step: WorkflowStep,
        workflowTitle: String,
        input: String,
        stepOutputs: [String: String],
        allowRedTierTools: Bool
    ) async -> (ok: Bool, output: String, artifactPath: String?) {
        switch step.kind {
        case .tool:
            let toolName = (step.toolName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !toolName.isEmpty else {
                return (false, "Error: el paso '\(step.name)' no tiene `toolName` configurado.", nil)
            }
            let renderedArgs = Self.renderTemplate(
                step.argumentsJSON ?? "{}",
                input: input,
                stepOutputs: stepOutputs,
                escapeForJSONString: true
            )
            let parsedArgs: [String: Any]
            do {
                parsedArgs = try ToolCallRepair.parseArguments(renderedArgs)
            } catch {
                return (false, "Error en JSON de argumentos de '\(toolName)': \(error.localizedDescription)", nil)
            }

            if toolName == "swarm_classify_dataset" {
                do {
                    let result = try await AgentLoopActor.runSwarmDatasetClassifierStandalone(
                        arguments: parsedArgs,
                        engine: engine
                    )
                    let failed = result.hasPrefix("Error:")
                    return (!failed, result, nil)
                } catch {
                    return (false, "Error ejecutando swarm_classify_dataset: \(error.localizedDescription)", nil)
                }
            }

            guard let tool = registry.tool(named: toolName) else {
                return (false, "Error: herramienta '\(toolName)' no encontrada.", nil)
            }
            if tool.descriptor.permissionTier == .redExplicitApproval && !allowRedTierTools {
                return (false, "Bloqueado por seguridad: '\(toolName)' requiere aprobación interactiva y no puede correr automáticamente en un Workflow sin confirmación.", nil)
            }

            do {
                let output = try await tool.execute(arguments: parsedArgs)
                let artPath = Self.extractArtifactPath(from: output)
                let isErr = output.hasPrefix("Error:") || output.hasPrefix("Error recuperable:")
                return (!isErr, output, artPath)
            } catch {
                return (false, "Error ejecutando '\(toolName)': \(error.localizedDescription)", nil)
            }

        case .llm:
            let prompt = Self.renderTemplate(step.promptTemplate ?? "", input: input, stepOutputs: stepOutputs)
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Error: el paso de IA '\(step.name)' tiene el prompt vacío.", nil)
            }
            let bot = step.botName.flatMap { name in
                availableBots.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            }
            let sysPrompt = bot.map {
                "Eres \($0.name). \($0.systemInstructions)\n\(AgentLoopActor.temporalAwarenessBlock())\nEntrega una respuesta clara, verificada y concisa."
            } ?? "Eres LocalMind ejecutando un paso de análisis en un Workflow determinista.\n\(AgentLoopActor.temporalAwarenessBlock())\nEntrega una respuesta clara, directa y basada únicamente en los datos proporcionados."

            do {
                var reply = ""
                let params = ChatCompletionParameters(
                    temperature: 0.25,
                    maxTokens: 2_560,
                    tools: [],
                    enableThinking: false,
                    cachePrompt: false
                )
                for try await ev in engine.chat(
                    messages: [
                        ChatMessage(role: .system, content: sysPrompt),
                        ChatMessage(role: .user, content: prompt),
                    ],
                    parameters: params
                ) {
                    if case .contentDelta(let d) = ev { reply += d }
                    if case .failed(let msg) = ev { return (false, "Error LLM: \(msg)", nil) }
                }
                let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                return (!trimmed.isEmpty, trimmed.isEmpty ? "El modelo no devolvió respuesta." : trimmed, nil)
            } catch {
                return (false, "Error LLM: \(error.localizedDescription)", nil)
            }

        case .code:
            let src = (step.codeSource ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty else {
                return (false, "Error: el paso de código JS '\(step.name)' está vacío.", nil)
            }
            let res = Self.executeJSCode(source: src, input: input, stepOutputs: stepOutputs)
            return (res.ok, res.output, nil)

        case .artifact:
            let rawSpec = Self.renderTemplate(step.promptTemplate ?? "", input: input, stepOutputs: stepOutputs)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let datasetPath = step.datasetPath.map {
                Self.renderTemplate($0, input: input, stepOutputs: stepOutputs).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let artifactTool = ArtifactCreateTool(autoOpenBrowser: autoOpenArtifacts)

            // If rawSpec is already HTML, feed directly into ArtifactCreateTool; otherwise have the LLM design it with automatic JS-judge self-healing!
            let isDirectHTML = rawSpec.lowercased().hasPrefix("<!doctype") || rawSpec.lowercased().hasPrefix("<html")
            if isDirectHTML {
                var args: [String: Any] = [
                    "title": workflowTitle,
                    "html": rawSpec,
                    "open_in_browser": autoOpenArtifacts,
                ]
                if let datasetPath, !datasetPath.isEmpty { args["dataset_path"] = datasetPath }
                do {
                    let out = try await artifactTool.execute(arguments: args)
                    let ok = out.contains("ARTIFACT_PATH:")
                    return (ok, out, Self.extractArtifactPath(from: out))
                } catch {
                    return (false, "Error creando Artifact: \(error.localizedDescription)", nil)
                }
            }

            // LLM designs HTML + JavaScriptCore judge verifies with up to 2 attempts
            var messages: [ChatMessage] = [
                ChatMessage(
                    role: .system,
                    content: "Eres un diseñador frontend experto. Responde ÚNICAMENTE con código HTML5 válido completo desde `<!DOCTYPE html>` hasta `</html>` sin texto adicional."
                ),
                ChatMessage(
                    role: .user,
                    content: rawSpec.isEmpty ? "Crea un dashboard dark-mode limpio para `window.__DATASET__`." : rawSpec
                ),
            ]

            for attempt in 0..<2 {
                var html = ""
                do {
                    let params = ChatCompletionParameters(
                        temperature: 0.2,
                        maxTokens: 6_144,
                        tools: [],
                        enableThinking: false,
                        cachePrompt: false
                    )
                    for try await ev in engine.chat(messages: messages, parameters: params) {
                        if case .contentDelta(let d) = ev { html += d }
                        if case .failed(let msg) = ev { return (false, "Error generando HTML: \(msg)", nil) }
                    }
                } catch {
                    return (false, "Error generando HTML: \(error.localizedDescription)", nil)
                }

                var args: [String: Any] = [
                    "title": workflowTitle,
                    "html": html,
                    "open_in_browser": autoOpenArtifacts,
                ]
                if let datasetPath, !datasetPath.isEmpty { args["dataset_path"] = datasetPath }

                do {
                    let out = try await artifactTool.execute(arguments: args)
                    if out.contains("ARTIFACT_PATH:") {
                        return (true, out, Self.extractArtifactPath(from: out))
                    }
                    // Self-heal if JS judge caught an error
                    if attempt == 0 {
                        messages.append(ChatMessage(role: .assistant, content: html))
                        messages.append(ChatMessage(role: .user, content: "El validador detectó este error:\n\(out)\nCorrige el HTML/JS y devuelve únicamente el HTML completo corregido."))
                    } else {
                        return (false, out, nil)
                    }
                } catch {
                    return (false, "Error en Artifact: \(error.localizedDescription)", nil)
                }
            }
            return (false, "No se pudo validar el Artifact tras reintentos.", nil)
        }
    }

    private static func extractArtifactPath(from output: String) -> String? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("ARTIFACT_PATH:") {
                let p = trimmed.replacingOccurrences(of: "ARTIFACT_PATH:", with: "").trimmingCharacters(in: .whitespaces)
                if !p.isEmpty { return p }
            }
        }
        return nil
    }
}

// MARK: - AI Workflow Architect (Creates a typed WorkflowDefinition from plain Spanish!)

public enum WorkflowArchitect {
    public static func draftWorkflow(
        fromGoal goal: String,
        engine: any LLMEngine
    ) async throws -> WorkflowDefinition {
        let sysPrompt = """
        Eres el Arquitecto de Workflows de LocalMind.
        Tu trabajo es diseñar un Workflow determinista en formato JSON puro (sin explicaciones ni markdown alrededor).
        Tipos de paso válidos (`kind`):
        - "tool": ejecuta una herramienta real. Herramientas disponibles seguras:
          `mail_inspect`, `mail_search_messages`, `calendar_events`, `reminders_list`, `notes_list`, `contacts_search`,
          `news_radar`, `web_search`, `web_fetch`, `fs_list`, `fs_outline`, `fs_read`, `knowledge_search`, `swarm_classify_dataset`.
        - "llm": analiza resultados previos usando `promptTemplate` (puede usar `{{today}}`, `{{input}}`, `{{steps.<id>.output}}`).
        - "code": ejecuta JavaScript `function run(input, steps) { return ...; }`.
        - "artifact": genera un dashboard HTML interactivo (opcional `datasetPath`).

        Devuelve ÚNICAMENTE un objeto JSON con esta estructura exacta:
        {
          "name": "Nombre corto del flujo",
          "description": "Qué hace en 1-2 frases",
          "icon": "arrow.triangle.branch",
          "defaultInput": "valor inicial opcional para {{input}}",
          "scheduleKind": "manual",
          "scheduleHour": 7,
          "scheduleMinute": 30,
          "steps": [
            {
              "id": "paso_1",
              "name": "Nombre legible del paso",
              "kind": "tool",
              "toolName": "web_search",
              "argumentsJSON": "{\\"query\\":\\"{{input}}\\"}"
            },
            {
              "id": "paso_2",
              "name": "Analizar y filtrar",
              "kind": "llm",
              "promptTemplate": "Hoy es {{today}}. Analiza: {{steps.paso_1.output}}"
            }
          ]
        }
        """

        var raw = ""
        let params = ChatCompletionParameters(
            temperature: 0.2,
            maxTokens: 2_048,
            tools: [],
            enableThinking: false,
            cachePrompt: false
        )
        for try await ev in engine.chat(
            messages: [
                ChatMessage(role: .system, content: sysPrompt),
                ChatMessage(role: .user, content: "Diseña un Workflow determinista para este objetivo:\n\(goal)"),
            ],
            parameters: params
        ) {
            if case .contentDelta(let d) = ev { raw += d }
            if case .failed(let msg) = ev { throw EngineError.aborted(msg) }
        }

        return parseDraftedWorkflow(raw: raw, fallbackGoal: goal)
    }

    public static func parseDraftedWorkflow(raw: String, fallbackGoal: String) -> WorkflowDefinition {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end {
            cleaned = String(cleaned[start...end])
        } else {
            cleaned = ToolCallRepair.repairJSONString(cleaned)
        }

        if let data = cleaned.data(using: .utf8),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let name = ((dict["name"] as? String) ?? "Nuevo Flujo").trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = ((dict["description"] as? String) ?? fallbackGoal).trimmingCharacters(in: .whitespacesAndNewlines)
            let icon = ((dict["icon"] as? String) ?? "arrow.triangle.branch").trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultInput = (dict["defaultInput"] as? String) ?? ""
            let schedKind = WorkflowScheduleKind(rawValue: (dict["scheduleKind"] as? String) ?? "manual") ?? .manual
            let hour = (dict["scheduleHour"] as? Int) ?? 7
            let minute = (dict["scheduleMinute"] as? Int) ?? 30

            var steps: [WorkflowStep] = []
            if let rawSteps = dict["steps"] as? [[String: Any]] {
                for (i, item) in rawSteps.enumerated() {
                    let sid = ((item["id"] as? String) ?? "paso_\(i + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                    let sname = ((item["name"] as? String) ?? "Paso \(i + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                    let kind = WorkflowStepKind(rawValue: (item["kind"] as? String) ?? "llm") ?? .llm
                    let argsStr: String?
                    if let s = item["argumentsJSON"] as? String {
                        argsStr = s
                    } else if let obj = item["arguments"] as? [String: Any],
                              let d = try? JSONSerialization.data(withJSONObject: obj) {
                        argsStr = String(decoding: d, as: UTF8.self)
                    } else {
                        argsStr = nil
                    }
                    steps.append(
                        WorkflowStep(
                            id: sid.isEmpty ? "paso_\(i + 1)" : sid,
                            name: sname,
                            kind: kind,
                            toolName: item["toolName"] as? String,
                            argumentsJSON: argsStr,
                            promptTemplate: item["promptTemplate"] as? String,
                            botName: item["botName"] as? String,
                            codeSource: item["codeSource"] as? String,
                            datasetPath: item["datasetPath"] as? String
                        )
                    )
                }
            }

            if !steps.isEmpty {
                return WorkflowDefinition(
                    name: name.isEmpty ? "Nuevo Flujo" : name,
                    icon: icon.isEmpty ? "arrow.triangle.branch" : icon,
                    accentColor: .indigo,
                    description: desc,
                    defaultInput: defaultInput,
                    steps: steps,
                    schedule: WorkflowSchedule(kind: schedKind, hour: hour, minute: minute),
                    isAutomationEnabled: schedKind != .manual
                )
            }
        }

        // Safe structured fallback if the local model emitted malformed JSON
        return WorkflowDefinition(
            name: String(fallbackGoal.prefix(40)),
            icon: "arrow.triangle.branch",
            accentColor: .indigo,
            description: fallbackGoal,
            defaultInput: fallbackGoal,
            steps: [
                WorkflowStep(
                    id: "paso_1",
                    name: "Investigar en la web",
                    kind: .tool,
                    toolName: "web_search",
                    argumentsJSON: #"{"query":"{{input}}"}"#
                ),
                WorkflowStep(
                    id: "paso_2",
                    name: "Analizar y sintetizar",
                    kind: .llm,
                    promptTemplate: "Hoy es {{today}}. Objetivo: \(fallbackGoal).\nAnaliza estos resultados y entrega un resumen accionable:\n\n{{steps.paso_1.output}}"
                ),
            ]
        )
    }
}

// MARK: - Conversational Workflow Tools (Bots & Director can list, create, and trigger Workflows!)

public enum WorkflowTools {
    public static func all(repository: WorkflowRepository, engine: any LLMEngine) -> [any AgentTool] {
        [
            WorkflowListTool(repository: repository),
            WorkflowCreateTool(repository: repository),
            WorkflowRunTool(repository: repository, engine: engine),
        ]
    }
}

public struct WorkflowListTool: AgentTool {
    private let repository: WorkflowRepository

    public let descriptor = ToolDescriptor(
        name: "workflow_list",
        description: "Lista todos los Workflows deterministas y Automations guardados en LocalMind con su horario y último estado.",
        parametersJSON: #"{"type":"object","properties":{}}"#,
        permissionTier: .greenAuto
    )

    public init(repository: WorkflowRepository) {
        self.repository = repository
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Listar Workflows guardados", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let list = try await repository.listWorkflows()
        guard !list.isEmpty else { return "No hay Workflows guardados todavía." }
        var lines = ["WORKFLOWS GUARDADOS (\(list.count)):"]
        for wf in list {
            let autoTag = wf.isAutomationEnabled ? "ACTIVO (\(wf.schedule.badgeText))" : wf.schedule.badgeText
            lines.append("• \(wf.name) [\(wf.steps.count) pasos · \(autoTag)] — \(wf.description)")
        }
        return lines.joined(separator: "\n")
    }
}

public struct WorkflowCreateTool: AgentTool {
    private let repository: WorkflowRepository

    public let descriptor = ToolDescriptor(
        name: "workflow_create",
        description: """
        Crea y guarda un nuevo Workflow determinista reutilizable en la pestaña 'Flujos' de LocalMind (con pasos `tool`, `llm`, `code` o `artifact` y horario opcional). \
        Úsala cuando el usuario pida automatizar una rutina repetible (ej. buscar empleo diario, vigilar estrenos/lanzamientos, auditar correo o revisar agenda cada mañana).
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "name": { "type": "string", "description": "Nombre claro del Workflow." },
            "description": { "type": "string", "description": "Qué hace este Workflow." },
            "default_input": { "type": "string", "description": "Valor inicial por defecto para `{{input}}`." },
            "schedule_kind": { "type": "string", "enum": ["manual", "daily", "interval"], "description": "Frecuencia: manual, daily o interval." },
            "schedule_hour": { "type": "integer", "description": "Hora (0-23) si schedule_kind es daily." },
            "schedule_minute": { "type": "integer", "description": "Minuto (0-59) si schedule_kind es daily." },
            "steps": {
              "type": "array",
              "description": "Pasos ordenados del Workflow.",
              "items": {
                "type": "object",
                "properties": {
                  "id": { "type": "string" },
                  "name": { "type": "string" },
                  "kind": { "type": "string", "enum": ["tool", "llm", "code", "artifact"] },
                  "toolName": { "type": "string" },
                  "argumentsJSON": { "type": "string" },
                  "promptTemplate": { "type": "string" },
                  "codeSource": { "type": "string" },
                  "datasetPath": { "type": "string" }
                },
                "required": ["name", "kind"]
              }
            }
          },
          "required": ["name", "description", "steps"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(repository: WorkflowRepository) {
        self.repository = repository
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let name = (arguments["name"] as? String) ?? "Nuevo Workflow"
        return ("Guardar flujo: \(name)", arguments["description"] as? String)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let name = ((arguments["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = ((arguments["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Error: `name` es obligatorio." }

        var steps: [WorkflowStep] = []
        if let rawSteps = arguments["steps"] as? [[String: Any]] {
            for (i, item) in rawSteps.enumerated() {
                let sid = ((item["id"] as? String) ?? "paso_\(i + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                let sname = ((item["name"] as? String) ?? "Paso \(i + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                let kind = WorkflowStepKind(rawValue: (item["kind"] as? String) ?? "llm") ?? .llm
                steps.append(
                    WorkflowStep(
                        id: sid.isEmpty ? "paso_\(i + 1)" : sid,
                        name: sname,
                        kind: kind,
                        toolName: item["toolName"] as? String,
                        argumentsJSON: item["argumentsJSON"] as? String,
                        promptTemplate: item["promptTemplate"] as? String,
                        codeSource: item["codeSource"] as? String,
                        datasetPath: item["datasetPath"] as? String
                    )
                )
            }
        }
        guard !steps.isEmpty else { return "Error: `steps` debe contener al menos 1 paso." }

        let schedKind = WorkflowScheduleKind(rawValue: (arguments["schedule_kind"] as? String) ?? "manual") ?? .manual
        let hour = (arguments["schedule_hour"] as? Int) ?? 7
        let minute = (arguments["schedule_minute"] as? Int) ?? 30
        let wf = WorkflowDefinition(
            name: name,
            description: desc,
            defaultInput: (arguments["default_input"] as? String) ?? "",
            steps: steps,
            schedule: WorkflowSchedule(kind: schedKind, hour: hour, minute: minute),
            isAutomationEnabled: schedKind != .manual
        )
        try await repository.save(wf)
        return "Workflow '\(wf.name)' guardado con \(steps.count) pasos (\(wf.schedule.badgeText)). Ya aparece en la pestaña 'Flujos' listo para ejecutarse con 1 clic."
    }
}

public struct WorkflowRunTool: AgentTool {
    private let repository: WorkflowRepository
    private let engine: any LLMEngine

    public let descriptor = ToolDescriptor(
        name: "workflow_run",
        description: "Ejecuta inmediatamente un Workflow guardado por su nombre y devuelve el resultado de todos sus pasos.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "name": { "type": "string", "description": "Nombre del Workflow guardado (consúltalo con `workflow_list`)." },
            "input": { "type": "string", "description": "Opcional. Entrada personalizada para `{{input}}`." }
          },
          "required": ["name"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(repository: WorkflowRepository, engine: any LLMEngine) {
        self.repository = repository
        self.engine = engine
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Ejecutar flujo: \((arguments["name"] as? String) ?? "")", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let needle = ((arguments["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return "Error: `name` es obligatorio." }

        let all = try await repository.listWorkflows()
        guard let target = all.first(where: { $0.name.lowercased() == needle })
                ?? all.first(where: { $0.name.lowercased().contains(needle) }) else {
            let names = all.map(\.name).joined(separator: ", ")
            return "No se encontró el Workflow '\(needle)'. Disponibles: \(names)"
        }

        let runner = WorkflowRunner(engine: engine, workflowRepository: repository)
        var finalRecord: WorkflowRunRecord?
        for try await ev in runner.run(workflow: target, input: arguments["input"] as? String) {
            if case .finished(let rec) = ev {
                finalRecord = rec
            }
        }
        guard let rec = finalRecord else { return "El Workflow terminó sin reporte." }
        let artLine = rec.artifactPath.map { "\nARTIFACT_PATH: \($0)" } ?? ""
        return "Workflow '\(rec.workflowName)' (\(rec.status.rawValue), \(rec.stepLogs.count) pasos):\n\(rec.finalOutput)\(artLine)"
    }
}
