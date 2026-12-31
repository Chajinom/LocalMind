import Foundation

public enum Migrations {
    public static func apply(db: SQLDatabase) throws {
        let current = try db.userVersion()
        if current < 1 { try migrateTo1(db: db) }
        if current < 2 { try migrateTo2(db: db) }
        if current < 3 { try migrateTo3(db: db) }
        if current < 4 { try migrateTo4(db: db) }
        if current < 5 { try migrateTo5(db: db) }
        if current < 6 { try migrateTo6(db: db) }
        if current < 7 { try migrateTo7(db: db) }
        if current < 8 { try migrateTo8(db: db) }
        if current < 9 { try migrateTo9(db: db) }
        if current < 10 { try migrateTo10(db: db) }
        if current < 11 { try migrateTo11(db: db) }
    }

    private static func migrateTo1(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            CREATE TABLE IF NOT EXISTS conversation (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS message (
                id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL REFERENCES conversation(id) ON DELETE CASCADE,
                parent_id TEXT,
                role TEXT NOT NULL,
                content TEXT NOT NULL,
                thinking TEXT,
                status TEXT NOT NULL DEFAULT 'completed',
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_message_conversation ON message(conversation_id, created_at);

            CREATE TABLE IF NOT EXISTS model_record (
                id TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                registry_tag TEXT,
                file_path TEXT NOT NULL UNIQUE,
                file_size_bytes INTEGER NOT NULL,
                architecture TEXT NOT NULL,
                source TEXT NOT NULL,
                estimated_vram_bytes INTEGER NOT NULL,
                hardware_fit TEXT NOT NULL,
                is_multimodal INTEGER NOT NULL DEFAULT 0,
                mmproj_path TEXT,
                parameter_count INTEGER,
                quantization TEXT,
                context_length INTEGER
            );
            """
        )
        try db.setUserVersion(1)
    }

    private static func migrateTo2(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            ALTER TABLE message ADD COLUMN tool_calls_json TEXT;
            ALTER TABLE message ADD COLUMN tool_call_id TEXT;
            ALTER TABLE message ADD COLUMN tool_name TEXT;
            ALTER TABLE message ADD COLUMN agent_steps_json TEXT;
            """
        )
        try db.setUserVersion(2)
    }

    private static func migrateTo3(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            CREATE TABLE IF NOT EXISTS memory_item (
                id TEXT PRIMARY KEY,
                path TEXT NOT NULL,
                category TEXT NOT NULL,
                title TEXT NOT NULL,
                content TEXT NOT NULL,
                importance INTEGER NOT NULL DEFAULT 3,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                superseded_by_id TEXT,
                source_conversation_id TEXT,
                embedding_blob BLOB,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                last_accessed_at REAL
            );
            CREATE INDEX IF NOT EXISTS idx_memory_active_path ON memory_item(superseded_by_id, path);
            CREATE INDEX IF NOT EXISTS idx_memory_category ON memory_item(category, superseded_by_id);

            CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(
                memory_id UNINDEXED,
                path,
                title,
                content,
                tokenize='unicode61 remove_diacritics 2'
            );

            CREATE TABLE IF NOT EXISTS conversation_summary (
                conversation_id TEXT PRIMARY KEY REFERENCES conversation(id) ON DELETE CASCADE,
                summary_text TEXT NOT NULL,
                compacted_message_count INTEGER NOT NULL DEFAULT 0,
                updated_at REAL NOT NULL
            );
            """
        )
        try db.setUserVersion(3)
    }

    private static func migrateTo4(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            CREATE TABLE IF NOT EXISTS knowledge_collection (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                folder_path TEXT,
                updated_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS knowledge_document (
                id TEXT PRIMARY KEY,
                collection_id TEXT NOT NULL REFERENCES knowledge_collection(id) ON DELETE CASCADE,
                file_path TEXT NOT NULL UNIQUE,
                file_name TEXT NOT NULL,
                content_hash TEXT NOT NULL,
                chunk_count INTEGER NOT NULL DEFAULT 0,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_kdoc_collection ON knowledge_document(collection_id);

            CREATE TABLE IF NOT EXISTS knowledge_chunk (
                id TEXT PRIMARY KEY,
                document_id TEXT NOT NULL REFERENCES knowledge_document(id) ON DELETE CASCADE,
                collection_id TEXT NOT NULL REFERENCES knowledge_collection(id) ON DELETE CASCADE,
                chunk_index INTEGER NOT NULL,
                file_name TEXT NOT NULL,
                file_path TEXT NOT NULL,
                heading TEXT NOT NULL DEFAULT '',
                content TEXT NOT NULL,
                embedding_blob BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_kchunk_collection ON knowledge_chunk(collection_id);

            CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_fts USING fts5(
                chunk_id UNINDEXED,
                file_name,
                heading,
                content,
                tokenize='unicode61 remove_diacritics 2'
            );
            """
        )
        try db.setUserVersion(4)
    }

