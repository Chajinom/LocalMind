import XCTest
@testable import AgentHarness
import CoreDomain
import InferenceEngine
import MemorySystem
import PersistenceStore

final class ToolCallRepairTests: XCTestCase {

    func testRepairsMarkdownFenceAndTrailingCommas() throws {
        let broken = """
        ```json
        {
          "path": "/tmp/demo.txt",
          "max_lines": 50,
        }
        ```
        """
        let parsed = try ToolCallRepair.parseArguments(broken)
        XCTAssertEqual(parsed["path"] as? String, "/tmp/demo.txt")
        XCTAssertEqual(parsed["max_lines"] as? Int, 50)
    }

    func testBalancesTruncatedBraces() throws {
        let truncated = #"{"directory": "/Users/localmind", "query": "Swift"#
        let parsed = try ToolCallRepair.parseArguments(truncated)
        XCTAssertEqual(parsed["directory"] as? String, "/Users/localmind")
        XCTAssertEqual(parsed["query"] as? String, "Swift")
    }


    func testEscapesLiteralNewlinesInsideJSONStrings() throws {
        let rawLiteralNewline = """
        {"path":"/tmp/demo.swift","content":"public struct Demo {
            let value: Int
        }
        "}
        """
        let parsed = try ToolCallRepair.parseArguments(rawLiteralNewline)
        XCTAssertEqual(parsed["path"] as? String, "/tmp/demo.swift")
        XCTAssertEqual(parsed["content"] as? String, "public struct Demo {\n    let value: Int\n}\n")
    }

    func testExtractsInlineToolCallTags() {
        let raw = """
        Voy a revisar los archivos primero.
        <tool_call>{"name": "fs_list", "arguments": {"path": "/tmp",}}</tool_call>
        """
        let (cleaned, calls) = ToolCallRepair.extractInlineToolCalls(from: raw)
        XCTAssertEqual(cleaned, "Voy a revisar los archivos primero.")
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.name, "fs_list")
    }
}

final class BuiltInToolsTests: XCTestCase {

    func testFileSystemListReadAndSearch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindToolTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("notas.txt")
        try "Línea uno\nSecreto mágico de LocalMind\nLínea tres".write(to: fileURL, atomically: true, encoding: .utf8)

        let listOut = try await FileSystemListTool().execute(arguments: ["path": tempDir.path])
        XCTAssertTrue(listOut.contains("notas.txt"))

        let readOut = try await FileSystemReadTool().execute(arguments: ["path": fileURL.path])
        XCTAssertTrue(readOut.contains("Secreto mágico de LocalMind"))

        let searchOut = try await FileSystemSearchTool().execute(arguments: [
            "directory": tempDir.path,
            "query": "mágico",
        ])
        XCTAssertTrue(searchOut.contains("notas.txt"))

        let editOut = try await FileSystemEditTool().execute(arguments: [
            "path": fileURL.path,
            "old_text": "Secreto mágico de LocalMind",
            "new_text": "Edición quirúrgica verificada",
        ])
        XCTAssertTrue(editOut.contains("correctamente"))
        let updatedText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(updatedText.contains("Edición quirúrgica verificada"))
        XCTAssertTrue(updatedText.contains("Línea uno"))

        // Large >120 KB Spanish Markdown book test (verifies zero 64 KB truncation & safe UTF-8 with accents)
        var bigLines = ["# Génesis 1", "En el principio creó Dios los cielos y la tierra con sabiduría."]
        for i in 2...3200 {
            bigLines.append("Versículo \(i): oración con tildes áéíóúñ y reflexión bíblica extensa para superar los sesenta y cuatro kilobytes.")
        }
        bigLines.append("# Apocalipsis 22")
        bigLines.append("El Espíritu y la Esposa dicen: ¡Ven! Amén, sí, ven Señor Jesús.")
        let bigBookURL = tempDir.appendingPathComponent("biblia_completa.md")
        try bigLines.joined(separator: "\n").write(to: bigBookURL, atomically: true, encoding: .utf8)

        let outline = try await FileSystemOutlineTool().execute(arguments: ["path": bigBookURL.path])
        XCTAssertTrue(outline.contains("# Génesis 1"))
        XCTAssertTrue(outline.contains("# Apocalipsis 22"))

        let deepRead = try await FileSystemReadTool().execute(arguments: [
            "path": bigBookURL.path,
            "start_line": 3201,
            "max_lines": 10
        ])
        XCTAssertTrue(deepRead.contains("# Apocalipsis 22"))
        XCTAssertTrue(deepRead.contains("ven Señor Jesús"))

        let folderTree = try await FileSystemOutlineTool().execute(arguments: ["path": tempDir.path])
        XCTAssertTrue(folderTree.contains("biblia_completa.md"))
    }

    func testTemporalAwarenessAndToolSlimming() {
        let block = AgentLoopActor.temporalAwarenessBlock(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(block.contains("2027"))

        let registry = ToolRegistry()
        let chatSlim = registry.slimmedDefinitions(forUserText: "Hola, ¿cómo te llamas?")
        let engFull = registry.slimmedDefinitions(forUserText: "Edita el archivo main.swift y corre el comando")
        XCTAssertLessThan(chatSlim.count, engFull.count)
        let hasEdit = engFull.contains(where: { $0.function.name == "fs_edit" })
        XCTAssertTrue(hasEdit)
    }

    func testWebSearchExtractsRealDuckDuckGoAndLiveColombiaNews() async throws {
        let sampleDDG = """
        <div class="links_main links_deep result__body">
          <h2 class="result__title">
            <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.eltiempo.com%2F">El Tiempo Colombia</a>
          </h2>
          <a class="result__snippet" href="#">Principales noticias de Colombia y el mundo hoy.</a>
        </div>
        """
        let parsed = WebSearchTool.extractResults(from: sampleDDG)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertTrue(parsed.first?.contains("El Tiempo Colombia") ?? false)
        XCTAssertTrue(parsed.first?.contains("https://www.eltiempo.com/") ?? false)

        // Verify the exact query from Alex's screenshot against the live internet!
        let liveOutput = try await WebSearchTool().execute(arguments: [
            "query": "noticias relevantes Colombia hoy 16 de noviembre 2026"
        ])
        XCTAssertFalse(liveOutput.contains("No se encontraron resultados web"), "Salida real: \(liveOutput)")
        XCTAssertTrue(liveOutput.lowercased().contains("colombia"), "Salida real: \(liveOutput)")
    }
}

// MARK: - Mock Engine for AgentLoopActor

private actor MockAgentEngine: LLMEngine {
    var isRunning: Bool = true
    private var scriptedTurns: [[GenerationEvent]]
    private var turnIndex = 0

    init(scriptedTurns: [[GenerationEvent]]) {
        self.scriptedTurns = scriptedTurns
    }

    func start(with model: LocalModel) async throws {}
    func stop() async {}
    func embeddings(for text: [String]) async throws -> [[Float]] { [] }

    nonisolated func chat(
        messages: [ChatMessage],
        parameters: ChatCompletionParameters
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                let events = await self.nextTurnEvents()
                for event in events {
                    continuation.yield(event)
                }
                continuation.finish()
            }
        }
    }

    private func nextTurnEvents() -> [GenerationEvent] {
        guard turnIndex < scriptedTurns.count else {
            return [.contentDelta("Listo."), .finished(usage: nil)]
        }
        let events = scriptedTurns[turnIndex]
        turnIndex += 1
        return events
    }
}

final class AgentLoopActorTests: XCTestCase {

    func testReActLoopExecutesGreenToolAndAnswers() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentLoopTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try "hola".write(to: tempDir.appendingPathComponent(" tesoro.txt"), atomically: true, encoding: .utf8)

