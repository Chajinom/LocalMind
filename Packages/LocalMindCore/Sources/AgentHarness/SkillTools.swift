import Foundation
import CoreDomain
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

// MARK: - Forged Skill Persistence & Execution Engine

public struct ForgedSkillManifest: Codable, Sendable, Equatable, Identifiable {
    public var id: String { slug }
    public var slug: String
    public var name: String
    public var icon: String
    public var description: String
    public var scriptFilename: String?
    public var updatedAt: Date

    public init(
        slug: String,
        name: String,
        icon: String = "wand.and.stars",
        description: String,
        scriptFilename: String? = nil,
        updatedAt: Date = .init()
    ) {
        self.slug = slug
        self.name = name
        self.icon = icon
        self.description = description
        self.scriptFilename = scriptFilename
        self.updatedAt = updatedAt
    }
}

public struct ForgedSkillStore: Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.rootDirectory = appSupport
                .appendingPathComponent("LocalMind", isDirectory: true)
                .appendingPathComponent("skills", isDirectory: true)
        }
    }

    public static func sanitizeSlug(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let mapped = folded.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber) { return ch }
            return "-"
        }
        let joined = String(mapped)
            .replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(joined.prefix(48))
    }

    public static func validateScriptSafety(_ code: String) -> String? {
        let lower = code.lowercased()
        let forbiddenPatterns: [(pattern: String, reason: String)] = [
            ("rm -rf /", "borrado recursivo de raíz bloqueado"),
            ("mkfs", "formateo de disco bloqueado"),
            ("dd if=", "escritura cruda de bloques bloqueada"),
        ]
        for item in forbiddenPatterns where lower.contains(item.pattern) {
            return item.reason
        }
        if lower.contains("application \"mail\"") &&
            (lower.contains("send ") || lower.contains("reply ") || lower.contains("forward ")) {
            return "política inquebrantable: prohibido enviar o responder correos desde scripts"
        }
        return nil
    }

    public func skillDirectory(slug rawSlug: String) -> URL {
        rootDirectory.appendingPathComponent(Self.sanitizeSlug(rawSlug), isDirectory: true)
    }

    public static func parseFrontmatter(from markdown: String) -> (meta: [String: String], body: String) {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") || normalized.hasPrefix("--- \n") else {
            return ([:], normalized.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let lines = normalized.components(separatedBy: "\n")
        var endIdx: Int? = nil
        for i in 1..<lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                endIdx = i
                break
            }
        }
        guard let endIdx else {
            return ([:], normalized.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var meta: [String: String] = [:]
        var currentKey: String? = nil
        for i in 1..<endIdx {
            let line = lines[i]
            if line.hasPrefix("  ") || line.hasPrefix("\t"), let k = currentKey {
                let extra = line.trimmingCharacters(in: .whitespaces)
                if !extra.isEmpty {
                    let prev = meta[k] ?? ""
                    meta[k] = prev.isEmpty ? extra : "\(prev) \(extra)"
                }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            var val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if val == ">" || val == "|" || val == ">-" || val == "|-" {
                val = ""
            } else if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                if val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
            }
            if !key.isEmpty {
                meta[key] = val
                currentKey = key
            }
        }
        let body = lines[(endIdx + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (meta, body)
    }

    public func listSkills() -> [ForgedSkillManifest] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var manifests: [ForgedSkillManifest] = []

        for dir in entries {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let manifestURL = dir.appendingPathComponent("skill.json")
            if let data = try? Data(contentsOf: manifestURL),
               let manifest = try? decoder.decode(ForgedSkillManifest.self, from: data) {
                manifests.append(manifest)
            } else {
                let mdURL = dir.appendingPathComponent("SKILL.md")
                if let md = try? String(contentsOf: mdURL, encoding: .utf8) {
                    let slug = dir.lastPathComponent
                    let parsed = Self.parseFrontmatter(from: md)
                    let hasPy = fm.fileExists(atPath: dir.appendingPathComponent("run.py").path)
                    let hasSh = fm.fileExists(atPath: dir.appendingPathComponent("run.sh").path)
                    let scriptFile = hasPy ? "run.py" : (hasSh ? "run.sh" : nil)
                    let firstHeading = parsed.body.components(separatedBy: .newlines)
                        .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
                        .replacingOccurrences(of: "# ", with: "")
                        .replacingOccurrences(of: "## ", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    let name = parsed.meta["title"] ?? parsed.meta["name"] ?? firstHeading ?? slug
                    let desc = parsed.meta["description"] ?? "Skill importada (`\(slug)`)"
                    let icon = parsed.meta["icon"] ?? "book.closed.fill"
                    let modDate = (try? mdURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                    manifests.append(
                        ForgedSkillManifest(
                            slug: slug,
                            name: name,
                            icon: icon,
                            description: desc,
                            scriptFilename: scriptFile,
                            updatedAt: modDate
                        )
                    )
                }
            }
        }
        return manifests.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Imports a standard `SKILL.md` file (Anthropic / OpenClaw / Devin / custom Markdown) or a folder containing `SKILL.md`
    /// into LocalMind's local skills store so users can toggle it per chat with one switch.
    public func importSkill(from sourceURL: URL) throws -> ForgedSkillManifest {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw NSError(domain: "SkillImport", code: 1, userInfo: [NSLocalizedDescriptionKey: "No existe el archivo o carpeta de la skill."])
        }

        let mdURL: URL
        let fallbackName: String
        var scriptSourceURL: URL? = nil

        if isDir.boolValue {
            let candidate = sourceURL.appendingPathComponent("SKILL.md")
            if fm.fileExists(atPath: candidate.path) {
                mdURL = candidate
            } else if let firstMD = (try? fm.contentsOfDirectory(at: sourceURL, includingPropertiesForKeys: nil))?
                .first(where: { $0.pathExtension.lowercased() == "md" }) {
                mdURL = firstMD
            } else {
                throw NSError(domain: "SkillImport", code: 2, userInfo: [NSLocalizedDescriptionKey: "La carpeta no contiene ningún archivo SKILL.md o .md."])
            }
            fallbackName = sourceURL.lastPathComponent
            for scriptName in ["run.py", "run.sh"] {
                let sURL = sourceURL.appendingPathComponent(scriptName)
                if fm.fileExists(atPath: sURL.path) {
                    scriptSourceURL = sURL
                    break
                }
            }
        } else {
            mdURL = sourceURL
            let base = sourceURL.deletingPathExtension().lastPathComponent
            if base.lowercased() == "skill" {
                fallbackName = sourceURL.deletingLastPathComponent().lastPathComponent
            } else {
                fallbackName = base
            }
        }

        let rawMarkdown = try String(contentsOf: mdURL, encoding: .utf8)
        let trimmed = rawMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "SkillImport", code: 3, userInfo: [NSLocalizedDescriptionKey: "El archivo SKILL.md está vacío."])
        }

        let parsed = Self.parseFrontmatter(from: trimmed)
        let firstHeading = parsed.body.components(separatedBy: .newlines)
            .first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") })?
            .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let displayName = [parsed.meta["title"], parsed.meta["name"], firstHeading, fallbackName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "Skill"
        let rawSlug = parsed.meta["name"]?.isEmpty == false ? parsed.meta["name"]! : fallbackName
        var slug = Self.sanitizeSlug(rawSlug)
        if slug.count < 2 {
            slug = Self.sanitizeSlug(displayName)
        }
        if slug.count < 2 {
            slug = "skill-\(Int(Date().timeIntervalSince1970))"
        }

        let firstParagraph = parsed.body.components(separatedBy: "\n\n")
            .map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") })
        let description = [parsed.meta["description"], firstParagraph]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
            .map { String($0.prefix(180)) } ?? "Instrucciones personalizadas (`SKILL.md`)"
        let icon = parsed.meta["icon"]?.isEmpty == false ? parsed.meta["icon"]! : "book.closed.fill"

        let skillDir = rootDirectory.appendingPathComponent(slug, isDirectory: true)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)

        var scriptFilename: String? = nil
        if let sURL = scriptSourceURL,
           let scriptCode = try? String(contentsOf: sURL, encoding: .utf8) {
            if let violation = Self.validateScriptSafety(scriptCode) {
                throw NSError(domain: "SkillImport", code: 4, userInfo: [NSLocalizedDescriptionKey: "Script de la skill rechazado por seguridad (\(violation))."])
            }
            let destScript = skillDir.appendingPathComponent(sURL.lastPathComponent)
            try scriptCode.write(to: destScript, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destScript.path)
            scriptFilename = sURL.lastPathComponent
        }

        try trimmed.write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let manifest = ForgedSkillManifest(
            slug: slug,
            name: displayName,
            icon: icon,
            description: description,
            scriptFilename: scriptFilename,
            updatedAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(manifest)
        try jsonData.write(to: skillDir.appendingPathComponent("skill.json"), options: .atomic)
        return manifest
    }

    public func deleteSkill(slug rawSlug: String) throws {
        let slug = Self.sanitizeSlug(rawSlug)
        let dir = rootDirectory.appendingPathComponent(slug, isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Builds the system-prompt injection block for skills explicitly switched ON in the current chat.
    public func activeSkillsPromptBlock(slugs: [String], maxPerSkillChars: Int = 6_000, maxTotalChars: Int = 18_000) -> String {
        let uniqueSlugs = Array(Set(slugs.map { Self.sanitizeSlug($0) })).sorted()
        guard !uniqueSlugs.isEmpty else { return "" }

        var blocks: [String] = []
        var totalChars = 0

        for slug in uniqueSlugs {
            let mdURL = rootDirectory.appendingPathComponent(slug, isDirectory: true).appendingPathComponent("SKILL.md")
            guard let raw = try? String(contentsOf: mdURL, encoding: .utf8) else { continue }
            let parsed = Self.parseFrontmatter(from: raw)
            let title = parsed.meta["title"] ?? parsed.meta["name"] ?? slug
            let body = parsed.body.isEmpty ? raw : parsed.body
            let clipped = body.count > maxPerSkillChars
                ? String(body.prefix(maxPerSkillChars)) + "\n… [skill truncada por límite de contexto]"
                : body
            let section = "### Skill activa: \(title) (`\(slug)`)\n\(clipped)"
            if totalChars + section.count > maxTotalChars, !blocks.isEmpty {
                break
            }
            blocks.append(section)
            totalChars += section.count
        }

        guard !blocks.isEmpty else { return "" }
        return """
        [SKILLS ACTIVAS EN ESTE CHAT — APLICAR OBLIGATORIAMENTE]
        El usuario activó explícitamente estas skills (`SKILL.md`) para esta conversación. Sigue sus reglas, convenciones, formato y checklist al pie de la letra:

        \(blocks.joined(separator: "\n\n---\n\n"))
        """
    }

    public func forgeSkill(
        rawSlug: String,
        name: String,
        icon: String = "wand.and.stars",
        description: String,
        instructions: String,
        scriptLanguage: String? = nil,
        scriptCode: String? = nil
    ) throws -> ForgedSkillManifest {
        let slug = Self.sanitizeSlug(rawSlug.isEmpty ? name : rawSlug)
        guard slug.count >= 2 else {
            throw NSError(domain: "SkillForge", code: 1, userInfo: [NSLocalizedDescriptionKey: "Slug de skill inválido."])
        }

        let cleanScript = scriptCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanScript, !cleanScript.isEmpty, let violation = Self.validateScriptSafety(cleanScript) {
            throw NSError(domain: "SkillForge", code: 2, userInfo: [NSLocalizedDescriptionKey: "Script rechazado por seguridad (\(violation))."])
        }

        let fm = FileManager.default
        let skillDir = rootDirectory.appendingPathComponent(slug, isDirectory: true)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)

        var scriptFilename: String? = nil
        if let cleanScript, !cleanScript.isEmpty {
            let lang = (scriptLanguage ?? "python").lowercased()
            let filename = (lang == "bash" || lang == "sh" || lang == "shell") ? "run.sh" : "run.py"
            // Remove stale script of the other language if updating
            for candidate in ["run.py", "run.sh"] where candidate != filename {
                try? fm.removeItem(at: skillDir.appendingPathComponent(candidate))
            }
            let scriptURL = skillDir.appendingPathComponent(filename)
            try cleanScript.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            scriptFilename = filename
        }

        let markdown = """
        ---
        name: \(slug)
        title: \(name)
        description: \(description.replacingOccurrences(of: "\n", with: " "))
        executable: \(scriptFilename ?? "none")
        ---

        # \(name)

        \(description)

        ## Playbook & Instrucciones
        \(instructions)
        """
        try markdown.write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let manifest = ForgedSkillManifest(
            slug: slug,
            name: name,
            icon: icon.isEmpty ? "wand.and.stars" : icon,
            description: description,
            scriptFilename: scriptFilename,
            updatedAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(manifest)
        try jsonData.write(to: skillDir.appendingPathComponent("skill.json"), options: .atomic)
        return manifest
    }

    public func readSkillDetail(slug rawSlug: String) -> String? {
        let slug = Self.sanitizeSlug(rawSlug)
        let skillDir = rootDirectory.appendingPathComponent(slug, isDirectory: true)
        let mdURL = skillDir.appendingPathComponent("SKILL.md")
        guard let md = try? String(contentsOf: mdURL, encoding: .utf8) else { return nil }
        var sections = [md]
        for scriptName in ["run.py", "run.sh"] {
            let sURL = skillDir.appendingPathComponent(scriptName)
            if let code = try? String(contentsOf: sURL, encoding: .utf8) {
                sections.append("\n## Script ejecutable (`\(scriptName)`)\n```\n\(code.prefix(4000))\n```")
            }
        }
        return sections.joined(separator: "\n")
    }

    public func runSkillScript(slug rawSlug: String, argumentsJSON: String, timeoutSeconds: Double = 60) async throws -> String {
        let slug = Self.sanitizeSlug(rawSlug)
        let skillDir = rootDirectory.appendingPathComponent(slug, isDirectory: true)
        let fm = FileManager.default

        let pyURL = skillDir.appendingPathComponent("run.py")
        let shURL = skillDir.appendingPathComponent("run.sh")

        let executable: String
        let scriptPath: String
        if fm.fileExists(atPath: pyURL.path) {
            executable = "/usr/bin/python3"
            scriptPath = pyURL.path
        } else if fm.fileExists(atPath: shURL.path) {
            executable = "/bin/bash"
            scriptPath = shURL.path
        } else {
            return "La skill '\(slug)' es una guía declarativa (no tiene `run.py` ni `run.sh`). Lee sus instrucciones con `skill_list(slug: \"\(slug)\")` y síguelas con tus herramientas."
        }

        if let code = try? String(contentsOfFile: scriptPath, encoding: .utf8),
           let violation = Self.validateScriptSafety(code) {
            return "Ejecución bloqueada por seguridad: \(violation)."
        }

        let datasetsDir = "/tmp/localmind_datasets"
        try? fm.createDirectory(atPath: datasetsDir, withIntermediateDirectories: true)

        return try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = [scriptPath]
            proc.currentDirectoryURL = skillDir

            var env = ProcessInfo.processInfo.environment
            env["SKILL_ARGS_JSON"] = argumentsJSON
            env["SKILL_DIR"] = skillDir.path
            env["LOCALMIND_DATASETS_DIR"] = datasetsDir
            env["PYTHONIOENCODING"] = "utf-8"
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let box = SkillProcessResumeBox()
            proc.terminationHandler = { finished in
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let stdout = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let status = finished.terminationStatus

                var pieces: [String] = ["Skill '\(slug)' finalizada (código \(status))."]
                if !stdout.isEmpty {
                    pieces.append(String(stdout.prefix(6_000)))
                }
                if !stderr.isEmpty {
                    pieces.append("[stderr]\n" + String(stderr.prefix(1_500)))
                }
                box.resumeOnce {
                    continuation.resume(returning: pieces.joined(separator: "\n"))
                }
            }

            do {
                try proc.run()
            } catch {
                box.resumeOnce {
                    continuation.resume(throwing: error)
                }
                return
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) {
                if proc.isRunning {
                    proc.terminate()
                    box.resumeOnce {
                        continuation.resume(returning: "Error: La skill '\(slug)' excedió el tiempo límite (\(Int(timeoutSeconds))s) y fue detenida.")
                    }
                }
            }
        }
    }

    public func catalogPromptBlock() -> String {
        let skills = listSkills()
        var lines: [String] = [
            "[CAPACIDAD DE INTERFACES VISUALES (`artifact_create`) Y AUTO-EVOLUCIÓN DE SKILLS (`skill_forge`)]",
            "- Cuando el usuario pida un dashboard, reporte visual, tabla interactiva, comparador o HTML (o cuando mostrar miles de datos en el chat sea incómodo): NO vuelques listas gigantes en el chat ni teclees cientos de filas a mano. Si el JSON crudo aún no tiene categorías/etiquetas, enriquécelo primero en paralelo con `swarm_classify_dataset`, y luego invoca `artifact_create` escribiendo ~70-120 líneas de HTML/CSS/JS moderno que lean `window.__DATASET__` pasando `dataset_path`.",
            "- Cuando construyas un flujo repetible valioso o el usuario quiera que aprendas/guardes una habilidad para futuras rutinas, cristalízala con `skill_forge` (instrucciones + script Python/Bash opcional reutilizable con `skill_run`)."
        ]
        if !skills.isEmpty {
            lines.append("\nSkills aprendidas disponibles en este Mac (`~/Library/Application Support/LocalMind/skills/`):")
            for s in skills.prefix(20) {
                let mode = s.scriptFilename != nil
                    ? "⚡ Ejecutable con `skill_run(slug: \"\(s.slug)\")`"
                    : "📖 Playbook (`skill_list(slug: \"\(s.slug)\")`)"
                lines.append("• `\(s.slug)` (\(s.name)): \(s.description) [\(mode)]")
            }
        }
        return lines.joined(separator: "\n")
    }
}

private final class SkillProcessResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resumeOnce(_ block: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return }
        resumed = true
        block()
    }
}

// MARK: - Skill Tools (`skill_list`, `skill_forge`, `skill_run`)

public struct SkillListTool: AgentTool {
    private let store: ForgedSkillStore

    public let descriptor = ToolDescriptor(
        name: "skill_list",
        description: "Lista las Skills autónomas aprendidas en LocalMind o inspecciona el playbook/script completo de una Skill específica pasando su `slug`.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "slug": {
              "type": "string",
              "description": "Opcional. Si se indica, devuelve el SKILL.md y código completo de esa Skill."
            }
          }
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(store: ForgedSkillStore = ForgedSkillStore()) {
        self.store = store
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        if let slug = (arguments["slug"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !slug.isEmpty {
            return ("Leer skill '\(slug)'", nil)
        }
        return ("Catálogo de Skills aprendidas", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        if let slug = (arguments["slug"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !slug.isEmpty {
            if let detail = store.readSkillDetail(slug: slug) {
                return detail
            }
            return "No existe ninguna Skill guardada con slug '\(slug)'."
        }
        let skills = store.listSkills()
        guard !skills.isEmpty else {
            return "Aún no hay Skills forjadas en `~/Library/Application Support/LocalMind/skills/`. Puedes crear una nueva con `skill_forge`."
        }
        return skills.map { s in
            let kind = s.scriptFilename.map { "ejecutable (\($0))" } ?? "playbook"
            return "• \(s.slug) — \(s.name) [\(kind)]: \(s.description)"
        }.joined(separator: "\n")
    }
}

public struct SkillForgeTool: AgentTool {
    private let store: ForgedSkillStore

    public let descriptor = ToolDescriptor(
        name: "skill_forge",
        description: """
        Crea o actualiza una Skill permanente en LocalMind (`SKILL.md` + script Python o Bash opcional) para que el agente aprenda rutinas reutilizables (auditorías, análisis de datos, automatizaciones, generadores de datasets). \
        El script recibe `SKILL_ARGS_JSON` y `LOCALMIND_DATASETS_DIR` en variables de entorno.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "slug": {
              "type": "string",
              "description": "Identificador corto en kebab-case (ej. 'auditoria-visual-correo', 'resumen-finanzas')."
            },
            "name": {
              "type": "string",
              "description": "Nombre legible de la Skill."
            },
            "description": {
              "type": "string",
              "description": "Cuándo debe activarse y qué resuelve (1-2 frases)."
            },
            "instructions": {
              "type": "string",
              "description": "Playbook paso a paso para ejecutar esta Skill con excelencia."
            },
            "script_language": {
              "type": "string",
              "enum": ["python", "bash"],
              "description": "Opcional. Lenguaje del script automatizado reutilizable (`run.py` o `run.sh`)."
            },
            "script_code": {
              "type": "string",
              "description": "Opcional. Código Python 3 o Bash limpio que procesa datos y guarda JSON en `os.environ['LOCALMIND_DATASETS_DIR']` o imprime resultados estructurados."
            }
          },
          "required": ["slug", "name", "description", "instructions"]
        }
        """#,
        permissionTier: .yellowSession
    )

    public init(store: ForgedSkillStore = ForgedSkillStore()) {
        self.store = store
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let name = (arguments["name"] as? String) ?? (arguments["slug"] as? String) ?? "Skill"
        let hasScript = ((arguments["script_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        return ("\(name)\(hasScript ? " + script" : "")", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let slug = (arguments["slug"] as? String) ?? ""
        let name = (arguments["name"] as? String) ?? slug
        let description = (arguments["description"] as? String) ?? ""
        let instructions = (arguments["instructions"] as? String) ?? ""
        let scriptLanguage = arguments["script_language"] as? String
        let scriptCode = arguments["script_code"] as? String

        let manifest = try store.forgeSkill(
            rawSlug: slug,
            name: name,
            description: description,
            instructions: instructions,
            scriptLanguage: scriptLanguage,
            scriptCode: scriptCode
        )
        let dirPath = store.rootDirectory.appendingPathComponent(manifest.slug).path
        let execNote = manifest.scriptFilename.map { " con script ejecutable `\($0)` (invócame con `skill_run`)" } ?? ""
        return "Skill '\(manifest.name)' (`\(manifest.slug)`) cristalizada permanentemente en '\(dirPath)'\(execNote)."
    }
}

public struct SkillRunTool: AgentTool {
    private let store: ForgedSkillStore

    public let descriptor = ToolDescriptor(
        name: "skill_run",
        description: "Ejecuta el script automatizado (`run.py` o `run.sh`) de una Skill aprendida en LocalMind pasándole parámetros en `args`.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "slug": {
              "type": "string",
              "description": "Slug de la Skill a ejecutar."
            },
            "args": {
              "type": "object",
              "description": "Diccionario opcional de parámetros que el script leerá desde `SKILL_ARGS_JSON`."
            }
          },
          "required": ["slug"]
        }
        """#,
        permissionTier: .yellowSession
    )

    public init(store: ForgedSkillStore = ForgedSkillStore()) {
        self.store = store
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let slug = (arguments["slug"] as? String) ?? "skill"
        return ("Ejecutar '\(slug)'", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let slug = (arguments["slug"] as? String) ?? ""
        var argsJSON = "{}"
        if let dict = arguments["args"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dict),
           let encoded = String(data: data, encoding: .utf8) {
            argsJSON = encoded
        }
        return try await store.runSkillScript(slug: slug, argumentsJSON: argsJSON)
    }
}

// MARK: - General Data-Bound Interactive Artifact Engine (`artifact_create` — Zero Domain Templates)

public struct ArtifactCreateTool: AgentTool {
    public let artifactsDirectory: URL
    public let autoOpenBrowser: Bool
    public let datasetsDirectory: String

    public let descriptor = ToolDescriptor(
        name: "artifact_create",
        description: """
        Crea y abre una aplicación web / dashboard / visualización HTML5+CSS+JS interactiva diseñada a medida por ti para CUALQUIER tema (correos, finanzas, código, noticias, libros, métricas). \
        SUPERPODER CLAVE: Si pasas `dataset_path` apuntando a un archivo `.json` local (ej. `/tmp/localmind_datasets/mail_inspect_latest.json`), el motor inyecta automáticamente todo el JSON en `window.__DATASET__` (y `window.DATASET`) sin gastar tus tokens. Así tú solo escribes ~80-120 líneas de interfaz elegante, tarjetas KPI, gráficas CSS/SVG, buscador y filtros leyendo `window.__DATASET__`.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "title": {
              "type": "string",
              "description": "Título del Artifact visual (ej. 'Auditoría Interactiva de Bandeja', 'Comparador de Génesis')."
            },
            "html": {
              "type": "string",
              "description": "Código HTML5 completo (con <style> moderno dark/light y <script> interactivo que lee `window.__DATASET__` si hay `dataset_path`). NO pegues cientos de filas estáticas: renderízalas dinámicamente en JS desde `window.__DATASET__`."
            },
            "dataset_path": {
              "type": "string",
              "description": "Opcional. Ruta a un archivo `.json` local cuyos datos se inyectarán automáticamente como `window.__DATASET__` antes de tu `<script>`."
            },
            "open_in_browser": {
              "type": "boolean",
              "description": "Si es true (por defecto), abre el Artifact automáticamente en el navegador del usuario."
            }
          },
          "required": ["title", "html"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init(artifactsDirectory: URL? = nil, autoOpenBrowser: Bool = true, datasetsDirectory: String = "/tmp/localmind_datasets") {
        if let artifactsDirectory {
            self.artifactsDirectory = artifactsDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.artifactsDirectory = appSupport
                .appendingPathComponent("LocalMind", isDirectory: true)
                .appendingPathComponent("artifacts", isDirectory: true)
        }
        self.autoOpenBrowser = autoOpenBrowser
        self.datasetsDirectory = datasetsDirectory
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let title = ((arguments["title"] as? String) ?? "Artifact Interactivo").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, nil)
    }

    /// Datasets `.json` en `/tmp/localmind_datasets/` modificados dentro de `maxAgeSeconds`, ordenados del más reciente al más viejo.
    public static func recentDatasets(maxAgeSeconds: TimeInterval, directory: String = "/tmp/localmind_datasets") -> [(path: String, modified: Date)] {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        let now = Date()
        var out: [(path: String, modified: Date)] = []
        for file in files where file.hasSuffix(".json") {
            let full = directory + "/" + file
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: full),
                  let modified = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) < maxAgeSeconds else { continue }
            out.append((full, modified))
        }
        return out.sorted { $0.modified > $1.modified }
    }

    /// Resumen compacto de las claves raíz del dataset inyectado (anti-alucinación: el modelo ve qué contiene de verdad).
    static func datasetKeySummary(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        var parts: [String] = []
        for key in obj.keys.sorted() {
            if let arr = obj[key] as? [Any] {
                parts.append("\(key)[\(arr.count)]")
            } else {
                parts.append(key)
            }
        }
        return parts.joined(separator: ", ")
    }


    // MARK: - Real-Engine JavaScript Validation (JavaScriptCore = the same engine as Safari)

    /// Extracts inline `<script>` bodies (document order), skipping external `src=` tags.
    static func extractScriptBodies(_ html: String) -> [String] {
        var result: [String] = []
        var cursor = html.startIndex
        while let openRange = html.range(of: "<script", options: .caseInsensitive, range: cursor..<html.endIndex) {
            guard let tagClose = html.range(of: ">", range: openRange.upperBound..<html.endIndex) else { break }
            let tagContent = html[openRange.lowerBound..<tagClose.upperBound].lowercased()
            let isExternal = tagContent.contains("src=")
            guard let closeRange = html.range(of: "</script>", options: .caseInsensitive, range: tagClose.upperBound..<html.endIndex) else { break }
            if !isExternal {
                result.append(String(html[tagClose.upperBound..<closeRange.lowerBound]))
            }
            cursor = closeRange.upperBound
        }
        return result
    }

    /// Universal DOM shim: a recursive Proxy that absorbs any browser API call without throwing,
    /// while REAL data arrays/objects flow through real JS logic so genuine bugs still crash loudly.
    static let domShimJS = """
    var window = this;
    var globalThis = this;
    var __domshim = (function () {
      var handler = {
        get: function (t, prop) {
          if (prop === Symbol.toPrimitive) return function () { return ''; };
          if (prop === Symbol.iterator) return function () { var done = false; return { next: function () { if (done) { return { done: true }; } done = true; return { done: true }; } }; };
          if (prop === 'length') return 0;
          return __domshim;
        },
        set: function () { return true; },
        apply: function () { return __domshim; },
        construct: function () { return __domshim; },
        has: function () { return true; }
      };
      return new Proxy(function () {}, handler);
    })();
    var console = { log: function () {}, warn: function () {}, error: function () {}, info: function () {}, debug: function () {}, table: function () {} };
    var navigator = { userAgent: 'LocalMindValidator', language: 'es' };
    var location = { href: 'file:///artifact.html', hash: '', search: '', pathname: '/' };
    var localStorage = { getItem: function () { return null; }, setItem: function () {}, removeItem: function () {}, clear: function () {} };
    var sessionStorage = localStorage;
    var alert = function () {}; var confirm = function () { return true; }; var prompt = function () { return ''; };
    var fetch = function () { return __domshim; };
    var __timerBudget = 120;
    var setTimeout = function (cb) { if (__timerBudget-- > 0 && typeof cb === 'function') { cb(); } return 0; };
    var setInterval = function () { return 0; };
    var clearTimeout = function () {}; var clearInterval = function () {};
    var requestAnimationFrame = function (cb) { if (__timerBudget-- > 0 && typeof cb === 'function') { cb(0); } return 0; };
    var document = {
      addEventListener: function (ev, cb) { if (typeof cb === 'function') { cb(); } },
      removeEventListener: function () {},
      getElementById: function () { return __domshim; },
      querySelector: function () { return __domshim; },
      querySelectorAll: function () { return []; },
      createElement: function () { return __domshim; },
      createTextNode: function () { return __domshim; },
      createDocumentFragment: function () { return __domshim; },
      body: __domshim,
      head: __domshim,
      documentElement: __domshim,
      hidden: false,
      readyState: 'complete',
      title: ''
    };
    window.addEventListener = function (ev, cb) { if (typeof cb === 'function') { cb(); } };
    window.removeEventListener = function () {};
    window.innerWidth = 1280; window.innerHeight = 800;
    window.devicePixelRatio = 2;
    window.matchMedia = function () { return { matches: false, addEventListener: function () {}, addListener: function () {} }; };
    window.getComputedStyle = function () { return __domshim; };
    """

    /// Runs every inline script through JavaScriptCore with the DOM shim and returns the first uncaught error, if any.
    /// This is the "real judge": broken JS never reaches the user's browser — the model gets the exact error and self-corrects.
    static func validateArtifactScripts(_ html: String) -> String? {
        #if canImport(JavaScriptCore)
        let bodies = extractScriptBodies(html)
        guard !bodies.isEmpty else { return nil }
        guard let ctx = JSContext() else { return nil }
        var firstError: String? = nil
        ctx.exceptionHandler = { _, exc in
            if firstError == nil, let exc {
                firstError = exc.toString()
            }
        }
        ctx.evaluateScript(domShimJS)
        guard firstError == nil else { return nil } // shim failure must never block artifacts
        for body in bodies {
            if firstError != nil { break }
            ctx.evaluateScript(body)
        }
        return firstError
        #else
        return nil
        #endif
    }

    public static func assembleHTML(title: String, rawHTML: String, datasetJSON: String?) -> String {
        var cleaned = rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let lower = cleaned.lowercased()
        if !lower.contains("<html") && !lower.contains("<!doctype") {
            let safeTitle = title
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            cleaned = """
            <!DOCTYPE html>
            <html lang="es">
            <head>
            <meta charset="UTF-8">
            <meta name="viewport" content="width=device-width, initial-scale=1.0">
            <title>\(safeTitle)</title>
            </head>
            <body>
            \(cleaned)
            </body>
            </html>
            """
        }

        if let datasetJSON, !datasetJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Escape `</` inside JSON string literals so embedded HTML/email tags never close `<script>` early.
            let safeJSON = datasetJSON.replacingOccurrences(of: "</", with: "<\\/")
            let injection = "<script>window.__DATASET__ = \(safeJSON);\nwindow.DATASET = window.__DATASET__;\ntry { window.__DATASET__.toString = function() { return JSON.stringify(window.__DATASET__); }; } catch (e) {}</script>\n"

            if let headClose = cleaned.range(of: "</head>", options: .caseInsensitive) {
                cleaned.insert(contentsOf: injection, at: headClose.lowerBound)
            } else if let firstScript = cleaned.range(of: "<script", options: .caseInsensitive) {
                cleaned.insert(contentsOf: injection, at: firstScript.lowerBound)
            } else {
                cleaned = injection + cleaned
            }
        }
        return cleaned
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let title = ((arguments["title"] as? String) ?? "Artifact LocalMind").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawHTML = (arguments["html"] as? String) ?? ""
        guard !rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Error: `html` está vacío."
        }

        var datasetJSON: String? = nil
        var datasetBytes = 0
        var autoInjectedPath: String? = nil
        if let rawDatasetPath = (arguments["dataset_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawDatasetPath.isEmpty {
            let expanded = BuiltInTools.expandPath(rawDatasetPath)
            guard FileManager.default.fileExists(atPath: expanded) else {
                let available = Self.recentDatasets(maxAgeSeconds: 86400, directory: datasetsDirectory)
                let listHint = available.isEmpty
                    ? "No hay ningún dataset `.json` en `/tmp/localmind_datasets/`."
                    : "Datasets disponibles ahora mismo: \(available.map(\.path).joined(separator: " · "))"
                return """
                Error recuperable: El archivo `dataset_path` no existe en '\(expanded)'. \(listHint) \
                Vuelve a invocar `artifact_create` con un `dataset_path` válido (o ejecuta antes la herramienta que genera el JSON).
                """
            }
            let lowerHTML = rawHTML.lowercased()
            if !lowerHTML.contains("</script>") {
                return """
                Error recuperable: Pasaste `dataset_path` pero tu `html` quedó incompleto o no incluyó un bloque `<script>...</script>` cerrado para renderizar `window.__DATASET__`. \
                Vuelve a invocar `artifact_create` ahora usando un `<style>` más compacto (~20-30 líneas) para que entre completo todo el `<body>` y el `<script>` hasta `</html>`.
                """
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: expanded))
            datasetBytes = data.count
            datasetJSON = String(decoding: data, as: UTF8.self)
        } else if rawHTML.contains("window.__DATASET__") || rawHTML.contains("window.DATASET") {
            // Auto-rescate: el modelo escribió una interfaz que lee `window.__DATASET__` pero olvidó pasar `dataset_path`.
            // El dataset correcto es casi siempre el generado segundos antes en este mismo pipeline (mail_inspect / news_radar / swarm_classify_dataset).
            let candidates = Self.recentDatasets(maxAgeSeconds: 7200, directory: datasetsDirectory)
            if let newest = candidates.first {
                let data = try Data(contentsOf: URL(fileURLWithPath: newest.path))
                datasetBytes = data.count
                datasetJSON = String(decoding: data, as: UTF8.self)
                autoInjectedPath = newest.path
            } else {
                return """
                Error recuperable: Tu HTML lee `window.__DATASET__` pero no pasaste `dataset_path` y no existe ningún dataset `.json` reciente en `/tmp/localmind_datasets/`. \
                Ejecuta primero la herramienta del pipeline que genera el JSON (ej. `mail_inspect` / `news_radar` + `swarm_classify_dataset`) y vuelve a invocar `artifact_create` pasando `dataset_path` explícito.
                """
            }
        }

        let finalHTML = Self.assembleHTML(title: title, rawHTML: rawHTML, datasetJSON: datasetJSON)

        // Real-engine judge: run the artifact's JS through JavaScriptCore (Safari's engine) BEFORE writing the file.
        // If it crashes, the model gets the exact error and self-corrects instead of shipping an empty dashboard.
        if let jsError = Self.validateArtifactScripts(finalHTML) {
            return """
            Error recuperable: Tu JavaScript explotó al ejecutarlo con el motor real de Safari (JavaScriptCore) ANTES de abrir — por eso el dashboard habría salido vacío:
            `\(jsError)`
            Corrige el <script> y vuelve a invocar `artifact_create` con el MISMO `dataset_path`. Recuerda: `window.__DATASET__` ya es un OBJETO JavaScript listo — NO uses `JSON.parse()` sobre él ni sobre `window.DATASET`; accede directo: `const d = window.__DATASET__;` y recorre `d.senders`, `d.category_totals`, etc.
            """
        }

        try FileManager.default.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)

        let slug = ForgedSkillStore.sanitizeSlug(title)
        let stamp = Int(Date().timeIntervalSince1970)
        let filename = "\(slug.isEmpty ? "artifact" : slug)-\(stamp).html"
        let outURL = artifactsDirectory.appendingPathComponent(filename)
        try finalHTML.write(to: outURL, atomically: true, encoding: .utf8)

        let shouldOpen = (arguments["open_in_browser"] as? Bool) ?? true
        if autoOpenBrowser && shouldOpen {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = [outURL.path]
            try? proc.run()
        }

        let kb = Double(finalHTML.utf8.count) / 1024.0
        var dsInfo = ""
        if datasetBytes > 0, let datasetJSON {
            let autoNote = autoInjectedPath.map { " (auto-rescatado desde '\($0)' porque tu HTML referencia `window.__DATASET__` — para la próxima pasa `dataset_path` explícito)" } ?? ""
            let keys = Self.datasetKeySummary(datasetJSON)
            var warning = ""
            if !datasetJSON.contains("\"category_totals\""),
               rawHTML.contains("category") {
                warning = " ⚠️ OJO: el dataset inyectado NO tiene `category_totals` ni filas clasificadas — si tu interfaz filtra por categorías saldrá vacía/Undefined. Ejecuta `swarm_classify_dataset` sobre el JSON y vuelve a crear el Artifact."
            }
            dsInfo = " (datos inyectados en `window.__DATASET__`: \(String(format: "%.1f KB", Double(datasetBytes) / 1024.0))\(autoNote). Claves raíz REALES del dataset: \(keys). Tu resumen al usuario debe usar solo cifras coherentes con estas claves)\(warning)"
        } else {
            dsInfo = " (SIN datos inyectados: no pasaste `dataset_path` — el Artifact es solo visual/estático)"
        }
        return """
        Artifact interactivo '\(title)' creado exitosamente\(dsInfo) — peso total: \(String(format: "%.1f KB", kb)).
        ARTIFACT_PATH: \(outURL.path)
        \(autoOpenBrowser && shouldOpen ? "Ya se abrió en el navegador del usuario. Entrega solo un resumen ejecutivo breve en el chat sin repetir todas las filas." : "Listo para abrir.")
        """
    }
}