    private static func migrateTo5(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            CREATE TABLE IF NOT EXISTS agent_persona (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                icon TEXT NOT NULL DEFAULT 'sparkles',
                system_instructions TEXT NOT NULL,
                scoped_collection_ids_json TEXT NOT NULL DEFAULT '[]',
                updated_at REAL NOT NULL
            );
            """
        )
        try db.setUserVersion(5)
    }

    private static func migrateTo6(db: SQLDatabase) throws {
        try db.executeRaw("ALTER TABLE model_record ADD COLUMN draft_path TEXT;")
        try db.setUserVersion(6)
    }

    private static func migrateTo7(db: SQLDatabase) throws {
        try db.executeRaw("ALTER TABLE message ADD COLUMN attachments_json TEXT;")
        try db.setUserVersion(7)
    }

    private static func migrateTo8(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            ALTER TABLE agent_persona ADD COLUMN tagline TEXT NOT NULL DEFAULT '';
            ALTER TABLE agent_persona ADD COLUMN badge_label TEXT NOT NULL DEFAULT '';
            ALTER TABLE agent_persona ADD COLUMN accent_color TEXT NOT NULL DEFAULT 'indigo';
            ALTER TABLE agent_persona ADD COLUMN is_orchestrator INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE agent_persona ADD COLUMN is_built_in INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE agent_persona ADD COLUMN working_folder_path TEXT;
            ALTER TABLE agent_persona ADD COLUMN allowed_tool_groups_json TEXT NOT NULL DEFAULT '[]';
            ALTER TABLE agent_persona ADD COLUMN starter_prompts_json TEXT NOT NULL DEFAULT '[]';
            """
        )
        try db.setUserVersion(8)
    }

    private static func migrateTo9(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            CREATE TABLE IF NOT EXISTS workflow_definition (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                icon TEXT NOT NULL DEFAULT 'arrow.triangle.branch',
                accent_color TEXT NOT NULL DEFAULT 'indigo',
                description TEXT NOT NULL DEFAULT '',
                default_input TEXT NOT NULL DEFAULT '',
                steps_json TEXT NOT NULL DEFAULT '[]',
                schedule_json TEXT NOT NULL DEFAULT '{"kind":"manual","hour":7,"minute":30,"intervalMinutes":360}',
                is_automation_enabled INTEGER NOT NULL DEFAULT 0,
                is_built_in INTEGER NOT NULL DEFAULT 0,
                last_run_at REAL,
                last_run_status TEXT,
                last_run_summary TEXT,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS workflow_run (
                id TEXT PRIMARY KEY,
                workflow_id TEXT NOT NULL REFERENCES workflow_definition(id) ON DELETE CASCADE,
                workflow_name TEXT NOT NULL,
                started_at REAL NOT NULL,
                finished_at REAL,
                status TEXT NOT NULL,
                step_logs_json TEXT NOT NULL DEFAULT '[]',
                final_output TEXT NOT NULL DEFAULT '',
                artifact_path TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_workflow_run_wf ON workflow_run(workflow_id, started_at DESC);
            """
        )
        try db.setUserVersion(9)
    }

    private static func migrateTo10(db: SQLDatabase) throws {
        try db.executeRaw(
            """
            ALTER TABLE message ADD COLUMN usage_json TEXT;
            ALTER TABLE message ADD COLUMN model_label TEXT;

            CREATE TABLE IF NOT EXISTS cloud_usage_log (
                id TEXT PRIMARY KEY,
                model_id TEXT NOT NULL,
                model_display_name TEXT NOT NULL,
                conversation_id TEXT,
                prompt_tokens INTEGER NOT NULL DEFAULT 0,
                completion_tokens INTEGER NOT NULL DEFAULT 0,
                cost_usd REAL NOT NULL DEFAULT 0,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_cloud_usage_created ON cloud_usage_log(created_at DESC);
            """
        )
        try db.setUserVersion(10)
    }

    private static func migrateTo11(db: SQLDatabase) throws {
        try db.executeRaw("ALTER TABLE message ADD COLUMN response_components_json TEXT;")
        try db.setUserVersion(11)
    }
}
