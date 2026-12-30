import Foundation
import CoreDomain
import PersistenceStore
import MemorySystem

public enum MemoryTools {
    public static func all(coordinator: MemoryCoordinator) -> [any AgentTool] {
        [
            MemorySaveTool(coordinator: coordinator),
            MemorySearchTool(coordinator: coordinator),
            MemoryListPathsTool(coordinator: coordinator),
            MemoryReadPathTool(coordinator: coordinator),
            MemoryReplaceTool(coordinator: coordinator),
            MemoryDeleteTool(coordinator: coordinator),
        ]
    }
}

// MARK: - 1. memory_save

public struct MemorySaveTool: AgentTool {
    private let coordinator: MemoryCoordinator

    public let descriptor = ToolDescriptor(
        name: "memory_save",
        description: """
        Guarda o actualiza un recuerdo duradero sobre el usuario (identidad, preferencias, proyectos en los que trabaja, decisiones o contexto personal). \
        Si ya existía un recuerdo sobre el mismo tema en esa ruta, actualiza el anterior automáticamente sin duplicar.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta jerárquica, ej. /user/identity, /user/preferences, /projects/localmind, /decisions, /episodes."
            },
            "category": {
              "type": "string",
              "enum": ["identity", "preferences", "project", "decision", "episode"],
              "description": "Categoría del recuerdo."
            },
            "title": {
              "type": "string",
              "description": "Título corto y claro del hecho (ej. 'Nombre del usuario', 'Hardware Mac', 'Proyecto activo')."
            },
            "content": {
              "type": "string",
              "description": "Descripción completa y precisa del hecho a recordar."
            },
            "importance": {
              "type": "integer",
              "description": "Importancia de 1 a 5 (4 o 5 se mantiene siempre presente en la memoria nuclear Nivel 1)."
            }
          },
          "required": ["title", "content"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(coordinator: MemoryCoordinator) {
        self.coordinator = coordinator
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let title = (arguments["title"] as? String) ?? "Recuerdo"
        let path = (arguments["path"] as? String) ?? "/user"
        let content = (arguments["content"] as? String) ?? ""
        return ("\(path) · \(title)", content)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let title = ((arguments["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let content = ((arguments["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !content.isEmpty else {
            return "Error: 'title' y 'content' son obligatorios para guardar un recuerdo."
        }
        let catRaw = (arguments["category"] as? String)?.lowercased() ?? "identity"
        let category = MemoryCategory(rawValue: catRaw) ?? .identity
        let rawPath = (arguments["path"] as? String) ?? category.defaultPathPrefix
        let importance = (arguments["importance"] as? Int) ?? (category == .identity ? 5 : 4)

        let item = MemoryItem(
            path: rawPath,
            category: category,
            title: title,
            content: content,
            importance: importance,
            isPinned: importance >= 5
        )
        let (saved, superseded) = try await coordinator.repository.save(item, supersedeSimilar: true)
        if superseded.isEmpty {
            return "Recuerdo guardado en [\(saved.path)] '\(saved.title)' (id: \(saved.id.uuidString))."
        } else {
            return "Recuerdo actualizado en [\(saved.path)] '\(saved.title)' (reemplazó \(superseded.count) versión anterior)."
        }
    }
}

// MARK: - 2. memory_search

public struct MemorySearchTool: AgentTool {
    private let coordinator: MemoryCoordinator

    public let descriptor = ToolDescriptor(
        name: "memory_search",
        description: "Busca en la memoria a largo plazo del usuario por significado semántico o palabras clave.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "query": {
              "type": "string",
              "description": "Texto o concepto a buscar en la memoria."
            },
            "path_prefix": {
              "type": "string",
              "description": "Prefijo de ruta opcional para filtrar (ej. /projects o /user)."
            }
          },
          "required": ["query"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(coordinator: MemoryCoordinator) {
        self.coordinator = coordinator
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let q = (arguments["query"] as? String) ?? ""
        return ("\"\(q)\"", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let query = (arguments["query"] as? String) ?? ""
        let prefix = arguments["path_prefix"] as? String
        let results = try await coordinator.repository.search(query: query, pathPrefix: prefix, limit: 8)
        if results.isEmpty {
            return "No se encontraron recuerdos para '\(query)'."
        }
        var lines: [String] = ["Recuerdos encontrados (\(results.count)):"]
        for hit in results {
            lines.append("• [\(hit.item.path)] \(hit.item.title) (id: \(hit.item.id.uuidString)): \(hit.item.content)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 3. memory_list_paths

public struct MemoryListPathsTool: AgentTool {
    private let coordinator: MemoryCoordinator

    public let descriptor = ToolDescriptor(
        name: "memory_list_paths",
        description: "Lista todas las rutas jerárquicas del banco de memoria del usuario y cuántos recuerdos contiene cada una.",
        parametersJSON: #"{"type":"object","properties":{}}"#,
        permissionTier: .greenAuto
    )

    public init(coordinator: MemoryCoordinator) {
        self.coordinator = coordinator
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Árbol de rutas", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let paths = try await coordinator.repository.listPaths()
        if paths.isEmpty {
            return "El banco de memoria está vacío."
        }
        return paths.map { summary in
            "• \(summary.path) (\(summary.activeCount) recuerdos): \(summary.sampleTitles.joined(separator: ", "))"
        }.joined(separator: "\n")
    }
}

// MARK: - 4. memory_read_path

public struct MemoryReadPathTool: AgentTool {
    private let coordinator: MemoryCoordinator

    public let descriptor = ToolDescriptor(
        name: "memory_read_path",
        description: "Lee todos los recuerdos activos guardados bajo una ruta o prefijo (ej. /user o /projects).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta o prefijo a leer (ej. /user/identity o /projects)."
            }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(coordinator: MemoryCoordinator) {
        self.coordinator = coordinator
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let path = (arguments["path"] as? String) ?? "/"
        return (path, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let path = (arguments["path"] as? String) ?? "/"
        let items = try await coordinator.repository.activeMemories(underPathPrefix: path)
        if items.isEmpty {
            return "No hay recuerdos activos bajo '\(path)'."
        }
        return items.map {
            "• [\($0.path)] \($0.title) (importancia \($0.importance)/5): \($0.content)"
        }.joined(separator: "\n")
    }
}

// MARK: - 5. memory_replace

public struct MemoryReplaceTool: AgentTool {
    private let coordinator: MemoryCoordinator

    public let descriptor = ToolDescriptor(
        name: "memory_replace",
        description: "Actualiza o corrige un recuerdo existente indicando su ID o su título exacto.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "id_or_title": {
              "type": "string",
              "description": "UUID o título del recuerdo a actualizar."
            },
            "new_content": {
              "type": "string",
              "description": "Nuevo contenido actualizado."
            },
            "new_title": {
              "type": "string",
              "description": "Nuevo título opcional."
            }
          },
          "required": ["id_or_title", "new_content"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(coordinator: MemoryCoordinator) {
        self.coordinator = coordinator
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let key = (arguments["id_or_title"] as? String) ?? ""
        let content = (arguments["new_content"] as? String) ?? ""
        return (key, content)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let key = (arguments["id_or_title"] as? String) ?? ""
        let newContent = (arguments["new_content"] as? String) ?? ""
        let newTitle = arguments["new_title"] as? String
        guard let updated = try await coordinator.repository.replace(
            idOrTitle: key,
            newTitle: newTitle,
            newContent: newContent
        ) else {
            return "No se encontró un recuerdo activo con id o título '\(key)'."
        }
        return "Recuerdo actualizado: [\(updated.path)] \(updated.title) -> \(updated.content)"
    }
}

// MARK: - 6. memory_delete

public struct MemoryDeleteTool: AgentTool {
    private let coordinator: MemoryCoordinator

    public let descriptor = ToolDescriptor(
        name: "memory_delete",
        description: "Elimina un recuerdo de la memoria del usuario por su ID o título cuando ya no es válido o el usuario pide olvidarlo.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "id_or_title": {
              "type": "string",
              "description": "UUID o título del recuerdo a eliminar."
            }
          },
          "required": ["id_or_title"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(coordinator: MemoryCoordinator) {
        self.coordinator = coordinator
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let key = (arguments["id_or_title"] as? String) ?? ""
        return (key, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let key = (arguments["id_or_title"] as? String) ?? ""
        let removed = try await coordinator.repository.delete(byIDOrTitle: key)
        return removed
            ? "Recuerdo '\(key)' eliminado correctamente."
            : "No se encontró ningún recuerdo con '\(key)'."
    }
}
