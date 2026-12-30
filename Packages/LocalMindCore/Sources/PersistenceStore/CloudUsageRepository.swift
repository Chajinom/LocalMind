import Foundation
import CoreDomain

public actor CloudUsageRepository {
    private let db: SQLDatabase

    public init(db: SQLDatabase) {
        self.db = db
    }

    public static func open(at url: URL) throws -> CloudUsageRepository {
        let db = SQLDatabase(url: url)
        try db.open()
        try Migrations.apply(db: db)
        return CloudUsageRepository(db: db)
    }

    public func record(_ entry: CloudCostRecord) throws {
        try db.execute(
            """
            INSERT INTO cloud_usage_log (
                id, model_id, model_display_name, conversation_id,
                prompt_tokens, completion_tokens, cost_usd, created_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            params: [
                entry.id,
                entry.modelID,
                entry.modelDisplayName,
                entry.conversationID,
                entry.promptTokens,
                entry.completionTokens,
                entry.costUSD,
                entry.createdAt,
            ]
        )
    }

    public func summary(referenceDate: Date = Date(), calendar: Calendar = .current) throws -> CloudUsageSummary {
        let startOfDay = calendar.startOfDay(for: referenceDate)
        let monthComponents = calendar.dateComponents([.year, .month], from: referenceDate)
        let startOfMonth = calendar.date(from: monthComponents) ?? startOfDay

        let todayRows = try db.query(
            "SELECT COALESCE(SUM(cost_usd), 0) AS total FROM cloud_usage_log WHERE created_at >= ?;",
            params: [startOfDay]
        )
        let monthRows = try db.query(
            "SELECT COALESCE(SUM(cost_usd), 0) AS total FROM cloud_usage_log WHERE created_at >= ?;",
            params: [startOfMonth]
        )
        let allRows = try db.query(
            """
            SELECT COALESCE(SUM(cost_usd), 0) AS total,
                   COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                   COALESCE(SUM(completion_tokens), 0) AS c_tok,
                   COUNT(*) AS turns
            FROM cloud_usage_log;
            """
        )
        let modelRows = try db.query(
            """
            SELECT model_id,
                   MAX(model_display_name) AS display_name,
                   COUNT(*) AS turns,
                   COALESCE(SUM(prompt_tokens), 0) AS p_tok,
                   COALESCE(SUM(completion_tokens), 0) AS c_tok,
                   COALESCE(SUM(cost_usd), 0) AS total
            FROM cloud_usage_log
            GROUP BY model_id
            ORDER BY total DESC, turns DESC;
            """
        )

        let todayUSD = todayRows.first?["total"]?.double ?? 0
        let monthUSD = monthRows.first?["total"]?.double ?? 0
        let allTimeUSD = allRows.first?["total"]?.double ?? 0
        let totalPrompt = Int(allRows.first?["p_tok"]?.int64 ?? 0)
        let totalCompletion = Int(allRows.first?["c_tok"]?.int64 ?? 0)
        let totalTurns = Int(allRows.first?["turns"]?.int64 ?? 0)

        let breakdown: [CloudModelBreakdown] = modelRows.compactMap { row in
            guard let modelID = row["model_id"]?.string else { return nil }
            return CloudModelBreakdown(
                modelID: modelID,
                modelDisplayName: row["display_name"]?.string ?? modelID,
                turnsCount: Int(row["turns"]?.int64 ?? 0),
                promptTokens: Int(row["p_tok"]?.int64 ?? 0),
                completionTokens: Int(row["c_tok"]?.int64 ?? 0),
                totalCostUSD: row["total"]?.double ?? 0
            )
        }

        return CloudUsageSummary(
            todayUSD: todayUSD,
            monthUSD: monthUSD,
            allTimeUSD: allTimeUSD,
            totalPromptTokens: totalPrompt,
            totalCompletionTokens: totalCompletion,
            totalTurns: totalTurns,
            byModel: breakdown
        )
    }

    public func recentRecords(limit: Int = 25) throws -> [CloudCostRecord] {
        let rows = try db.query(
            """
            SELECT id, model_id, model_display_name, conversation_id,
                   prompt_tokens, completion_tokens, cost_usd, created_at
            FROM cloud_usage_log
            ORDER BY created_at DESC
            LIMIT ?;
            """,
            params: [limit]
        )
        return rows.compactMap { row in
            guard
                let id = row["id"]?.uuid,
                let modelID = row["model_id"]?.string,
                let displayName = row["model_display_name"]?.string,
                let createdAt = row["created_at"]?.date
            else { return nil }
            return CloudCostRecord(
                id: id,
                modelID: modelID,
                modelDisplayName: displayName,
                conversationID: row["conversation_id"]?.uuid,
                promptTokens: Int(row["prompt_tokens"]?.int64 ?? 0),
                completionTokens: Int(row["completion_tokens"]?.int64 ?? 0),
                costUSD: row["cost_usd"]?.double ?? 0,
                createdAt: createdAt
            )
        }
    }

    public func clearAll() throws {
        try db.execute("DELETE FROM cloud_usage_log;")
    }
}
