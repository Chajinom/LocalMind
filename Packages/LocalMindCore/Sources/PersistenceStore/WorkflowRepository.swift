import Foundation
import CoreDomain

/// SQLite-backed persistence for deterministic Workflows and their Automation Run History.
public actor WorkflowRepository {
    private let db: SQLDatabase

    public init(db: SQLDatabase) {
        self.db = db
    }

    public static func open(at url: URL) throws -> WorkflowRepository {
        let db = SQLDatabase(url: url)
        try db.open()
        try Migrations.apply(db: db)
        return WorkflowRepository(db: db)
    }

    /// Seeds factory built-in workflows once without overwriting user edits.
    public func seedBuiltInWorkflowsIfNeeded() throws {
        let existing = try db.query("SELECT id FROM workflow_definition WHERE is_built_in = 1 LIMIT 1;")
        if !existing.isEmpty { return }
        for wf in WorkflowDefinition.builtInWorkflows {
            let hit = try db.query("SELECT id FROM workflow_definition WHERE id = ?;", params: [wf.id])
            if hit.isEmpty {
                try save(wf)
            }
        }
    }

    public func listWorkflows() throws -> [WorkflowDefinition] {
        let rows = try db.query("SELECT * FROM workflow_definition ORDER BY is_built_in DESC, updated_at DESC;")
        return rows.compactMap(decodeWorkflow)
    }

    public func workflow(id: UUID) throws -> WorkflowDefinition? {
        let rows = try db.query("SELECT * FROM workflow_definition WHERE id = ? LIMIT 1;", params: [id])
        guard let row = rows.first else { return nil }
        return decodeWorkflow(row)
    }

    public func save(_ wf: WorkflowDefinition) throws {
        let stepsData = (try? JSONEncoder().encode(wf.steps)) ?? Data("[]".utf8)
        let stepsStr = String(decoding: stepsData, as: UTF8.self)
        let schedData = (try? JSONEncoder().encode(wf.schedule)) ?? Data(#"{"kind":"manual","hour":7,"minute":30,"intervalMinutes":360}"#.utf8)
        let schedStr = String(decoding: schedData, as: UTF8.self)

        try db.execute(
            """
            INSERT INTO workflow_definition (
                id, name, icon, accent_color, description, default_input,
                steps_json, schedule_json, is_automation_enabled, is_built_in,
                last_run_at, last_run_status, last_run_summary, created_at, updated_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name=excluded.name,
                icon=excluded.icon,
                accent_color=excluded.accent_color,
                description=excluded.description,
                default_input=excluded.default_input,
                steps_json=excluded.steps_json,
                schedule_json=excluded.schedule_json,
                is_automation_enabled=excluded.is_automation_enabled,
                is_built_in=excluded.is_built_in,
                last_run_at=excluded.last_run_at,
                last_run_status=excluded.last_run_status,
                last_run_summary=excluded.last_run_summary,
                updated_at=excluded.updated_at;
            """,
            params: [
                wf.id,
                wf.name,
                wf.icon,
                wf.accentColor.rawValue,
                wf.description,
                wf.defaultInput,
                stepsStr,
                schedStr,
                wf.isAutomationEnabled ? 1 : 0,
                wf.isBuiltIn ? 1 : 0,
                wf.lastRunAt,
                wf.lastRunStatus?.rawValue,
                wf.lastRunSummary,
                wf.createdAt,
                Date(),
            ]
        )
    }

    public func delete(id: UUID) throws {
        try db.execute("DELETE FROM workflow_definition WHERE id = ?;", params: [id])
    }

    public func recordRun(_ run: WorkflowRunRecord) throws {
        let logsData = (try? JSONEncoder().encode(run.stepLogs)) ?? Data("[]".utf8)
        let logsStr = String(decoding: logsData, as: UTF8.self)

        try db.execute(
            """
            INSERT INTO workflow_run (
                id, workflow_id, workflow_name, started_at, finished_at,
                status, step_logs_json, final_output, artifact_path
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                finished_at=excluded.finished_at,
                status=excluded.status,
                step_logs_json=excluded.step_logs_json,
                final_output=excluded.final_output,
                artifact_path=excluded.artifact_path;
            """,
            params: [
                run.id,
                run.workflowID,
                run.workflowName,
                run.startedAt,
                run.finishedAt,
                run.status.rawValue,
                logsStr,
                run.finalOutput,
                run.artifactPath,
            ]
        )

        let summary = String(run.finalOutput.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220))
        try db.execute(
            """
            UPDATE workflow_definition
            SET last_run_at = ?, last_run_status = ?, last_run_summary = ?, updated_at = ?
            WHERE id = ?;
            """,
            params: [run.finishedAt ?? run.startedAt, run.status.rawValue, summary, Date(), run.workflowID]
        )
    }

    public func recentRuns(workflowID: UUID? = nil, limit: Int = 20) throws -> [WorkflowRunRecord] {
        let rows: [[String: SQLColumn]]
        if let workflowID {
            rows = try db.query(
                "SELECT * FROM workflow_run WHERE workflow_id = ? ORDER BY started_at DESC LIMIT ?;",
                params: [workflowID, limit]
            )
        } else {
            rows = try db.query(
                "SELECT * FROM workflow_run ORDER BY started_at DESC LIMIT ?;",
                params: [limit]
            )
        }
        return rows.compactMap(decodeRun)
    }

    private func decodeWorkflow(_ row: [String: SQLColumn]) -> WorkflowDefinition? {
        guard let id = row["id"]?.uuid,
              let name = row["name"]?.string,
              let created = row["created_at"]?.date,
              let updated = row["updated_at"]?.date else { return nil }
        let stepsStr = row["steps_json"]?.string ?? "[]"
        let steps = (try? JSONDecoder().decode([WorkflowStep].self, from: Data(stepsStr.utf8))) ?? []
        let schedStr = row["schedule_json"]?.string ?? "{}"
        let schedule = (try? JSONDecoder().decode(WorkflowSchedule.self, from: Data(schedStr.utf8))) ?? .manual
        let accent = BotAccentColor(rawValue: row["accent_color"]?.string ?? "") ?? .indigo
        let lastStatus = (row["last_run_status"]?.string).flatMap(WorkflowRunStatus.init(rawValue:))

        return WorkflowDefinition(
            id: id,
            name: name,
            icon: row["icon"]?.string ?? "arrow.triangle.branch",
            accentColor: accent,
            description: row["description"]?.string ?? "",
            defaultInput: row["default_input"]?.string ?? "",
            steps: steps,
            schedule: schedule,
            isAutomationEnabled: (row["is_automation_enabled"]?.int64 ?? 0) != 0,
            isBuiltIn: (row["is_built_in"]?.int64 ?? 0) != 0,
            lastRunAt: row["last_run_at"]?.date,
            lastRunStatus: lastStatus,
            lastRunSummary: row["last_run_summary"]?.string,
            createdAt: created,
            updatedAt: updated
        )
    }

    private func decodeRun(_ row: [String: SQLColumn]) -> WorkflowRunRecord? {
        guard let id = row["id"]?.uuid,
              let wfID = row["workflow_id"]?.uuid,
              let name = row["workflow_name"]?.string,
              let started = row["started_at"]?.date,
              let statusStr = row["status"]?.string,
              let status = WorkflowRunStatus(rawValue: statusStr) else { return nil }
        let logsStr = row["step_logs_json"]?.string ?? "[]"
        let logs = (try? JSONDecoder().decode([WorkflowStepLog].self, from: Data(logsStr.utf8))) ?? []
        return WorkflowRunRecord(
            id: id,
            workflowID: wfID,
            workflowName: name,
            startedAt: started,
            finishedAt: row["finished_at"]?.date,
            status: status,
            stepLogs: logs,
            finalOutput: row["final_output"]?.string ?? "",
            artifactPath: row["artifact_path"]?.string
        )
    }
}
