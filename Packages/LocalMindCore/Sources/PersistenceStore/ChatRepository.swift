import Foundation
import CoreDomain

public actor ChatRepository {
    private let db: SQLDatabase

    public init(db: SQLDatabase) {
        self.db = db
    }

    public static func open(at url: URL) throws -> ChatRepository {
        let db = SQLDatabase(url: url)
        try db.open()
        try Migrations.apply(db: db)
        return ChatRepository(db: db)
    }

    // MARK: - Conversations

    public func listConversations() throws -> [Conversation] {
        let rows = try db.query(
            "SELECT id, title, created_at, updated_at FROM conversation ORDER BY updated_at DESC;"
        )
        return rows.compactMap(Self.mapConversation)
    }

    public func createConversation(_ conversation: Conversation) throws {
        try db.execute(
            "INSERT INTO conversation (id, title, created_at, updated_at) VALUES (?, ?, ?, ?);",
            params: [conversation.id, conversation.title, conversation.createdAt, conversation.updatedAt]
        )
    }

    public func updateConversation(_ conversation: Conversation) throws {
        try db.execute(
            "UPDATE conversation SET title=?, updated_at=? WHERE id=?;",
            params: [conversation.title, conversation.updatedAt, conversation.id]
        )
    }

    public func deleteConversation(id: UUID) throws {
        try db.execute("DELETE FROM conversation WHERE id=?;", params: [id])
    }

    // MARK: - Messages

    public func messages(in conversationID: UUID) throws -> [ChatMessage] {
        let rows = try db.query(
            """
            SELECT id, role, content, thinking, status,
                   tool_calls_json, tool_call_id, tool_name, agent_steps_json, attachments_json,
                   usage_json, model_label, response_components_json
            FROM message
            WHERE conversation_id=?
            ORDER BY created_at ASC;
            """,
            params: [conversationID]
        )
        return rows.compactMap(Self.mapMessage)
    }

    public func insert(message: ChatMessage, conversationID: UUID, parentID: UUID? = nil) throws {
        let toolCallsJSON = Self.encodeJSON(message.toolCalls)
        let stepsJSON = Self.encodeJSON(message.agentSteps.isEmpty ? nil : message.agentSteps)
        let persistedAttachments = message.attachments.map(\.strippedForPersistence)
        let attachmentsJSON = Self.encodeJSON(persistedAttachments.isEmpty ? nil : persistedAttachments)
        let usageJSON = Self.encodeJSON(message.usage)
        let componentsJSON = Self.encodeJSON(message.responseComponents.isEmpty ? nil : message.responseComponents)
        try db.execute(
            """
            INSERT INTO message (
                id, conversation_id, parent_id, role, content, thinking, status,
                tool_calls_json, tool_call_id, tool_name, agent_steps_json, attachments_json,
                usage_json, model_label, response_components_json, created_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            params: [
                message.id, conversationID, parentID, message.role.rawValue,
                message.content, message.thinking, message.status.rawValue,
                toolCallsJSON, message.toolCallID, message.toolName, stepsJSON, attachmentsJSON,
                usageJSON, message.modelLabel, componentsJSON, Date()
            ]
        )
    }

    public func update(message: ChatMessage) throws {
        let toolCallsJSON = Self.encodeJSON(message.toolCalls)
        let stepsJSON = Self.encodeJSON(message.agentSteps.isEmpty ? nil : message.agentSteps)
        let persistedAttachments = message.attachments.map(\.strippedForPersistence)
        let attachmentsJSON = Self.encodeJSON(persistedAttachments.isEmpty ? nil : persistedAttachments)
        let usageJSON = Self.encodeJSON(message.usage)
        let componentsJSON = Self.encodeJSON(message.responseComponents.isEmpty ? nil : message.responseComponents)
        try db.execute(
            """
            UPDATE message
            SET content=?, thinking=?, status=?,
                tool_calls_json=?, tool_call_id=?, tool_name=?, agent_steps_json=?, attachments_json=?,
                usage_json=?, model_label=?, response_components_json=?
            WHERE id=?;
            """,
            params: [
                message.content, message.thinking, message.status.rawValue,
                toolCallsJSON, message.toolCallID, message.toolName, stepsJSON, attachmentsJSON,
                usageJSON, message.modelLabel, componentsJSON, message.id
            ]
        )
    }

    public func deleteMessages(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        for id in ids {
            try db.execute("DELETE FROM message WHERE id=?;", params: [id])
        }
    }

    public func replaceMessages(in conversationID: UUID, with messages: [ChatMessage]) throws {
        try db.execute("DELETE FROM message WHERE conversation_id=?;", params: [conversationID])
        let baseDate = Date().addingTimeInterval(-Double(max(1, messages.count)) * 0.01)
        for (idx, message) in messages.enumerated() {
            let toolCallsJSON = Self.encodeJSON(message.toolCalls)
            let stepsJSON = Self.encodeJSON(message.agentSteps.isEmpty ? nil : message.agentSteps)
            let persistedAttachments = message.attachments.map(\.strippedForPersistence)
            let attachmentsJSON = Self.encodeJSON(persistedAttachments.isEmpty ? nil : persistedAttachments)
            let usageJSON = Self.encodeJSON(message.usage)
            let componentsJSON = Self.encodeJSON(message.responseComponents.isEmpty ? nil : message.responseComponents)
            try db.execute(
                """
                INSERT INTO message (
                    id, conversation_id, parent_id, role, content, thinking, status,
                    tool_calls_json, tool_call_id, tool_name, agent_steps_json, attachments_json,
                    usage_json, model_label, response_components_json, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                params: [
                    message.id, conversationID, UUID?.none, message.role.rawValue,
                    message.content, message.thinking, message.status.rawValue,
                    toolCallsJSON, message.toolCallID, message.toolName, stepsJSON, attachmentsJSON,
                    usageJSON, message.modelLabel, componentsJSON, baseDate.addingTimeInterval(Double(idx) * 0.01)
                ]
            )
        }
    }

    // MARK: - Mapping

    private static func encodeJSON<T: Encodable>(_ value: T?) -> String? {
        guard let value, let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String?) -> T? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func mapConversation(_ row: [String: SQLColumn]) -> Conversation? {
        guard
            let id = row["id"]?.uuid,
            let title = row["title"]?.string,
            let created = row["created_at"]?.date,
            let updated = row["updated_at"]?.date
        else { return nil }
        return Conversation(id: id, title: title, createdAt: created, updatedAt: updated)
    }

    private static func mapMessage(_ row: [String: SQLColumn]) -> ChatMessage? {
        guard
            let id = row["id"]?.uuid,
            let roleString = row["role"]?.string,
            let role = ChatRole(rawValue: roleString),
            let content = row["content"]?.string
        else { return nil }
        let status = row["status"]?.string.flatMap(MessageStatus.init) ?? .completed
        let toolCalls = decodeJSON([ToolCallRequest].self, from: row["tool_calls_json"]?.string)
        let steps = decodeJSON([AgentToolStep].self, from: row["agent_steps_json"]?.string) ?? []
        let attachments = decodeJSON([ChatAttachment].self, from: row["attachments_json"]?.string) ?? []
        let usage = decodeJSON(GenerationUsage.self, from: row["usage_json"]?.string)
        let responseComponents = decodeJSON([LiveResponseComponent].self, from: row["response_components_json"]?.string) ?? []
        return ChatMessage(
            id: id,
            role: role,
            content: content,
            thinking: row["thinking"]?.string,
            status: status,
            toolCalls: toolCalls,
            toolCallID: row["tool_call_id"]?.string,
            toolName: row["tool_name"]?.string,
            agentSteps: steps,
            attachments: attachments,
            responseComponents: responseComponents,
            usage: usage,
            modelLabel: row["model_label"]?.string
        )
    }
}