        let engine = MockAgentEngine(scriptedTurns: [
            [
                .thinkingDelta("Debo listar la carpeta."),
                .toolCalls([ToolCallRequest(id: "c1", name: "fs_list", arguments: #"{"path": "\#(tempDir.path)"}"#)]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("Encontré el archivo tesoro.txt."),
                .finished(usage: GenerationUsage(promptTokens: 20, completionTokens: 10, totalTokens: 30, tokensPerSecond: 33.0)),
            ],
        ])

        let loop = AgentLoopActor(engine: engine)
        var addedSteps: [AgentToolStep] = []
        var completedSteps: [AgentToolStep] = []
        var finalContent = ""

        for try await event in loop.runTurn(history: [ChatMessage(role: .user, content: "¿Qué hay en la carpeta?")]) {
            switch event {
            case .contentDelta(let d): finalContent += d
            case .stepAdded(let s): addedSteps.append(s)
            case .stepUpdated(let s): completedSteps.append(s)
            default: break
            }
        }

        XCTAssertEqual(addedSteps.count, 1)
        XCTAssertEqual(completedSteps.last?.status, .completed)
        XCTAssertTrue(completedSteps.last?.output?.contains("tesoro.txt") ?? false)
        XCTAssertEqual(finalContent, "Encontré el archivo tesoro.txt.")
    }

    func testRedToolPausesForApprovalAndHandlesDenial() async throws {
        let engine = MockAgentEngine(scriptedTurns: [
            [
                .toolCalls([ToolCallRequest(id: "c2", name: "shell_exec", arguments: #"{"command": "echo hola"}"#)]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("Entendido, no ejecuté el comando."),
                .finished(usage: nil),
            ],
        ])

        let broker = InteractionBroker()
        let loop = AgentLoopActor(engine: engine, broker: broker)
        var finalStatuses: [AgentStepStatus] = []

        for try await event in loop.runTurn(history: [ChatMessage(role: .user, content: "Corre echo")]) {
            switch event {
            case .stepAdded(let step) where step.status == .awaitingApproval:
                Task { await broker.resolveApproval(stepID: step.id, approved: false) }
            case .stepUpdated(let step):
                finalStatuses.append(step.status)
            default:
                break
            }
        }

        XCTAssertTrue(finalStatuses.contains(.denied))
    }

    func testCrossConversationMemoryPersistenceAndRecall() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrossConvMem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try MemoryRepository.open(at: tempDir.appendingPathComponent("mem.sqlite"))
        let coordinator = MemoryCoordinator(repository: repo)

        let engine = MockAgentEngine(scriptedTurns: [
            [
                .toolCalls([
                    ToolCallRequest(
                        id: "m1",
                        name: "memory_save",
                        arguments: #"{"path":"/projects/localmind","category":"project","title":"Arquitectura base","content":"App macOS en Swift 6 con llama.cpp embebido","importance":5}"#
                    )
                ]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("Guardé que trabajas en LocalMind."),
                .finished(usage: nil),
            ],
        ])

        let loop = AgentLoopActor(engine: engine, memoryCoordinator: coordinator)
        var didNotifyMemoryUpdate = false
        for try await event in loop.runTurn(
            history: [ChatMessage(role: .user, content: "Estoy construyendo LocalMind en Swift 6")],
            conversationID: UUID()
        ) {
            if event == .memoryUpdated { didNotifyMemoryUpdate = true }
        }
        XCTAssertTrue(didNotifyMemoryUpdate)

        // In a brand-new conversation B, assembleContext must include the saved Tier 1 memory!
        let convB = try await coordinator.assembleContext(
            conversationID: UUID(),
            history: [ChatMessage(role: .user, content: "¿En qué proyecto estoy trabajando?")]
        )
        XCTAssertTrue(convB.systemContextBlock.contains("llama.cpp embebido"))
    }

    func testPreToolDraftContentIsReplacedByFinalPostToolAnswer() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DedupLoopTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let repo = try MemoryRepository.open(at: tempDir.appendingPathComponent("mem.sqlite"))
        let coordinator = MemoryCoordinator(repository: repo)

        let engine = MockAgentEngine(scriptedTurns: [
            [
                .contentDelta("¡Mucho gusto, Alex! Voy a guardar tu nombre."),
                .toolCalls([
                    ToolCallRequest(
                        id: "m_dup",
                        name: "memory_save",
                        arguments: #"{"path":"/user/identity","category":"identity","title":"Nombre","content":"Alex","importance":5}"#
                    )
                ]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("¡Es un placer, Alex! Ya quedó guardado en mi memoria."),
                .finished(usage: nil),
            ],
        ])

        let loop = AgentLoopActor(engine: engine, memoryCoordinator: coordinator)
        var renderedContent = ""
        for try await event in loop.runTurn(history: [ChatMessage(role: .user, content: "Me llamo Alex")]) {
            switch event {
            case .contentDelta(let d): renderedContent += d
            case .replaceContent(let r): renderedContent = r
            default: break
            }
        }

        XCTAssertEqual(renderedContent, "¡Es un placer, Alex! Ya quedó guardado en mi memoria.")
        XCTAssertFalse(renderedContent.contains("Voy a guardar tu nombre"))
    }

    func testJarvisBatchMissionExecutesUnitsWithIsolatedContextAndWritesOutput() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BibleMissionTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let reportURL = tempDir.appendingPathComponent("Comparacion_Biblica.md")

        let engine = MockAgentEngine(scriptedTurns: [
            // Main turn 0: plans & calls mission_execute_batch for 2 chapters
            [
                .toolCalls([
                    ToolCallRequest(
                        id: "batch_1",
                        name: "mission_execute_batch",
                        arguments: #"""
                        {
                          "mission_title": "Comparación Paráfrasis vs Moderna",
                          "output_path": "\#(reportURL.path)",
                          "unit_instruction": "Compara fidelidad y claridad.",
                          "units": ["Juan 1", "Juan 2"]
                        }
                        """#
                    )
                ]),
                .finished(usage: nil),
            ],
            // Isolated sub-turn for Unit 1 ("Juan 1")
            [
                .contentDelta("Análisis detallado de Juan 1: El Verbo se hizo carne."),
                .finished(usage: nil),
            ],
            // Isolated sub-turn for Unit 2 ("Juan 2")
            [
                .contentDelta("Análisis detallado de Juan 2: Las bodas de Caná."),
                .finished(usage: nil),
            ],
            // Main turn 1: reports completion to Alex
            [
                .contentDelta("Alex, terminé la comparación de los 2 capítulos."),
                .finished(usage: nil),
            ],
        ])

        let broker = InteractionBroker()
        let loop = AgentLoopActor(engine: engine, broker: broker)
        var finalReply = ""

        for try await event in loop.runTurn(history: [ChatMessage(role: .user, content: "Compara Juan 1 y Juan 2")]) {
            switch event {
            case .stepAdded(let s) where s.status == .awaitingApproval:
                Task { await broker.resolveApproval(stepID: s.id, approved: true) }
            case .contentDelta(let d):
                finalReply += d
            case .replaceContent(let r):
                finalReply = r
            default:
                break
            }
        }

        XCTAssertTrue(finalReply.contains("Alex, terminé"))
        let savedMarkdown = try String(contentsOf: reportURL, encoding: .utf8)
        XCTAssertTrue(savedMarkdown.contains("## Juan 1"))
        XCTAssertTrue(savedMarkdown.contains("El Verbo se hizo carne"))
        XCTAssertTrue(savedMarkdown.contains("## Juan 2"))
        XCTAssertTrue(savedMarkdown.contains("Las bodas de Caná"))
    }

    func testGuardrailForcesWebSearchWhenModelTriesToHallucinateNews() async throws {
        let engine = MockAgentEngine(scriptedTurns: [
            // Iteration 0: lazy model tries to invent news without calling web_search
            [
                .contentDelta("Noticia inventada sin consultar la web."),
                .finished(usage: nil),
            ],
            // Iteration 1: after Harness automatically runs web_search, model answers with real news
            [
                .contentDelta("Noticias reales verificadas en la web de Colombia hoy."),
                .finished(usage: nil),
            ],
        ])

        struct StubWebSearchTool: AgentTool {
            let descriptor = ToolDescriptor(
                name: "web_search",
                description: "Busca en la web",
                parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}}}"#,
                permissionTier: .yellowSession
            )
            func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) { ("web", nil) }
            func execute(arguments: [String: Any]) async throws -> String { "Titulares reales verificados." }
        }

        var customRegistry = ToolRegistry(tools: [])
        customRegistry.register(StubWebSearchTool())
        let loop = AgentLoopActor(engine: engine, registry: customRegistry)

        var rendered = ""
        var executedTools: [String] = []
        for try await event in loop.runTurn(history: [ChatMessage(role: .user, content: "Dame un resumen de la situación en Colombia hoy y noticias")]) {
            switch event {
            case .stepUpdated(let s) where s.status == .completed:
                executedTools.append(s.toolName)
            case .contentDelta(let d):
                rendered += d
            case .replaceContent(let r):
                rendered = r
            default:
                break
            }
        }

        XCTAssertTrue(executedTools.contains("web_search"))
        XCTAssertEqual(rendered, "Noticias reales verificadas en la web de Colombia hoy.")
        XCTAssertFalse(rendered.contains("inventada"))
    }

    func testSuperExpertSkipsIntrusiveAutoKnowledgeRecallWhileSpecialistEnablesIt() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KnowledgeRecallPolicy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let kRepo = try KnowledgeRepository.open(at: tempDir.appendingPathComponent("k.sqlite"))
        try "# Notas Bíblicas\nEstudio sobre la Biblia y Génesis.".write(
            to: tempDir.appendingPathComponent("nota.md"),
            atomically: true,
            encoding: .utf8
        )
        let col = try await kRepo.createCollection(name: "Estudios", folderPath: tempDir.path)
        _ = try await kRepo.ingestDirectory(tempDir, into: col.id)

        let engine1 = MockAgentEngine(scriptedTurns: [[.contentDelta("Listo."), .finished(usage: nil)]])
        let loop1 = AgentLoopActor(engine: engine1, knowledgeRepository: kRepo)
        var superExpertSteps: [String] = []
        for try await ev in loop1.runTurn(
            history: [ChatMessage(role: .user, content: "Analiza mis dos archivos .md de la Biblia")],
            persona: .superExpert
        ) {
            if case .stepAdded(let s) = ev { superExpertSteps.append(s.toolName) }
        }
        XCTAssertFalse(superExpertSteps.contains("knowledge_recall"))

        let specialist = AgentPersona(
            name: "Especialista Bíblico",
            icon: "book.closed.fill",
            systemInstructions: "Usa Estudios",
            scopedCollectionIDs: [col.id]
        )
        let engine2 = MockAgentEngine(scriptedTurns: [[.contentDelta("Listo."), .finished(usage: nil)]])
        let loop2 = AgentLoopActor(engine: engine2, knowledgeRepository: kRepo)
        var specialistSteps: [String] = []
        for try await ev in loop2.runTurn(
            history: [ChatMessage(role: .user, content: "Háblame de la Biblia y Génesis")],
            persona: specialist
        ) {
            if case .stepAdded(let s) = ev { specialistSteps.append(s.toolName) }
        }
        XCTAssertTrue(specialistSteps.contains("knowledge_recall"))
    }

    func testParallelSwarmDelegateRunsSpecializedAgentsConcurrently() async throws {
        actor ConcurrentSwarmMockEngine: LLMEngine {
            private var mainCallCount = 0
            private var activeConcurrent = 0
            var peakConcurrent = 0

            var isRunning: Bool { true }
            func start(with model: LocalModel) async throws {}
            func stop() async {}
            func embeddings(for text: [String]) async throws -> [[Float]] { [] }

            private func beginCall(messages: [ChatMessage]) -> (isWorker: Bool, mainTurn: Int, rolePrompt: String) {
                let sys = messages.first(where: { $0.role == .system })?.content ?? ""
                if sys.contains("miembro especializado de un equipo paralelo") {
                    activeConcurrent += 1
                    peakConcurrent = max(peakConcurrent, activeConcurrent)
                    return (true, -1, sys)
                } else {
                    let turn = mainCallCount
                    mainCallCount += 1
                    return (false, turn, sys)
                }
            }

            private func endWorkerCall() {
                activeConcurrent -= 1
            }

            nonisolated func chat(
                messages: [ChatMessage],
                parameters: ChatCompletionParameters
            ) -> AsyncThrowingStream<GenerationEvent, Error> {
                AsyncThrowingStream { continuation in
                    Task {
                        let info = await self.beginCall(messages: messages)
                        if info.isWorker {
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            let answer: String
                            if info.rolePrompt.contains("Letrista") {
                                answer = "Estrofa 1: Luz sobre los cerros."
                            } else if info.rolePrompt.contains("Compositor") {
                                answer = "Progresión: Am - F - C - G a 92 BPM."
                            } else {
                                answer = "Revisión: Métrica octosílaba sólida."
                            }
                            await self.endWorkerCall()
                            continuation.yield(.contentDelta(answer))
                            continuation.yield(.finished(usage: nil))
                            continuation.finish()
                        } else if info.mainTurn == 0 {
                            let swarmArgs = #"""
                            {
                              "team_goal": "Componer una canción original",
                              "agents": [
                                {"role": "Agente 1 · Letrista", "task": "Escribe la primera estrofa"},
                                {"role": "Agente 2 · Compositor", "task": "Propón acordes y tempo"},
                                {"role": "Agente 3 · Crítico Musical", "task": "Evalúa métrica y estructura"}
                              ]
                            }
                            """#
                            continuation.yield(.toolCalls([
                                ToolCallRequest(id: "swarm_1", name: "swarm_delegate", arguments: swarmArgs)
                            ]))
                            continuation.yield(.finished(usage: nil))
                            continuation.finish()
                        } else {
                            let toolObs = messages.last(where: { $0.role == .tool })?.content ?? ""
                            let summary = "Canción integrada -> " + (toolObs.contains("92 BPM") && toolObs.contains("cerros") ? "Equipo completo" : "Incompleto")
                            continuation.yield(.contentDelta(summary))
                            continuation.yield(.finished(usage: nil))
                            continuation.finish()
                        }
                    }
                }
            }
        }

        let engine = ConcurrentSwarmMockEngine()
        let loop = AgentLoopActor(engine: engine)
        var finalText = ""
        var completedSwarmOutput = ""

        for try await event in loop.runTurn(
            history: [ChatMessage(role: .user, content: "Arma un equipo de agentes para escribir una canción")]
        ) {
            switch event {
            case .stepUpdated(let s) where s.toolName == "swarm_delegate" && s.status == .completed:
                completedSwarmOutput = s.output ?? ""
            case .contentDelta(let d):
                finalText += d
            default:
                break
            }
        }

        let peak = await engine.peakConcurrent
        XCTAssertGreaterThanOrEqual(peak, 2, "Los agentes deben ejecutarse en paralelo real (pico observado: \(peak))")
        XCTAssertTrue(completedSwarmOutput.contains("### Informe de Agente 1 · Letrista"))
        XCTAssertTrue(completedSwarmOutput.contains("### Informe de Agente 2 · Compositor"))
        XCTAssertTrue(completedSwarmOutput.contains("### Informe de Agente 3 · Crítico Musical"))
        XCTAssertEqual(finalText, "Canción integrada -> Equipo completo")
    }

    func testMailTrashSafetyBeltBlocksProtectedAndWildcardSenders() {
        let part = MailTrashSendersTool.partitionSenders([
            "DaviPlata <novedades@beneficios.davivienda.com>",
            "serviciopse@achcolombia.com.co",
            "NotificacionesBDB@bancodebogota.net",
            "@gmail.com",
            "LinkedIn <updates-noreply@linkedin.com>",
            "App Store <no_reply@email.apple.com>"
        ])
        XCTAssertEqual(part.allowed, [
            "novedades@beneficios.davivienda.com",
            "updates-noreply@linkedin.com"
        ])
        XCTAssertEqual(part.blocked.count, 4)
    }

    func testNewsRadarParsesRichRSSAndFiltersLotteryNoise() {
        let sampleRSS = """
        <rss><channel>
          <item>
            <title>Resultado del chance Astro Luna y sorteo de hoy</title>
            <pubDate>Tue, 24 Nov 2026 18:00:00 GMT</pubDate>
            <source url="https://ejemplo.co">Loterías</source>
          </item>
          <item>
            <title>Colombia impulsa centros de datos de inteligencia artificial en Bogotá - El Tiempo</title>
            <pubDate>Tue, 24 Nov 2026 18:30:00 GMT</pubDate>
            <source url="https://www.eltiempo.com">El Tiempo</source>
            <description>&lt;a href="#"&gt;Inversión supera los 400 millones de dólares en infraestructura cloud regional.&lt;/a&gt;</description>
          </item>
        </channel></rss>
        """
        let filtered = NewsRadarTool.parseRichRSS(xml: sampleRSS, allowLottery: false)
        XCTAssertEqual(filtered.count, 1)
        XCTAssertTrue(filtered[0].contains("centros de datos de inteligencia artificial"))
        XCTAssertTrue(filtered[0].contains("[El Tiempo](https://www.eltiempo.com)"))
        XCTAssertTrue(filtered[0].contains("400 millones"))

        let structured = NewsRadarTool.parseRichRSSItems(xml: sampleRSS, allowLottery: false)
        XCTAssertEqual(structured.count, 1)
        XCTAssertEqual(structured.first?.source, "El Tiempo")
        XCTAssertEqual(structured.first?.sourceURL, "https://www.eltiempo.com")
        XCTAssertFalse(structured.first?.title.hasSuffix(" - El Tiempo") == true)
        XCTAssertNotNil(structured.first?.publishedAt)
        XCTAssertTrue(structured.first?.summary?.contains("400 millones") == true)

        let withLottery = NewsRadarTool.parseRichRSS(xml: sampleRSS, allowLottery: true)
        XCTAssertEqual(withLottery.count, 2)
    }

    func testWebFetchReaderModeBM25SniperAndScratchpadZoom() async throws {
        var fillerParagraphs = ""
        for i in 1...18 {
            fillerParagraphs += "<p>Párrafo general número \(i) sobre historia de la navegación marítima antigua y rutas comerciales del siglo dieciséis en el Atlántico.</p>\n"
        }
        let html = """
        <html>
          <head><title>Informe Especial de Tecnología</title></head>
          <body>
            <nav>Menú Principal · Iniciar sesión · Suscríbete ahora · Aceptar cookies</nav>
            <article>
              <h1>Avances del Año en Computación</h1>
              <p>Resumen inicial del reporte anual sobre hardware moderno y arquitectura eficiente para equipos portátiles.</p>
              \(fillerParagraphs)
              <h2>Salto en Semiconductores Fotónicos</h2>
              <p>Los nuevos semiconductores fotónicos reducen el consumo térmico en un 62 por ciento al transmitir datos con pulsos de luz láser.</p>
            </article>
            <footer>Todos los derechos reservados · Política de privacidad</footer>
          </body>
        </html>
        """
        let extracted = WebFetchTool.extractReaderBlocks(from: html)
        XCTAssertEqual(extracted.title, "Informe Especial de Tecnología")
        XCTAssertFalse(extracted.blocks.joined(separator: " ").contains("Menú Principal"))

        let page = await WebScratchpad.shared.store(
            url: "https://ejemplo.tech/informe-2026",
            title: extracted.title,
            blocks: extracted.blocks
        )
        let digest = WebFetchTool.renderDigest(page: page, focus: "semiconductores fotónicos láser", maxChars: 950)
        XCTAssertTrue(digest.contains("semiconductores fotónicos"))
        XCTAssertTrue(digest.contains("doc_id=\"\(page.docID)\""))
        XCTAssertLessThanOrEqual(digest.count, 1_100)

        let zoomOut = try await WebFetchTool().execute(arguments: [
            "doc_id": page.docID,
            "focus": "navegación marítima Atlántico"
        ])
        XCTAssertTrue(zoomOut.contains("navegación marítima"))
    }

    func testProactiveToolHistoryFoldingPreventsContextExplosion() {
        let oldHuge = String(repeating: "A", count: 4_000)
        let freshMedium = String(repeating: "B", count: 2_200)
        var history: [ChatMessage] = [
            ChatMessage(role: .system, content: "Sistema"),
            ChatMessage(role: .user, content: "Analiza las noticias"),
            ChatMessage(role: .tool, content: oldHuge, toolCallID: "t1", toolName: "web_fetch"),
            ChatMessage(role: .assistant, content: "Voy por una fuente más"),
            ChatMessage(role: .tool, content: freshMedium, toolCallID: "t2", toolName: "news_radar")
        ]
        AgentLoopActor.proactivelyFoldToolHistory(&history, freshStartIndex: 4)
        XCTAssertLessThan(history[2].content.count, 850)
        XCTAssertTrue(history[2].content.contains("plegada automáticamente"))
        XCTAssertEqual(history[4].content.count, 2_200)
    }

    func testLLMContextRelayCompactorDistillsLongSessionAndPersistsCheckpoint() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("mem.sqlite")
        let chatRepo = try ChatRepository.open(at: dbURL)
        let repo = try MemoryRepository.open(at: dbURL)
        let coordinator = MemoryCoordinator(repository: repo)
        let convID = UUID()
        try await chatRepo.createConversation(Conversation(id: convID, title: "Misión Larga"))

        let engine = MockAgentEngine(scriptedTurns: [
            [
                .contentDelta("Objetivo: Refactorizar motor. Editado: LlamaEngine.swift. Descartado: sockets TCP. Pendiente: correr swift test."),
                .finished(usage: nil)
            ]
        ])

        var history: [ChatMessage] = [ChatMessage(role: .system, content: "Sistema Base")]
        for i in 1...14 {
            history.append(ChatMessage(role: .user, content: "Paso \(i): " + String(repeating: "detalle técnico ", count: 40)))
            history.append(ChatMessage(role: .assistant, content: "Completado paso \(i): " + String(repeating: "código verificado ", count: 40)))
        }
        let initialCount = history.count

        let (stream, cont) = AsyncThrowingStream<AgentTurnEvent, Error>.makeStream()
        let newFresh = await AgentLoopActor.compactHistoryWithLLMRelayIfNeeded(
            &history,
            freshStartIndex: history.count - 2,
            charHorizon: 5_000,
            messageHorizon: 12,
            engine: engine,
            memoryCoordinator: coordinator,
            conversationID: convID,
            continuation: cont
        )
        cont.finish()
        var steps: [AgentToolStep] = []
        for try await ev in stream {
            if case .stepUpdated(let s) = ev { steps.append(s) }
        }

        XCTAssertNotNil(newFresh)
        XCTAssertLessThan(history.count, initialCount)
        XCTAssertEqual(history[0].role, .system)
        XCTAssertEqual(history[1].role, .user)
        XCTAssertTrue(history[1].content.contains("Paso 1:"))
        XCTAssertTrue(history[2].content.contains("[ACTA DE RELEVO TÉCNICO"))
        XCTAssertTrue(history[2].content.contains("LlamaEngine.swift"))
        XCTAssertEqual(steps.first?.toolName, "context_relay")
        let savedSummary = try await repo.summary(for: convID)
        XCTAssertEqual(savedSummary?.summaryText.contains("LlamaEngine.swift"), true)
    }

    func testLiveUnixSocketEndToEndToolLoopIfEngineRunning() async throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_LIVE_TEST"] == "1" else {
            throw XCTSkip("Activa LOCALMIND_LIVE_TEST=1 para correr el test contra llama-server en vivo")
        }
        let sockPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("LocalMind/run/engine.sock").path
        guard FileManager.default.fileExists(atPath: sockPath) else {
            throw XCTSkip("engine.sock no está activo")
        }

        let engine = LlamaEngine(binaryURL: URL(fileURLWithPath: "/usr/bin/true"), socketPath: sockPath)
        let loop = AgentLoopActor(engine: engine)
        var executedTools: [String] = []
        var finalAnswer = ""

        let prompt = "Usa la herramienta fs_list para listar /tmp/localmind-demo/project y dime en una línea si ves el archivo project.yml."
        for try await event in loop.runTurn(history: [ChatMessage(role: .user, content: prompt)]) {
            switch event {
            case .stepUpdated(let step) where step.status == .completed:
                executedTools.append(step.toolName)
            case .contentDelta(let d):
                finalAnswer += d
            default:
                break
            }
        }

        XCTAssertTrue(executedTools.contains("fs_list"), "Debería haber invocado fs_list en vivo")
        XCTAssertTrue(finalAnswer.lowercased().contains("project.yml"), "Respuesta final: \(finalAnswer)")
    }

    func testLivePeriodistaNewsRadarEndToEndIfEngineRunning() async throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_LIVE_TEST"] == "1" else {
            throw XCTSkip("Activa LOCALMIND_LIVE_TEST=1 para correr el test de Periodista en vivo")
        }
        let sockPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("LocalMind/run/engine.sock").path
        guard FileManager.default.fileExists(atPath: sockPath) else {
            throw XCTSkip("engine.sock no está activo")
        }

        let engine = LlamaEngine(binaryURL: URL(fileURLWithPath: "/usr/bin/true"), socketPath: sockPath)
        let loop = AgentLoopActor(engine: engine)
        let periodista = AgentPersona(
            name: "Periodista",
            icon: "newspaper.fill",
            systemInstructions: "Invoca SIEMPRE PRIMERO news_radar con topics=[\"Colombia actualidad\", \"tecnologia inteligencia artificial\"] y country=\"CO\". Si necesitas profundizar en 1 articulo real usa web_fetch con focus. Sintetiza por secciones con citas [Medio](url) y cierra con Fuentes consultadas."
        )

        var executedTools: [String] = []
        var finalAnswer = ""
        var lastUsage: GenerationUsage?
        let t0 = Date()

        for try await event in loop.runTurn(
            history: [ChatMessage(role: .user, content: "amigo querido dame un analisis de las noticias de hoy en colombia y en el mundo de la tecnologia :D por favor")],
            persona: periodista
        ) {
            switch event {
            case .stepUpdated(let step) where step.status == .completed:
                executedTools.append("\(step.toolName)(\(step.output?.count ?? 0)c)")
            case .contentDelta(let d):
                finalAnswer += d
            case .replaceContent(let r):
                finalAnswer = r
            case .finished(let usage):
                lastUsage = usage
            default:
                break
            }
        }

        let elapsed = String(format: "%.1fs", Date().timeIntervalSince(t0))
        print("LIVE_PERIODISTA_TOOLS=\(executedTools) ELAPSED=\(elapsed) PROMPT_TOKENS=\(lastUsage?.promptTokens ?? -1)")
        print("LIVE_PERIODISTA_PREVIEW=\(String(finalAnswer.prefix(420)))")

        XCTAssertFalse(executedTools.isEmpty)
        XCTAssertGreaterThan(finalAnswer.count, 150)
    }

    // MARK: - General Executable Skills (`skill_forge` / `skill_run`) & Data-Bound Artifacts (`artifact_create`)

    func testForgedSkillStoreAndExecutablePythonSkillRoundTrip() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind_skills_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = ForgedSkillStore(rootDirectory: tmpRoot)
        let forgeTool = SkillForgeTool(store: store)
        let runTool = SkillRunTool(store: store)
        let listTool = SkillListTool(store: store)

        let pyScript = """
        import os, json
        args = json.loads(os.environ.get("SKILL_ARGS_JSON", "{}"))
        nums = args.get("numbers", [2, 4, 6])
        print(json.dumps({"count": len(nums), "sum": sum(nums)}))
        """

        let forgeOut = try await forgeTool.execute(arguments: [
            "slug": "Analisis Numerico Rapido",
            "name": "Análisis Numérico Rápido",
            "description": "Suma y resume vectores numéricos en Python local.",
            "instructions": "Invoca `skill_run` pasando `numbers`.",
            "script_language": "python",
            "script_code": pyScript,
        ])
        XCTAssertTrue(forgeOut.contains("analisis-numerico-rapido"))

        let listOut = try await listTool.execute(arguments: [:])
        XCTAssertTrue(listOut.contains("analisis-numerico-rapido"))
        XCTAssertTrue(listOut.contains("ejecutable (run.py)"))

        let runOut = try await runTool.execute(arguments: [
            "slug": "analisis-numerico-rapido",
            "args": ["numbers": [10, 20, 35]],
        ])
        XCTAssertTrue(runOut.contains("\"sum\": 65"), "Salida real: \(runOut)")

        // Safety belt: forbid scripts that attempt to send/reply Apple Mail
        do {
            _ = try store.forgeSkill(
                rawSlug: "unsafe-mail",
                name: "Unsafe",
                description: "Bad",
                instructions: "Bad",
                scriptLanguage: "bash",
                scriptCode: "osascript -e 'tell application \"Mail\" to send outgoingMsg'"
            )
            XCTFail("Debió bloquear script que intenta enviar correos")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("prohibido enviar"))
        }
    }

    func testArtifactCreateInjectsDatasetSafelyWithoutTemplates() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind_artifacts_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let datasetURL = tmpDir.appendingPathComponent("sample_mail.json")
        let sampleDataset = """
        {"analyzed_messages": 120, "senders": [{"sender": "Promo </script><script>alert(1)", "count": 42}]}
        """
        try sampleDataset.write(to: datasetURL, atomically: true, encoding: .utf8)

        let tool = ArtifactCreateTool(artifactsDirectory: tmpDir, autoOpenBrowser: false)
        let customHTML = """
        <div id="app"></div>
        <script>
        const d = window.__DATASET__;
        document.getElementById('app').textContent = String(d.analyzed_messages);
        </script>
        """
        let result = try await tool.execute(arguments: [
            "title": "Tablero Libre",
            "html": customHTML,
            "dataset_path": datasetURL.path,
            "open_in_browser": false,
        ])
        XCTAssertTrue(result.contains("ARTIFACT_PATH:"))

        let pathLine = try XCTUnwrap(result.components(separatedBy: .newlines).first(where: { $0.hasPrefix("ARTIFACT_PATH:") }))
        let htmlPath = pathLine.replacingOccurrences(of: "ARTIFACT_PATH:", with: "").trimmingCharacters(in: .whitespaces)
        let generated = try String(contentsOfFile: htmlPath, encoding: .utf8)

        XCTAssertTrue(generated.contains("<!DOCTYPE html>"))
        XCTAssertTrue(generated.contains("window.__DATASET__ = "))
        XCTAssertFalse(generated.contains("Promo </script>"), "Debe escapar </script> dentro del JSON inyectado")
        XCTAssertTrue(generated.contains("Promo <\\/script>"))
    }

    // Regresión del fallo real de producción: el modelo clasificó todo con `swarm_classify_dataset`
    // pero invocó `artifact_create` SIN `dataset_path` → el HTML referenciaba window.__DATASET__ vacío.
    // El harness debe auto-rescatar el dataset más reciente en vez de abrir un dashboard vacío.
    func testArtifactCreateAutoRescuesRecentDatasetWhenModelForgetsDatasetPath() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact_autods_\(UUID().uuidString)", isDirectory: true)
        let datasetsDir = tmpRoot.appendingPathComponent("datasets", isDirectory: true)
        try FileManager.default.createDirectory(at: datasetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let dataset = """
        {"total_messages": 26354, "category_totals": {"PROTEGER": {"count": 10994}}, "senders": [{"name": "PSE", "category": "PROTEGER"}]}
        """
        try dataset.write(to: datasetsDir.appendingPathComponent("mail_inspect_latest.json"), atomically: true, encoding: .utf8)

        let tool = ArtifactCreateTool(
            artifactsDirectory: tmpRoot.appendingPathComponent("artifacts"),
            autoOpenBrowser: false,
            datasetsDirectory: datasetsDir.path
        )
        let html = """
        <!DOCTYPE html><html><head></head><body><div id="kpi"></div>
        <script>
        const d = window.__DATASET__;
        if (!d) { document.body.innerHTML = 'Error: no dataset'; }
        else { document.getElementById('kpi').textContent = String(d.total_messages); }
        </script></body></html>
        """
        // Sin dataset_path — exactamente lo que hizo el modelo en producción
        let result = try await tool.execute(arguments: [
            "title": "Dashboard Olvidadizo",
            "html": html,
            "open_in_browser": false,
        ])
        XCTAssertTrue(result.contains("ARTIFACT_PATH:"), result)
        XCTAssertTrue(result.contains("auto-rescatado"), "Debe avisar que auto-inyectó el dataset: \(result)")
        XCTAssertTrue(result.contains("total_messages"), "Debe listar las claves reales del dataset: \(result)")

        let pathLine = try XCTUnwrap(result.components(separatedBy: .newlines).first(where: { $0.hasPrefix("ARTIFACT_PATH:") }))
        let htmlPath = pathLine.replacingOccurrences(of: "ARTIFACT_PATH:", with: "").trimmingCharacters(in: .whitespaces)
        let generated = try String(contentsOfFile: htmlPath, encoding: .utf8)
        XCTAssertTrue(generated.contains("window.__DATASET__ = "), "El dataset debió quedar inyectado a pesar del olvido del modelo")
        XCTAssertTrue(generated.contains("26354"))
    }

    // Regresión del fallo real del 27-nov: el modelo escribió `JSON.parse(__DATASET__)` sobre el objeto
    // inyectado → SyntaxError en la primera línea → todos los KPIs del dashboard quedaron en "—".
    // El truco toString de la inyección debe hacer que ese patrón sobreviva, y el validador JS no debe bloquearlo.
    func testArtifactCreateSurvivesJSONParseAntiPatternAndValidatesWithRealEngine() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact_jsc_\(UUID().uuidString)", isDirectory: true)
        let datasetsDir = tmpRoot.appendingPathComponent("datasets", isDirectory: true)
        try FileManager.default.createDirectory(at: datasetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let dataset = #"{"total_messages": 26362, "senders": [{"name": "PSE", "category": "PROTEGER", "count": 969}]}"#
        try dataset.write(to: datasetsDir.appendingPathComponent("mail_inspect_latest.json"), atomically: true, encoding: .utf8)

        let tool = ArtifactCreateTool(
            artifactsDirectory: tmpRoot.appendingPathComponent("artifacts"),
            autoOpenBrowser: false,
            datasetsDirectory: datasetsDir.path
        )
        // Exactamente el patrón que escribió Qwen en producción
        let html = """
        <!DOCTYPE html><html><head></head><body><div id="kpi">—</div>
        <script>
        const dataset = (typeof __DATASET__ !== 'undefined') ? JSON.parse(__DATASET__) : {};
        document.getElementById('kpi').textContent = String(dataset.total_messages || 0);
        </script></body></html>
        """
        let result = try await tool.execute(arguments: [
            "title": "AntiPattern JSONParse",
            "html": html,
            "open_in_browser": false,
        ])
        XCTAssertTrue(result.contains("ARTIFACT_PATH:"), "El patrón JSON.parse(obj) debe sobrevivir gracias al toString trick: \(result)")
    }

    func testArtifactCreateRejectsGenuinelyBrokenJSWithExactError() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact_badjs_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let datasetsDir = tmpRoot.appendingPathComponent("datasets", isDirectory: true)
        try FileManager.default.createDirectory(at: datasetsDir, withIntermediateDirectories: true)
        try #"{"total_messages": 10, "senders": []}"#.write(to: datasetsDir.appendingPathComponent("ds.json"), atomically: true, encoding: .utf8)

        let tool = ArtifactCreateTool(artifactsDirectory: tmpRoot, autoOpenBrowser: false, datasetsDirectory: datasetsDir.path)
        let html = """
        <!DOCTYPE html><html><head></head><body><div id="kpi">—</div>
        <script>
        const d = window.__DATASET__;
        renderEverythingTotallyUndefinedFunction(d.senders);
        </script></body></html>
        """
        let result = try await tool.execute(arguments: [
            "title": "JS Roto",
            "html": html,
            "open_in_browser": false,
        ])
        XCTAssertTrue(result.contains("Error recuperable"), "JS genuinamente roto debe devolver error recuperable: \(result)")
        XCTAssertTrue(result.contains("renderEverythingTotallyUndefinedFunction") || result.contains("undefined"), "Debe incluir el error exacto del motor: \(result)")
        XCTAssertFalse(result.contains("ARTIFACT_PATH:"), "No debe escribir artifact con JS roto")
    }

    func testArtifactCreateFailsRecoverablyWhenNoDatasetExistsAtAll() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("artifact_nods_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let tool = ArtifactCreateTool(
            artifactsDirectory: tmpRoot,
            autoOpenBrowser: false,
            datasetsDirectory: tmpRoot.path // vacío, sin .json
        )
        let result = try await tool.execute(arguments: [
            "title": "Sin Datos",
            "html": "<html><body><script>const d = window.__DATASET__;</script></body></html>",
            "open_in_browser": false,
        ])
        XCTAssertTrue(result.contains("Error recuperable"), "Debe devolver error recuperable, no abrir un artifact vacío: \(result)")
        XCTAssertFalse(result.contains("ARTIFACT_PATH:"), "No debe crear ningún artifact sin datos")
    }

    func testMailInspectAggregateWritesStructuredDatasetJSON() throws {
        let tmpJSON = FileManager.default.temporaryDirectory
            .appendingPathComponent("mail_ds_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpJSON) }

        let report = MailInspectTool.aggregateMailColumns(
            senders: ["Kilo <kilocode@substack.com>", "Kilo <kilocode@substack.com>", "PSE <serviciopse@achcolombia.com.co>"],
            subjects: ["AI Agents", "Code Cost", "Comprobante PSE"],
            sizes: [1_048_576, 524_288, 262_144],
            reads: [false, true, true],
            scopeTitle: "Bandeja Unificada",
            topLimit: 10,
            excludeRecentDays: 10,
            totalBoxCount: 15,
            excludedRecentCount: 12,
            accountBreakdowns: [["name": "Google", "count": 15, "unread": 4]],
            datasetOutputPath: tmpJSON.path
        )

        XCTAssertTrue(report.contains("Excluidos 12 correos recientes de los últimos 10 días"))
        XCTAssertTrue(report.contains(tmpJSON.path))

        let jsonData = try Data(contentsOf: tmpJSON)
        let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        XCTAssertEqual(parsed["analyzed_messages"] as? Int, 3)
        XCTAssertEqual(parsed["excluded_recent_messages"] as? Int, 12)
        let senders = try XCTUnwrap(parsed["senders"] as? [[String: Any]])
        XCTAssertEqual(senders.count, 2)
        XCTAssertEqual(senders.first?["email"] as? String, "kilocode@substack.com")
        XCTAssertEqual(senders.last?["protected"] as? Bool, true)
    }

    func testLiveLocalAgentDesignsCustomArtifactAndForgesSkillEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["LOCALMIND_LIVE_TEST"] == "1" else {
            throw XCTSkip("Activa LOCALMIND_LIVE_TEST=1 para probar generación real con Qwen/Inkling")
        }
        let sockPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("LocalMind/run/engine.sock").path
        guard FileManager.default.fileExists(atPath: sockPath) else {
            throw XCTSkip("engine.sock no está activo")
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind_live_skill_artifact_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)

        let dsURL = tmpRoot.appendingPathComponent("demo_inbox.json")
        let demoJSON = """
        {
          "scope": "Bandeja Unificada",
          "excluded_recent_days": 10,
          "excluded_recent_messages": 200,
          "total_messages": 26347,
          "analyzed_messages": 26347,
          "total_unread": 8281,
          "total_mb": 3035.8,
          "unique_senders": 2597,
          "accounts": [
            {"name": "Google (user@example.com)", "count": 23978, "unread": 7804},
            {"name": "Exchange (user@example.net)", "count": 2201, "unread": 399}
          ],
          "senders": [
            {"rank": 1, "name": "Mercado Libre", "sender": "Mercado Libre <no-responder@mercadolibre.com>", "email": "no-responder@mercadolibre.com", "count": 1280, "unread": 370, "mb": 40.5, "protected": false, "sample_subjects": ["Ofertas relámpago de la semana"]},
            {"rank": 2, "name": "PSE", "sender": "PSE <serviciopse@achcolombia.com.co>", "email": "serviciopse@achcolombia.com.co", "count": 969, "unread": 312, "mb": 22.3, "protected": true, "sample_subjects": ["PSE - Transacción Aprobada"]},
            {"rank": 3, "name": "Kilo", "sender": "Kilo <kilocode@substack.com>", "email": "kilocode@substack.com", "count": 386, "unread": 289, "mb": 38.6, "protected": false, "sample_subjects": ["Seven-Agent Marketing Team in Kilo Desktop", "AI Code Change Cost"]}
          ]
        }
        """
        try demoJSON.write(to: dsURL, atomically: true, encoding: .utf8)

        let isolatedSkills = ForgedSkillStore(rootDirectory: tmpRoot.appendingPathComponent("skills"))
        var registry = ToolRegistry(tools: BuiltInTools.all())
        registry.register(ArtifactCreateTool(artifactsDirectory: tmpRoot.appendingPathComponent("artifacts"), autoOpenBrowser: false))
        registry.register(SkillForgeTool(store: isolatedSkills))
        registry.register(SkillListTool(store: isolatedSkills))
        registry.register(SkillRunTool(store: isolatedSkills))

        let engine = LlamaEngine(binaryURL: URL(fileURLWithPath: "/usr/bin/true"), socketPath: sockPath)
        let loop = AgentLoopActor(engine: engine, registry: registry)
        let triajePersona = AgentPersona(
            name: "Triaje de Correo",
            icon: "envelope.fill",
            systemInstructions: "Cuando tengas un dataset de correo sin categorías: 1) Invoca `swarm_classify_dataset` pasando `dataset_path`, `items_key: \"senders\"` y `categories: [\"BASURA\", \"PUBLICIDAD\", \"INTERESANTE\", \"PROTEGER\"]`. 2) Luego invoca `artifact_create` (`open_in_browser: false`) pasando `dataset_path` y diseñando un dashboard dark-mode usando `dataset.total_messages`, `s.name`, `s.category` y `s.reason`."
        )

        let prompt = "Ya está listo el dataset crudo en `\(dsURL.path)`. Clasifícalo con tu Swarm y ábreme el dashboard HTML interactivo."

        var calledTools: [String] = []
        var artifactPath: String?
        for try await event in loop.runTurn(
            history: [ChatMessage(role: .user, content: prompt)],
            persona: triajePersona
        ) {
            switch event {
            case .stepAdded(let step):
                if step.status == .awaitingUserInput {
                    Task { await loop.broker.resolveUserAnswer(stepID: step.id, answer: "Solo el dashboard por ahora, gracias.") }
                } else if step.status == .awaitingApproval {
                    Task { await loop.broker.resolveApproval(stepID: step.id, approved: false) }
                }
            case .stepUpdated(let step) where step.status == .completed:
                calledTools.append(step.toolName)
                if step.toolName == "artifact_create",
                   let out = step.output,
                   let pLine = out.components(separatedBy: .newlines).first(where: { $0.hasPrefix("ARTIFACT_PATH:") }) {
                    artifactPath = pLine.replacingOccurrences(of: "ARTIFACT_PATH:", with: "").trimmingCharacters(in: .whitespaces)
                }
            default:
                break
            }
        }

        let enriched = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: dsURL)) as? [String: Any])
        let enrichedSenders = try XCTUnwrap(enriched["senders"] as? [[String: Any]])
        let assignedCats = enrichedSenders.compactMap { $0["category"] as? String }
        print("LIVE_3STEP_TOOLS=\(calledTools) ASSIGNED_CATS=\(assignedCats)")

        XCTAssertTrue(calledTools.contains("swarm_classify_dataset"), "Debió clasificar con swarm_classify_dataset: \(calledTools)")
        XCTAssertTrue(calledTools.contains("artifact_create"), "Debió generar artifact_create: \(calledTools)")
        XCTAssertEqual(assignedCats.count, 3, "Las 3 filas deben tener categoría real, 0 Undefined")
        let htmlFile = try XCTUnwrap(artifactPath)
        let htmlText = try String(contentsOfFile: htmlFile, encoding: .utf8)
        XCTAssertTrue(htmlText.contains("window.__DATASET__"))
        XCTAssertTrue(htmlText.contains("\"category\""))
    }

    func testSwarmClassifyDatasetEnrichesEveryRowAndGuardianRescuesProtected() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind_swarm_cls_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let dsURL = tmpDir.appendingPathComponent("mail_test.json")
        _ = MailInspectTool.aggregateMailColumns(
            senders: [
                "Mercado Libre <no-responder@mercadolibre.com>",
                "PSE <serviciopse@achcolombia.com.co>",
                "Kilo <kilocode@substack.com>",
            ],
            subjects: ["Oferta relámpago", "Comprobante PSE aprobado", "Seven-Agent Team"],
            sizes: [2_097_152, 1_048_576, 524_288],
            reads: [false, true, false],
            scopeTitle: "Bandeja Unificada",
            topLimit: 10,
            datasetOutputPath: dsURL.path
        )

        // Mock engine attempts to misclassify protected PSE as BASURA -> Guardian must override to PROTEGER!
        let mock = MockAgentEngine(scriptedTurns: [
            [
                .toolCalls([
                    ToolCallRequest(
                        id: "cls_1",
                        name: "swarm_classify_dataset",
                        arguments: """
                        {"dataset_path":"\(dsURL.path)","items_key":"senders","categories":["BASURA","PUBLICIDAD","INTERESANTE","PROTEGER"],"criteria":"Clasifica remitentes"}
                        """
                    )
                ]),
                .finished(usage: nil),
            ],
            // Worker batch call inside swarm_classify_dataset
            [
                .contentDelta("""
                [{"i":0,"category":"PUBLICIDAD","reason":"Promociones comerciales"},{"i":1,"category":"BASURA","reason":"Error intencional sobre PSE"},{"i":2,"category":"INTERESANTE","reason":"Boletín de IA y agentes"}]
                """),
                .finished(usage: nil),
            ],
            // Final synthesis turn
            [
                .contentDelta("Clasificación completada."),
                .finished(usage: nil),
            ],
        ])

        let loop = AgentLoopActor(engine: mock)
        for try await _ in loop.runTurn(history: [ChatMessage(role: .user, content: "Clasifica mi correo")]) {}

        let enrichedData = try Data(contentsOf: dsURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: enrichedData) as? [String: Any])
        XCTAssertEqual(root["total_messages"] as? Int, 3)
        let senders = try XCTUnwrap(root["senders"] as? [[String: Any]])
        XCTAssertEqual(senders.count, 3)
        XCTAssertEqual(senders[0]["name"] as? String, "Mercado Libre")
        XCTAssertEqual(senders[0]["category"] as? String, "PUBLICIDAD")
        XCTAssertEqual(senders[1]["category"] as? String, "PROTEGER", "El Guardián debió rescatar a PSE de BASURA -> PROTEGER")
        XCTAssertEqual(senders[2]["category"] as? String, "INTERESANTE")
        XCTAssertNotNil(root["category_totals"])
    }

    // Regresión del desalineamiento visto en producción: los `reason` aparecían corridos una fila.
    // El modelo puede romper los índices numéricos, pero mientras copie la llave `k` (email) de cada fila,
    // los veredictos deben atarse a la fila correcta.
    func testSwarmClassifyDatasetAlignsByEchoKeyEvenWhenIndicesAreWrong() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind_swarm_key_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let dsURL = tmpDir.appendingPathComponent("mail_keys.json")
        _ = MailInspectTool.aggregateMailColumns(
            senders: [
                "Mercado Libre <no-responder@mercadolibre.com>",
                "Kilo <kilocode@substack.com>",
                "Skool <noreply@skool.com>",
            ],
            subjects: ["Oferta relámpago", "Seven-Agent Team", "Weekly digest"],
            sizes: [2_097_152, 1_048_576, 524_288],
            reads: [false, true, false],
            scopeTitle: "Bandeja Unificada",
            topLimit: 10,
            datasetOutputPath: dsURL.path
        )

        // Índices deliberadamente ROTOS (rotados), pero llaves `k` correctas:
        // el veredicto de cada fila debe atarse por llave, no por índice.
        let mock = MockAgentEngine(scriptedTurns: [
            [
                .toolCalls([
                    ToolCallRequest(
                        id: "cls_1",
                        name: "swarm_classify_dataset",
                        arguments: """
                        {"dataset_path":"\(dsURL.path)","items_key":"senders","categories":["BASURA","PUBLICIDAD","INTERESANTE","PROTEGER"],"criteria":"Clasifica remitentes"}
                        """
                    )
                ]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("""
                [{"i":0,"k":"kilocode@substack.com","category":"INTERESANTE","reason":"Boletín técnico de IA"},{"i":1,"k":"noreply@skool.com","category":"PUBLICIDAD","reason":"Comunidad y cursos masivos"},{"i":2,"k":"no-responder@mercadolibre.com","category":"PUBLICIDAD","reason":"Promociones comerciales"}]
                """),
                .finished(usage: nil),
            ],
            [
                .contentDelta("Listo."),
                .finished(usage: nil),
            ],
        ])

        let loop = AgentLoopActor(engine: mock)
        for try await _ in loop.runTurn(history: [ChatMessage(role: .user, content: "Clasifica")]) {}

        let enrichedData = try Data(contentsOf: dsURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: enrichedData) as? [String: Any])
        let senders = try XCTUnwrap(root["senders"] as? [[String: Any]])
        XCTAssertEqual(senders.count, 3)
        let byName = Dictionary(uniqueKeysWithValues: senders.compactMap { row -> (String, [String: Any])? in
            guard let n = row["name"] as? String else { return nil }
            return (n, row)
        })
        XCTAssertEqual(byName["Kilo"]?["category"] as? String, "INTERESANTE", "La llave k debió atar el veredicto a Kilo aunque el índice era 0")
        XCTAssertEqual(byName["Kilo"]?["reason"] as? String, "Boletín técnico de IA")
        XCTAssertEqual(byName["Skool"]?["category"] as? String, "PUBLICIDAD")
        XCTAssertEqual(byName["Mercado Libre"]?["reason"] as? String, "Promociones comerciales")
    }

    func testPerBotToolFilteringAndAuthoritativeDenial() async throws {
        let mailOnlyBot = AgentPersona(
            name: "Correo Estricto",
            icon: "envelope.fill",
            tagline: "Solo Mail",
            badgeLabel: "Mail",
            accentColor: .purple,
            isOrchestrator: false,
            systemInstructions: "Solo revisa correo.",
            allowedToolGroups: [.mail]
        )

        let registry = ToolRegistry(tools: BuiltInTools.all())
        let defs = registry.filteredDefinitions(
            forUserText: "ejecuta un comando terminal",
            persona: mailOnlyBot,
            hasTeammates: true,
            forceAll: true
        )
        let exposedNames = Set(defs.map(\.function.name))
        XCTAssertTrue(exposedNames.contains("mail_inspect"))
        XCTAssertFalse(exposedNames.contains("shell_exec"), "Un Bot solo de Mail jamás debe ver shell_exec")
        XCTAssertFalse(exposedNames.contains("web_search"), "Un Bot solo de Mail jamás debe ver web_search")
        XCTAssertFalse(exposedNames.contains("delegate_to_bot"), "Un Bot especialista jamás debe ver delegate_to_bot")

        // Even if the model hallucinates a call to `shell_exec`, AgentLoopActor must deny it authoritatively
        let mock = MockAgentEngine(scriptedTurns: [
            [
                .toolCalls([ToolCallRequest(id: "bad_1", name: "shell_exec", arguments: #"{"command":"echo hi"}"#)]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("No tengo permiso para usar la terminal."),
                .finished(usage: nil),
            ],
        ])
        let loop = AgentLoopActor(engine: mock)
        var deniedStep: AgentToolStep?
        for try await event in loop.runTurn(
            history: [ChatMessage(role: .user, content: "Corre echo hi")],
            persona: mailOnlyBot,
            availableBots: AgentPersona.starterTeam
        ) {
            if case .stepAdded(let step) = event, step.toolName == "shell_exec" {
                deniedStep = step
            }
        }
        XCTAssertEqual(deniedStep?.status, .denied)
    }

    func testOrchestratorDelegatesToSpecialistBotWithIsolatedTools() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind_delegate_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try "Lista de pendientes: revisar Swift 6".write(
            to: tmpDir.appendingPathComponent("notas.txt"),
            atomically: true,
            encoding: .utf8
        )

        let guardian = AgentPersona(
            name: "Guardián",
            icon: "folder.fill",
            tagline: "Archivos locales",
            badgeLabel: "Archivos",
            accentColor: .teal,
            isOrchestrator: false,
            systemInstructions: "Inspecciona archivos en tu carpeta.",
            workingFolderPath: tmpDir.path,
            allowedToolGroups: [.files]
        )

        // Turn 1 (Director): delegates using diacritic-free name "Guardian"
        // Turn 2 (Guardián sub-loop): invokes fs_list on its folder
        // Turn 3 (Guardián sub-loop): synthesizes findings
        // Turn 4 (Director): delivers final reply to user
        let mock = MockAgentEngine(scriptedTurns: [
            [
                .toolCalls([
                    ToolCallRequest(
                        id: "del_1",
                        name: "delegate_to_bot",
                        arguments: #"{"bot_name":"Guardian","task":"Lista los archivos en tu carpeta de trabajo"}"#
                    )
                ]),
                .finished(usage: nil),
            ],
            [
                .toolCalls([
                    ToolCallRequest(
                        id: "sub_1",
                        name: "fs_list",
                        arguments: "{\"path\":\"\(tmpDir.path)\"}"
                    )
                ]),
                .finished(usage: nil),
            ],
            [
                .contentDelta("Encontré el archivo notas.txt en la carpeta."),
                .finished(usage: nil),
            ],
            [
                .contentDelta("Guardián revisó tu carpeta y encontró notas.txt."),
                .finished(usage: nil),
            ],
        ])

        let loop = AgentLoopActor(engine: mock)
        var delegateStep: AgentToolStep?
        var finalText = ""
        for try await event in loop.runTurn(
            history: [ChatMessage(role: .user, content: "Revisa qué hay en mis archivos")],
            persona: .director,
            availableBots: [.director, guardian]
        ) {
            switch event {
            case .stepUpdated(let step) where step.toolName == "delegate_to_bot":
                delegateStep = step
            case .contentDelta(let d):
                finalText += d
            default:
                break
            }
        }

        XCTAssertEqual(delegateStep?.status, .completed)
        XCTAssertTrue(delegateStep?.output?.contains("Informe de Guardián") == true, "Debe incluir el informe del Bot: \(delegateStep?.output ?? "")")
        XCTAssertTrue(delegateStep?.output?.contains("notas.txt") == true)
        XCTAssertTrue(finalText.contains("notas.txt"))
    }
}
