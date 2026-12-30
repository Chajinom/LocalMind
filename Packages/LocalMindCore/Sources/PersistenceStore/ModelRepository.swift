import Foundation
import CoreDomain

public actor ModelRepository {
    private let db: SQLDatabase

    public init(db: SQLDatabase) {
        self.db = db
    }

    public static func open(at url: URL) throws -> ModelRepository {
        let db = SQLDatabase(url: url)
        try db.open()
        try Migrations.apply(db: db)
        return ModelRepository(db: db)
    }

    public func all() throws -> [LocalModel] {
        let rows = try db.query("SELECT * FROM model_record ORDER BY display_name;")
        return rows.compactMap(Self.map)
    }

    public func upsert(_ model: LocalModel) throws {
        try db.execute(
            """
            INSERT INTO model_record (
                id, display_name, registry_tag, file_path, file_size_bytes,
                architecture, source, estimated_vram_bytes, hardware_fit,
                is_multimodal, mmproj_path, draft_path, parameter_count, quantization, context_length
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(file_path) DO UPDATE SET
                display_name=excluded.display_name,
                registry_tag=excluded.registry_tag,
                file_size_bytes=excluded.file_size_bytes,
                architecture=excluded.architecture,
                source=excluded.source,
                estimated_vram_bytes=excluded.estimated_vram_bytes,
                hardware_fit=excluded.hardware_fit,
                is_multimodal=excluded.is_multimodal,
                mmproj_path=excluded.mmproj_path,
                draft_path=excluded.draft_path,
                parameter_count=excluded.parameter_count,
                quantization=excluded.quantization,
                context_length=excluded.context_length;
            """,
            params: [
                model.id, model.displayName, model.registryTag, model.fileURL.path,
                model.fileSizeBytes, model.architecture.rawValue, model.source.rawValue,
                model.estimatedVRAMBytes, model.hardwareFit.rawValue,
                model.isMultimodal ? 1 : 0, model.mmprojURL?.path, model.draftModelURL?.path,
                model.parameterCount, model.quantization, model.contextLength
            ]
        )
    }

    public func delete(id: UUID) throws {
        try db.execute("DELETE FROM model_record WHERE id=?;", params: [id])
    }

    private static func map(_ row: [String: SQLColumn]) -> LocalModel? {
        guard
            let id = row["id"]?.uuid,
            let displayName = row["display_name"]?.string,
            let filePath = row["file_path"]?.string,
            let fileSize = row["file_size_bytes"]?.int64,
            let archString = row["architecture"]?.string,
            let sourceString = row["source"]?.string,
            let vram = row["estimated_vram_bytes"]?.int64,
            let fitString = row["hardware_fit"]?.string,
            let multimodal = row["is_multimodal"]?.int64
        else { return nil }

        return LocalModel(
            id: id,
            displayName: displayName,
            registryTag: row["registry_tag"]?.string,
            fileURL: URL(fileURLWithPath: filePath),
            fileSizeBytes: fileSize,
            architecture: ArchitectureFamily(rawValue: archString) ?? .unknown,
            source: ModelSource(rawValue: sourceString) ?? .importedFile,
            estimatedVRAMBytes: vram,
            hardwareFit: HardwareFit(rawValue: fitString) ?? .unknown,
            isMultimodal: multimodal != 0,
            mmprojURL: row["mmproj_path"]?.string.map(URL.init(fileURLWithPath:)),
            draftModelURL: row["draft_path"]?.string.map(URL.init(fileURLWithPath:)),
            parameterCount: row["parameter_count"]?.int64.map(Int.init),
            quantization: row["quantization"]?.string,
            contextLength: row["context_length"]?.int64.map(Int.init)
        )
    }
}