// MARK: - General Parallel Multi-Agent Dataset Classifier (`swarm_classify_dataset`)

public struct SwarmClassifyDatasetTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "swarm_classify_dataset",
        description: """
        Clasifica en paralelo (usando tus slots Metal simultáneos y un Guardián de Seguridad) los elementos de CUALQUIER dataset `.json` local (correos, transacciones, noticias, archivos, tareas). \
        Escribe directamente en cada fila `item.category` (uno de los valores exactos de `categories`) e `item.reason` (motivo breve), además de `dataset.category_totals` en la raíz del JSON, dejándolo 100% listo para `artifact_create` sin un solo `Undefined`.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "dataset_path": {
              "type": "string",
              "description": "Ruta al archivo `.json` a enriquecer (ej. '/tmp/localmind_datasets/mail_inspect_latest.json')."
            },
            "items_key": {
              "type": "string",
              "description": "Clave del arreglo dentro del JSON (ej. 'senders', 'items', 'rows'). Si se omite, se detecta automáticamente."
            },
            "categories": {
              "type": "array",
              "items": { "type": "string" },
              "description": "Categorías exactas permitidas (ej. ['BASURA', 'PUBLICIDAD', 'INTERESANTE', 'PROTEGER'])."
            },
            "criteria": {
              "type": "string",
              "description": "Criterio claro de clasificación para los agentes paralelos."
            },
            "max_items": {
              "type": "integer",
              "description": "Cuántos elementos principales clasificar con IA profunda en lotes paralelos (por defecto 125, máximo 250; el resto recibe clasificación rápida consistente para que 0 filas queden sin categoría)."
            }
          },
          "required": ["dataset_path", "categories"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let cats = (arguments["categories"] as? [String]) ?? []
        let path = ((arguments["dataset_path"] as? String) ?? "dataset.json")
        let base = URL(fileURLWithPath: path).lastPathComponent
        return ("\(base) → [\(cats.joined(separator: " · "))]", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        // Handled directly in `AgentLoopActor.executeSwarmDatasetClassifier` with live `LLMEngine` access.
        return "Ejecución delegada al Swarm."
    }
}
