import XCTest
import CoreDomain
import PersistenceStore
@testable import AgentHarness

final class WorkflowRunnerTests: XCTestCase {

    func testTemplateBindingResolvesStepsAndInput() {
        var outputs: [String: String] = [:]
        outputs["paso_1"] = "Resultado uno"
        let rendered = WorkflowRunner.renderTemplate(
            "Input: {{input}} | Previo: {{steps.paso_1.output}}",
            input: "hola",
            stepOutputs: outputs
        )
        XCTAssertEqual(rendered, "Input: hola | Previo: Resultado uno")
    }

    func testTemplateEscapesForJSONEmbedding() {
        let rendered = WorkflowRunner.renderTemplate(
            #"{"q":"{{input}}"}"#,
            input: "línea1\ncon \"comillas\"",
            stepOutputs: [:],
            escapeForJSONString: true
        )
        XCTAssertEqual(rendered, #"{"q":"línea1\ncon \"comillas\""}"#)
        // and it must be parseable JSON
        let obj = try? JSONSerialization.jsonObject(with: Data(rendered.utf8)) as? [String: Any]
        XCTAssertEqual(obj?["q"] as? String, "línea1\ncon \"comillas\"")
    }

    func testJSCodeStepExecutesAndReceivesStepOutputs() {
        let res = WorkflowRunner.executeJSCode(
            source: "function run(input, steps) { return 'in:' + input + '|prev:' + steps.a; }",
            input: "X",
            stepOutputs: ["a": "Y"]
        )
        XCTAssertTrue(res.ok)
        XCTAssertEqual(res.output, "in:X|prev:Y")
    }

    func testJSCodeStepReportsErrors() {
        let res = WorkflowRunner.executeJSCode(source: "throw new Error('boom')", input: "", stepOutputs: [:])
        XCTAssertFalse(res.ok)
        XCTAssertTrue(res.output.contains("boom"))
    }

    func testWorkflowArchitectParsesModelJSON() {
        let raw = """
        Aquí está el flujo:
        {
          "name": "Vigilante de estrenos",
          "description": "Vigila estrenos de ciencia ficción",
          "defaultInput": "películas de ciencia ficción",
          "scheduleKind": "daily",
          "scheduleHour": 8,
          "scheduleMinute": 15,
          "steps": [
            {"id": "s1", "name": "Buscar", "kind": "tool", "toolName": "web_search", "argumentsJSON": "{\\"query\\":\\"{{input}}\\"}"},
            {"id": "s2", "name": "Analizar", "kind": "llm", "promptTemplate": "Analiza {{steps.s1.output}}"}
          ]
        }
        """
        let wf = WorkflowArchitect.parseDraftedWorkflow(raw: raw, fallbackGoal: "fallback")
        XCTAssertEqual(wf.name, "Vigilante de estrenos")
        XCTAssertEqual(wf.steps.count, 2)
        XCTAssertEqual(wf.steps[0].kind, .tool)
        XCTAssertEqual(wf.steps[0].toolName, "web_search")
        XCTAssertEqual(wf.steps[1].kind, .llm)
        XCTAssertEqual(wf.schedule.kind, .daily)
        XCTAssertEqual(wf.schedule.hour, 8)
        XCTAssertTrue(wf.isAutomationEnabled)
    }

    func testWorkflowArchitectFallsBackOnMalformedJSON() {
        let wf = WorkflowArchitect.parseDraftedWorkflow(raw: "no json at all", fallbackGoal: "buscar empleo remoto")
        XCTAssertFalse(wf.steps.isEmpty)
        XCTAssertEqual(wf.steps[0].toolName, "web_search")
    }

    func testWorkflowRepositoryRoundTrip() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wf-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let repo = try WorkflowRepository.open(at: tmp)
        try await repo.seedBuiltInWorkflowsIfNeeded()
        let seeded = try await repo.listWorkflows()
        XCTAssertFalse(seeded.isEmpty)

        let wf = WorkflowDefinition(
            name: "Test Flow",
            description: "desc",
            steps: [WorkflowStep(id: "s1", name: "Paso", kind: .llm, promptTemplate: "hola")],
            schedule: WorkflowSchedule(kind: .daily, hour: 7, minute: 30)
        )
        try await repo.save(wf)
        let all = try await repo.listWorkflows()
        XCTAssertTrue(all.contains(where: { $0.name == "Test Flow" }))

        var run = WorkflowRunRecord(workflowID: wf.id, workflowName: wf.name, startedAt: Date(), status: .completed)
        run.finishedAt = Date()
        run.finalOutput = "salida final"
        try await repo.recordRun(run)
        let updated = try await repo.listWorkflows().first(where: { $0.id == wf.id })
        XCTAssertEqual(updated?.lastRunStatus, .completed)
        let runs = try await repo.recentRuns(workflowID: wf.id)
        XCTAssertEqual(runs.count, 1)
    }
}
