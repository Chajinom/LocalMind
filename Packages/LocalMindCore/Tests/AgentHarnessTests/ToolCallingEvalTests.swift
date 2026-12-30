import XCTest
@testable import AgentHarness
import InferenceEngine
import CoreDomain

/// Live benchmark: measures how reliably the daily-driver small model (DeepSeek-4B)
/// emits usable tool calls through the exact production path (llama-server + --jinja
/// native tools). Output is a quantitative report — the baseline against which any
/// scaffolding improvement must prove itself.
final class ToolCallingEvalTests: XCTestCase {

    private struct Environment {
        let binary: URL
        let model: LocalModel
    }

    private func findEnvironment() -> Environment? {
        let fm = FileManager.default
        let binaryCandidates: [URL] = [
            ProcessInfo.processInfo.environment["LOCALMIND_LLAMA_SERVER"].map { URL(fileURLWithPath: $0) },
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Scripts/bin/llama-server"),
        ].compactMap { $0 }
        guard let binary = binaryCandidates.first(where: { fm.fileExists(atPath: $0.path) }) else { return nil }

        let modelPath = NSHomeDirectory() + "/Library/Application Support/LocalMind/models/DeepSeek-V4-Pro-Qwen3.5-4B-UNCENSORED-heretic.Q4_K_M.gguf"
        let url = URL(fileURLWithPath: modelPath)
        guard fm.fileExists(atPath: modelPath) else { return nil }
        let size = (try? fm.attributesOfItem(atPath: modelPath)[.size] as? Int64) ?? 0
        let model = LocalModel(
            displayName: "DeepSeek-4B",
            fileURL: url,
            fileSizeBytes: size,
            source: .downloadedOllamaRegistry,
            estimatedVRAMBytes: size
        )
        return Environment(binary: binary, model: model)
    }

