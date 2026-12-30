import Foundation
import CoreDomain
import PersistenceStore
import MemorySystem

public enum KnowledgeTools {
    public static func all(
        repository: KnowledgeRepository,
        scopedCollectionIDs: [UUID]? = nil
    ) -> [any AgentTool] {
        [
            KnowledgeSearchTool(repository: repository, scopedCollectionIDs: scopedCollectionIDs),
            KnowledgeIngestPathTool(repository: repository),
        ]
    }
}

// MARK: - 1. knowledge_search (Hybrid Two-Stage RAG over Second Brain, optionally scoped to Persona)

public struct KnowledgeSearchTool: AgentTool {
    private let repository: KnowledgeRepository
    private let scopedCollectionIDs: [UUID]?

    public let descriptor = ToolDescriptor(
        name: "knowledge_search",
        description: """
        Busca en el Segundo Cerebro (libros, manuales PDF, notas Markdown y código indexados localmente) \
        usando búsqueda híbrida de 2 etapas (FTS5 BM25 + Vectores RRF) y devuelve fragmentos exactos con archivo y página/sección para citar.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "query": {
              "type": "string",
              "description": "Consulta técnica, conceptos o palabras clave a buscar en los libros/documentos indexados."
            }
          },
          "required": ["query"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(repository: KnowledgeRepository, scopedCollectionIDs: [UUID]? = nil) {
        self.repository = repository
        self.scopedCollectionIDs = scopedCollectionIDs
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let q = (arguments["query"] as? String) ?? ""
        return ("\"\(q)\"", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let query = (arguments["query"] as? String) ?? ""
        let hits = try await repository.search(query: query, collectionIDs: scopedCollectionIDs, limit: 6)
        if hits.isEmpty {
            return "No se encontraron fragmentos relevantes en el Segundo Cerebro para '\(query)'."
        }
        var blocks: [String] = ["Fragmentos verificados del Segundo Cerebro (\(hits.count)):"]
        for (i, hit) in hits.enumerated() {
            blocks.append(
                """
                [\(i + 1)] Fuente: \(hit.fileName) · Sección: \(hit.heading)
                \(hit.content)
                """
            )
        }
        return blocks.joined(separator: "\n\n")
    }
}

// MARK: - 2. knowledge_ingest_path (Index folder or file into Second Brain)

public struct KnowledgeIngestPathTool: AgentTool {
    private let repository: KnowledgeRepository

    public let descriptor = ToolDescriptor(
        name: "knowledge_ingest_path",
        description: "Indexa un libro PDF, archivo o carpeta local dentro de una colección del Segundo Cerebro.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "collection_name": {
              "type": "string",
              "description": "Nombre de la colección donde indexar."
            },
            "path": {
              "type": "string",
              "description": "Ruta del archivo o carpeta a indexar."
            }
          },
          "required": ["collection_name", "path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(repository: KnowledgeRepository) {
        self.repository = repository
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let col = (arguments["collection_name"] as? String) ?? "Colección"
        let path = (arguments["path"] as? String) ?? ""
        return ("\(col) ← \((path as NSString).lastPathComponent)", path)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let colName = ((arguments["collection_name"] as? String) ?? "General").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = (arguments["path"] as? String) ?? ""
        let expanded = BuiltInTools.expandPath(rawPath)
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "Error: La ruta '\(rawPath)' no existe."
        }

        let collections = try await repository.listCollections()
        let collection: KnowledgeCollection
        if let existing = collections.first(where: { $0.name.caseInsensitiveCompare(colName) == .orderedSame }) {
            collection = existing
        } else {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            collection = try await repository.createCollection(
                name: colName,
                folderPath: isDir.boolValue ? url.path : nil
            )
        }

        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            let stats = try await repository.ingestDirectory(url, into: collection.id)
            return "Carpeta indexada en '\(collection.name)': \(stats.indexed) archivos nuevos/actualizados, \(stats.unchanged) sin cambios."
        } else {
            let didIndex = try await repository.ingestFile(at: url, into: collection.id)
            return didIndex
                ? "Archivo '\(url.lastPathComponent)' indexado en '\(collection.name)'."
                : "El archivo '\(url.lastPathComponent)' ya estaba indexado sin cambios."
        }
    }
}