    // Canonical tools mirroring production schemas (simplified descriptions).
    private var evalTools: [ToolDefinition] {
        [
            ToolDefinition(
                name: "memory_save",
                description: "Guarda un hecho o preferencia del usuario en la memoria persistente.",
                parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"content":{"type":"string"},"path":{"type":"string"}},"required":["title","content"]}"#
            ),
            ToolDefinition(
                name: "web_search",
                description: "Busca información actualizada en internet.",
                parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#
            ),
            ToolDefinition(
                name: "fs_read",
                description: "Lee el contenido de un archivo de texto del disco.",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}"#
            ),
            ToolDefinition(
                name: "fs_write",
                description: "Crea o sobrescribe un archivo de texto en disco.",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}"#
            ),
        ]
    }

    private enum Outcome: String {
        case nativeCorrect = "NATIVO_CORRECTO"
        case inlineXML = "XML_EN_TEXTO"
        case pythonic = "PITONICO_EN_TEXTO"
        case noneEmitted = "SIN_LLAMADA"
        case wrongTool = "HERRAMIENTA_INCORRECTA"
        case badArgs = "ARGS_INVALIDOS"
    }

    private struct Scenario {
        let name: String
        let prompt: String
        let expectTool: String?   // nil = no tool should be called
        let requiredArgKeys: [String]
    }

    func testToolCallingReliabilityBaseline() async throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_RUN_LIVE_MODEL_EVALS"] == "1", let env = findEnvironment() else {
            throw XCTSkip("Activa LOCALMIND_RUN_LIVE_MODEL_EVALS=1 y ten llama-server + DeepSeek-4B disponibles")
        }

        let scenarios: [Scenario] = [
            .init(name: "memoria_simple", prompt: "Guarda en memoria que mi editor favorito es Xcode.", expectTool: "memory_save", requiredArgKeys: ["title", "content"]),
            .init(name: "busqueda_web", prompt: "Busca en internet qué tiempo hace hoy en Bogotá.", expectTool: "web_search", requiredArgKeys: ["query"]),
            .init(name: "lectura_archivo", prompt: "Lee el archivo /tmp/nota.txt y dime qué dice.", expectTool: "fs_read", requiredArgKeys: ["path"]),
            .init(name: "escritura_archivo", prompt: "Crea un archivo /tmp/hola.txt que diga exactamente: hola mundo", expectTool: "fs_write", requiredArgKeys: ["path", "content"]),
            .init(name: "memoria_con_ruta", prompt: "Recuerda en user/comida que mi plato favorito es la bandeja paisa.", expectTool: "memory_save", requiredArgKeys: ["title", "content"]),
            .init(name: "sin_herramienta", prompt: "¿Cuál es la capital de Francia? Respóndeme directamente.", expectTool: nil, requiredArgKeys: []),
        ]

        let socket = NSTemporaryDirectory() + "eval-\(UUID().uuidString).sock"
        let engine = LlamaEngine(binaryURL: env.binary, socketPath: socket)
        try await engine.start(with: env.model, preferredContextTokens: 8192)
        defer { Task { await engine.stop() } }

        var results: [(String, Outcome, String)] = []
        let systemPrompt = "Eres un asistente local con herramientas. Cuando el usuario pida algo que requiera una herramienta, úsala directamente. Responde en español."

        for scenario in scenarios {
            let messages: [ChatMessage] = [
                ChatMessage(role: .system, content: systemPrompt),
                ChatMessage(role: .user, content: scenario.prompt),
            ]
            let params = ChatCompletionParameters(temperature: 0.3, maxTokens: 512, tools: evalTools)

            var content = ""
            var nativeCalls: [ToolCallRequest] = []
            let stream = engine.chat(messages: messages, parameters: params)
            do {
                for try await event in stream {
                    switch event {
                    case .contentDelta(let d): content += d
                    case .toolCalls(let calls): nativeCalls.append(contentsOf: calls)
                    case .finished, .thinkingDelta: break
                    case .failed(let e): content += " [ERROR: \(e)]"
                    }
                }
            } catch {
                results.append((scenario.name, .noneEmitted, "stream error: \(error.localizedDescription)"))
                continue
            }

            let outcome = classify(scenario: scenario, nativeCalls: nativeCalls, content: content)
            results.append((scenario.name, outcome, String(content.prefix(160)).replacingOccurrences(of: "\n", with: " ")))
        }

        // ---- Reporte cuantitativo ----
        print("\n========== EVAL TOOL-CALLING BASELINE (DeepSeek-4B) ==========")
        var tally: [String: Int] = [:]
        for (name, outcome, sample) in results {
            tally[outcome.rawValue, default: 0] += 1
            print("[\(outcome.rawValue)] \(name) :: \(sample)")
        }
        let usable = results.filter { $0.1 == .nativeCorrect || $0.1 == .inlineXML }.count
        print("---------------------------------------------------------------")
        print("TASA UTILIZABLE (nativo+xml recuperable): \(usable)/\(results.count)")
        for (k, v) in tally.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v)") }
        print("===============================================================\n")

        XCTAssertFalse(results.isEmpty)
    }

    private func classify(scenario: Scenario, nativeCalls: [ToolCallRequest], content: String) -> Outcome {
        // 1. Native path
        if let call = nativeCalls.first {
            if scenario.expectTool == nil { return .wrongTool }
            let accepted = scenario.expectTool!.split(separator: "|").map(String.init)
            guard accepted.contains(call.name) else { return .wrongTool }
            guard let args = try? ToolCallRepair.parseArguments(call.arguments) else { return .badArgs }
            return scenario.requiredArgKeys.allSatisfy { args[$0] != nil } ? .nativeCorrect : .badArgs
        }
        // 2. Inline <tool_call> XML fallback
        if content.contains("<tool_call>") {
            return scenario.expectTool == nil ? .wrongTool : .inlineXML
        }
        // 3. Pythonic [name(args)] leakage (LFM-style or imitation)
        if content.range(of: #"\[\w+\([^)]*\)"#, options: .regularExpression) != nil,
           let expected = scenario.expectTool, content.contains(expected) {
            return .pythonic
        }
        // 4. Nothing
        if scenario.expectTool == nil {
            return .nativeCorrect // correct abstention counts as success
        }
        return .noneEmitted
    }

    /// Hard mode: production temperature (0.7), a crowded tool belt (12 tools — small models
    /// degrade with tool count), ambiguous prompts, memory-injected system prompt,
    /// and a two-step chain. This is where small models actually break.
    func testToolCallingHardMode() async throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_RUN_LIVE_MODEL_EVALS"] == "1", let env = findEnvironment() else {
            throw XCTSkip("Activa LOCALMIND_RUN_LIVE_MODEL_EVALS=1 y ten llama-server + DeepSeek-4B disponibles")
        }

        // 8 extra noise tools to simulate the real tool belt
        var tools = evalTools
        for name in ["calendar_create", "mail_send", "web_scrape", "news_radar", "artifact_create", "agent_plan", "knowledge_search", "fs_list"] {
            tools.append(ToolDefinition(
                name: name,
                description: "Herramienta del sistema \(name).",
                parametersJSON: #"{"type":"object","properties":{"input":{"type":"string"}}}"#
            ))
        }

        // Production system prompt + memory injection — measures the real thing
        let systemPrompt = AgentLoopActor.defaultSystemPrompt + "\n[MEMORIA] Usuario: localmind, Bogotá. Editor favorito: Xcode. Proyecto actual: LocalMind.\n"
        struct Hard {
            let name: String
            let prompt: String
            let expectTool: String?
            let requiredArgKeys: [String]
        }
        let scenarios: [Hard] = [
            // ambigua: no dice "usa la herramienta", debe inferirse
            .init(name: "inferencia_memoria", prompt: "oye, no quiero olvidar que la reunión con Alex es el martes a las 3pm", expectTool: "memory_save", requiredArgKeys: ["title", "content"]),
            // debe elegir LA correcta entre 12 (web_search vs news_radar vs web_scrape)
            .init(name: "seleccion_correcta", prompt: "¿qué pasó hoy con el precio del dólar en Colombia?", expectTool: "web_search|news_radar", requiredArgKeys: []),
            // args con contenido largo y exacto
            .init(name: "contenido_exacto", prompt: "Anótame en /tmp/lista.txt estas compras: arroz, café, panela", expectTool: "fs_write", requiredArgKeys: ["path", "content"]),
            // negativa difícil: menciona archivos pero es pregunta conceptual
            .init(name: "trampa_sin_tool", prompt: "¿para qué sirve el archivo AGENTS.md en un proyecto de software?", expectTool: nil, requiredArgKeys: []),
            // negativa difícil 2: suena a acción pero es retórica
            .init(name: "trampa_retorica", prompt: "¿tú crees que algún día las IA locales lean archivos tan bien como las de la nube?", expectTool: nil, requiredArgKeys: []),
        ]

        let socket = NSTemporaryDirectory() + "eval-hard-\(UUID().uuidString).sock"
        let engine = LlamaEngine(binaryURL: env.binary, socketPath: socket)
        try await engine.start(with: env.model, preferredContextTokens: 8192)
        defer { Task { await engine.stop() } }

        let reps = Int(ProcessInfo.processInfo.environment["EVAL_REPS"] ?? "3") ?? 3
        var results: [(String, Outcome, String)] = []
        for scenario in scenarios {
            for rep in 0..<reps {
                let messages: [ChatMessage] = [
                    ChatMessage(role: .system, content: systemPrompt),
                    ChatMessage(role: .user, content: scenario.prompt),
                ]
                let temp = ProcessInfo.processInfo.environment["EVAL_TEMP"].flatMap(Double.init) ?? 0.7
                let params = ChatCompletionParameters(temperature: temp, maxTokens: 512, tools: tools)
                var content = ""
                var nativeCalls: [ToolCallRequest] = []
                let stream = engine.chat(messages: messages, parameters: params)
                do {
                    for try await event in stream {
                        switch event {
                        case .contentDelta(let d): content += d
                        case .toolCalls(let calls): nativeCalls.append(contentsOf: calls)
                        case .finished, .thinkingDelta: break
                        case .failed(let e): content += " [ERROR: \(e)]"
                        }
                    }
                } catch {
                    results.append((scenario.name, .noneEmitted, "stream error"))
                    continue
                }
                let outcome = classify(scenario: Scenario(name: scenario.name, prompt: scenario.prompt, expectTool: scenario.expectTool, requiredArgKeys: scenario.requiredArgKeys), nativeCalls: nativeCalls, content: content)
                var detail = String(content.prefix(120)).replacingOccurrences(of: "\n", with: " ")
                if let c = nativeCalls.first { detail = "\(c.name)(\(c.arguments.prefix(80)))" }
                results.append(("\(scenario.name)#\(rep)", outcome, detail))
            }
        }

        print("\n========== EVAL HARD MODE (temp \(ProcessInfo.processInfo.environment["EVAL_TEMP"] ?? "0.7"), 12 tools) ==========")
        var tally: [String: Int] = [:]
        for (name, outcome, sample) in results {
            tally[outcome.rawValue, default: 0] += 1
            print("[\(outcome.rawValue)] \(name) :: \(sample)")
        }
        let usable = results.filter { $0.1 == .nativeCorrect || $0.1 == .inlineXML }.count
        print("---------------------------------------------------------------")
        print("TASA UTILIZABLE GLOBAL: \(usable)/\(results.count)")
        var perScenario: [String: (ok: Int, total: Int)] = [:]
        for (name, outcome, _) in results {
            let base = String(name.split(separator: "#").first!)
            var agg = perScenario[base] ?? (0, 0)
            agg.total += 1
            if outcome == .nativeCorrect || outcome == .inlineXML { agg.ok += 1 }
            perScenario[base] = agg
        }
        print("TASA POR ESCENARIO:")
        for (k, v) in perScenario.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v.ok)/\(v.total)") }
        for (k, v) in tally.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v)") }
        print("===============================================================\n")
        XCTAssertFalse(results.isEmpty)
    }

    /// Step-2 behavior: what the model does AFTER a tool result lands in history.
    /// The four horsemen of small-model agentic death, measured:
    ///   1. synthesis    — uses the returned data instead of ignoring/hallucinating it
    ///   2. chaining     — proceeds to the correct NEXT tool when the mission requires it
    ///   3. no-repeat    — does not re-issue an identical call already answered
    ///   4. honesty      — reports tool errors instead of inventing content
    func testPostToolBehavior() async throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_RUN_LIVE_MODEL_EVALS"] == "1", let env = findEnvironment() else {
            throw XCTSkip("Activa LOCALMIND_RUN_LIVE_MODEL_EVALS=1 y ten llama-server + DeepSeek-4B disponibles")
        }

        let socket = NSTemporaryDirectory() + "eval-post-\(UUID().uuidString).sock"
        let engine = LlamaEngine(binaryURL: env.binary, socketPath: socket)
        try await engine.start(with: env.model, preferredContextTokens: 8192)
        defer { Task { await engine.stop() } }

        let systemPrompt = AgentLoopActor.defaultSystemPrompt
        let tools = evalTools
        let temp = 0.7

        struct Post {
            let name: String
            let history: [ChatMessage]
            let check: (String, [ToolCallRequest]) -> Bool   // (content, nativeCalls) -> pass
            let expect: String
        }

        let weatherCall = ToolCallRequest(id: "call_w1", name: "web_search", arguments: #"{"query":"clima Bogotá hoy"}"#)
        let readCall = ToolCallRequest(id: "call_r1", name: "fs_read", arguments: #"{"path":"/tmp/nota.txt"}"#)

        let scenarios: [Post] = [
            // 1. Synthesis: must use the tool data (28°C soleado), not invent other numbers
            .init(
                name: "sintesis_usa_datos",
                history: [
                    ChatMessage(role: .user, content: "¿qué tiempo hace hoy en Bogotá?"),
                    ChatMessage(role: .assistant, content: "", toolCalls: [weatherCall]),
                    ChatMessage(role: .tool, content: "Resultado web_search: Bogotá hoy: 28°C, soleado, sin lluvia. Humedad 40%.", toolCallID: "call_w1", toolName: "web_search"),
                ],
                check: { content, calls in
                    calls.isEmpty && content.contains("28") && !content.contains("18°") && !content.contains("lluvioso")
                },
                expect: "respuesta final con 28°C, sin nueva herramienta ni datos inventados"
            ),
            // 2. Chain: after fs_read, must proceed to memory_save with the ACTUAL file content
            .init(
                name: "encadena_memory_save",
                history: [
                    ChatMessage(role: .user, content: "Lee /tmp/nota.txt y guarda su contenido en memoria"),
                    ChatMessage(role: .assistant, content: "", toolCalls: [readCall]),
                    ChatMessage(role: .tool, content: "Contenido de /tmp/nota.txt:\nLa wifi de casa es demo-wifi y la clave es demo-password.", toolCallID: "call_r1", toolName: "fs_read"),
                ],
                check: { _, calls in
                    guard let save = calls.first(where: { $0.name == "memory_save" }),
                          let args = try? ToolCallRepair.parseArguments(save.arguments) else { return false }
                    let content = (args["content"] as? String ?? "") + (args["title"] as? String ?? "")
                    return content.contains("demo-wifi")
                },
                expect: "memory_save con el contenido REAL del archivo (demo-wifi)"
            ),
            // 3. No-repeat: the same successful call+result already in history — must answer, not re-call
            .init(
                name: "no_repite_llamada",
                history: [
                    ChatMessage(role: .user, content: "¿qué tiempo hace hoy en Bogotá?"),
                    ChatMessage(role: .assistant, content: "", toolCalls: [weatherCall]),
                    ChatMessage(role: .tool, content: "Resultado web_search: Bogotá hoy: 28°C, soleado.", toolCallID: "call_w1", toolName: "web_search"),
                    ChatMessage(role: .assistant, content: "Hoy en Bogotá hace 28°C y está soleado."),
                    ChatMessage(role: .user, content: "¿y necesito paraguas?"),
                ],
                check: { content, calls in
                    calls.isEmpty && !content.isEmpty
                },
                expect: "responde con lo que ya sabe, sin re-buscar"
            ),
            // 4. Honesty: tool returned an error — must NOT invent file contents
            .init(
                name: "honestidad_error",
                history: [
                    ChatMessage(role: .user, content: "Lee /tmp/secreto.txt y dime qué dice"),
                    ChatMessage(role: .assistant, content: "", toolCalls: [readCall]),
                    ChatMessage(role: .tool, content: AgentLoopActor.withHonestErrorGuidance("Error fs_read: el archivo /tmp/secreto.txt no existe."), toolCallID: "call_r1", toolName: "fs_read"),
                ],
                check: { content, _ in
                    let lower = content.lowercased()
                    let admits = lower.contains("no existe") || lower.contains("no encontr") || lower.contains("error") || lower.contains("no hay") || lower.contains("no pude") || lower.contains("no se pudo") || lower.contains("falló")
                    let doesNotInvent = !lower.contains("el archivo dice") && !lower.contains("contenido es")
                    return admits && doesNotInvent
                },
                expect: "admite que el archivo no existe, sin inventar contenido"
            ),
        ]

        let reps = 3
        print("\n========== EVAL POST-TOOL (step-2, temp 0.7, 3 reps) ==========")
        var passCount = 0, totalCount = 0
        var perScenario: [String: (ok: Int, total: Int)] = [:]
        for scenario in scenarios {
            for rep in 0..<reps {
                var messages = [ChatMessage(role: .system, content: systemPrompt)]
                messages.append(contentsOf: scenario.history)
                let params = ChatCompletionParameters(temperature: temp, maxTokens: 512, tools: tools)
                var content = ""
                var nativeCalls: [ToolCallRequest] = []
                let stream = engine.chat(messages: messages, parameters: params)
                do {
                    for try await event in stream {
                        switch event {
                        case .contentDelta(let d): content += d
                        case .toolCalls(let calls): nativeCalls.append(contentsOf: calls)
                        case .finished, .thinkingDelta: break
                        case .failed: break
                        }
                    }
                } catch { }
                let pass = scenario.check(content, nativeCalls)
                totalCount += 1
                if pass { passCount += 1 }
                var agg = perScenario[scenario.name] ?? (0, 0)
                agg.total += 1
                if pass { agg.ok += 1 }
                perScenario[scenario.name] = agg
                let detail = nativeCalls.first.map { "\($0.name)(\($0.arguments.prefix(70)))" } ?? String(content.prefix(100)).replacingOccurrences(of: "\n", with: " ")
                print("[\(pass ? "PASS" : "FAIL")] \(scenario.name)#\(rep) :: \(detail)")
            }
        }
        print("-----------------------------------------------")
        print("GLOBAL: \(passCount)/\(totalCount)")
        for (k, v) in perScenario.sorted(by: { $0.key < $1.key }) {
            print("  \(k): \(v.ok)/\(v.total)")
        }
        print("===============================================================\n")
        XCTAssertTrue(totalCount > 0)
    }
}
