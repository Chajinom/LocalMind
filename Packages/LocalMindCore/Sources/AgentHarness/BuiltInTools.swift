import Foundation
import PDFKit
import CoreDomain

public enum BuiltInTools {
    public static func all() -> [any AgentTool] {
        [
            FileSystemOutlineTool(),
            FileSystemListTool(),
            FileSystemReadTool(),
            FileSystemSearchTool(),
            FileSystemEditTool(),
            FileSystemWriteTool(),
            ShellExecTool(),
            ShellBgStartTool(),
            ShellBgOutputTool(),
            ShellBgStopTool(),
            WebPreviewInspectTool(),
            MacDesktopObserveTool(),
            MacDesktopActTool(),
            NewsRadarTool(),
            WebSearchTool(),
            WebFetchTool(),
            MailInspectTool(),
            MailTrashSendersTool(),
            SwarmClassifyDatasetTool(),
            ArtifactCreateTool(),
            SkillListTool(),
            SkillForgeTool(),
            SkillRunTool(),
            AgentPlanTool(),
            DelegateToBotTool(),
            SwarmDelegateTool(),
            MissionBatchTool(),
            AskUserTool(),
        ] + AppleAppsTools.all() + CodingTools.all()
    }

    /// Builds a macOS developer environment with Homebrew, nvm, volta, fnm, cargo and local bins in PATH,
    /// because GUI `.app` bundles launched from Finder/Applications inherit only `/usr/bin:/bin:/usr/sbin:/sbin`.
    public static func enrichedShellEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var extraPaths: [String] = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "\(home)/.local/bin",
            "\(home)/.volta/bin",
            "\(home)/.fnm/current/bin",
            "\(home)/.cargo/bin",
            "\(home)/.pyenv/shims",
        ]
        let nvmNodesDir = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmNodesDir),
           let latest = versions.filter({ $0.hasPrefix("v") }).sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }).first {
            extraPaths.insert("\(nvmNodesDir)/\(latest)/bin", at: 0)
        }
        let current = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":")
            .map(String.init)
        var merged: [String] = []
        for p in extraPaths + current + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
            if !p.isEmpty && !merged.contains(p) {
                merged.append(p)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        if env["HOME"] == nil { env["HOME"] = home }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    /// Fast, zero-subprocess radar of installed developer/media CLI binaries on this Mac
    /// so Constructor knows immediately what tools exist without guessing or wasting turns.
    public static func detectAvailableCLITools(
        candidates: [String] = ["node", "npm", "npx", "python3", "ffmpeg", "git", "brew", "sips", "qlmanage", "swift", "curl"]
    ) -> (installed: [String], missing: [String]) {
        let env = enrichedShellEnvironment()
        let pathDirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let fm = FileManager.default
        var installed: [String] = []
        var missing: [String] = []
        for bin in candidates {
            let found = pathDirs.contains { dir in
                fm.isExecutableFile(atPath: "\(dir)/\(bin)")
            }
            if found {
                installed.append(bin)
            } else {
                missing.append(bin)
            }
        }
        return (installed, missing)
    }

    static func expandPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    /// Zero-copy structural & lead digest for files/folders dropped into the chat so the model understands
    /// the attachment immediately without duplicating files on disk or blowing up n_ctx.
    public static func buildAttachmentContextDigest(for attachment: ChatAttachment) -> String {
        if attachment.kind == .image {
            return "[IMAGEN ADJUNTA EN ESTE MENSAJE: \(attachment.displayName)]"
        }
        guard let path = attachment.filePath, FileManager.default.fileExists(atPath: path) else {
            return "[ADJUNTO: \(attachment.displayName)]"
        }
        let url = URL(fileURLWithPath: path)
        if attachment.kind == .directory {
            let tree = FileSystemOutlineTool.buildDirectoryTree(at: url, maxDepth: 2)
            let capped = tree.count > 1_800 ? String(tree.prefix(1_800)) + "\n[…usa fs_outline o fs_read para explorar más]" : tree
            return "[CARPETA ADJUNTA POR EL USUARIO: \(attachment.displayName) · Ruta: \(path)]\n\(capped)"
        }

        let ext = url.pathExtension.lowercased()
        if OfficeDocumentReader.supportedExtensions.contains(ext),
           let extracted = OfficeDocumentReader.extractText(from: url) {
            let capped = extracted.count > 3_200
                ? String(extracted.prefix(3_200)) + "\n[…usa fs_read con path=\"\(path)\" y start_line para leer el resto]"
                : extracted
            return """
            [DOCUMENTO \(ext.uppercased()) ADJUNTO POR EL USUARIO: \(attachment.displayName) · Ruta: \(path)]
            \(capped)
            """
        }

        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              !data.prefix(512).contains(0) else {
            return "[ARCHIVO BINARIO ADJUNTO: \(attachment.displayName) (\(attachment.fileSizeBytes) B) · Ruta: \(path)]"
        }
        let text = String(decoding: data.prefix(256 * 1024), as: UTF8.self)
        let lines = text.components(separatedBy: "\n")
        let headings = lines.enumerated().compactMap { idx, l -> String? in
            let t = l.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("#") && t.count <= 110 else { return nil }
            return "L\(idx + 1): \(t)"
        }
        let headingBlock = headings.isEmpty
            ? ""
            : "Índice rápido (\(headings.count) secciones): " + headings.prefix(22).joined(separator: " | ") + (headings.count > 22 ? " …" : "") + "\n"
        let sampleLines = lines.prefix(45).joined(separator: "\n")
        let cappedSample = sampleLines.count > 1_600 ? String(sampleLines.prefix(1_600)) + "\n[…]" : sampleLines
        return """
        [DOCUMENTO ADJUNTO POR EL USUARIO: \(attachment.displayName) · Ruta: \(path) · ~\(lines.count) líneas]
        \(headingBlock)Extracto inicial:
        \(cappedSample)
        [Si necesitas leer otra sección puntual usa fs_read con path="\(path)" y start_line]
        """
    }
}

// MARK: - 1. fs_list (Green)

public struct FileSystemListTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "fs_list",
        description: "Lista los archivos y subdirectorios de una ruta local en el Mac.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta absoluta o con ~ del directorio a listar (ej. ~/Desktop)."
            }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let path = (arguments["path"] as? String) ?? "~"
        return (path, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = (arguments["path"] as? String) ?? "~"
        let expanded = BuiltInTools.expandPath(rawPath)
        let url = URL(fileURLWithPath: expanded)
        let fm = FileManager.default

        guard fm.fileExists(atPath: url.path) else {
            return "Error: El directorio '\(rawPath)' no existe."
        }

        let items = try fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        )

        let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let limited = sorted.prefix(150)

        var lines: [String] = ["Directorio: \(url.path) (\(items.count) elementos)"]
        for item in limited {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                lines.append("[DIR]  \(item.lastPathComponent)/")
            } else {
                let bytes = values?.fileSize ?? 0
                lines.append("[FILE] \(item.lastPathComponent) (\(bytes) B)")
            }
        }
        if items.count > 150 {
            lines.append("... y \(items.count - 150) elementos más.")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 2. fs_read (Green)

public struct FileSystemReadTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "fs_read",
        description: "Lee archivos de texto con numeración de líneas, documentos de oficina (.xlsx Excel con hojas y enlaces, .docx Word, .pptx, .pdf, .rtf) e imágenes locales (.png, .jpg, .webp, .heic, .gif) para inspección visual.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta del archivo a leer."
            },
            "start_line": {
              "type": "integer",
              "description": "Línea inicial (1-based, opcional)."
            },
            "max_lines": {
              "type": "integer",
              "description": "Máximo de líneas a leer (por defecto 200, máximo 450)."
            }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let path = (arguments["path"] as? String) ?? ""
        return ((path as NSString).lastPathComponent, path)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let rawPath = arguments["path"] as? String, !rawPath.isEmpty else {
            return "Error: Falta el parámetro obligatorio 'path'."
        }
        let expanded = BuiltInTools.expandPath(rawPath)
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "Error: El archivo '\(rawPath)' no existe."
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? Int64) ?? 0
        if fileSize > 50 * 1024 * 1024 {
            return "Error: El archivo pesa más de 50 MB (\(fileSize) bytes)."
        }

        if ChatAttachment.supportedImageExtensions.contains(url.pathExtension.lowercased()) {
            guard ChatAttachment.encodeImageFileToDataURI(atPath: url.path) != nil else {
                return "Error: No se pudo decodificar la imagen '\(url.lastPathComponent)'."
            }
            return "Imagen cargada para inspección visual: \(url.lastPathComponent) (\(fileSize) B).\n[IMAGEN_LOCAL_VISION:\(url.path)]"
        }

        let text: String
        let ext = url.pathExtension.lowercased()
        if OfficeDocumentReader.supportedExtensions.contains(ext) {
            guard let extracted = OfficeDocumentReader.extractText(from: url) else {
                return "Error: No se pudo extraer texto de '\(url.lastPathComponent)'. Puedes inspeccionarlo con `shell_exec` usando python3."
            }
            text = extracted
        } else {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            // Check first 512 bytes for null bytes to avoid dumping binary files
            if data.prefix(512).contains(0) {
                return "Error: '\(url.lastPathComponent)' es un archivo binario (\(data.count) bytes). Si necesitas extraer datos de él, usa `shell_exec` con python3 o herramientas de macOS."
            }
            text = String(decoding: data, as: UTF8.self)
        }

        let allLines = text.components(separatedBy: "\n")
        let start = max(1, (arguments["start_line"] as? Int) ?? 1)
        let maxLines = min(450, max(1, (arguments["max_lines"] as? Int) ?? 200))
        let startIndex = min(start - 1, allLines.count)
        let requestedEnd = min(startIndex + maxLines, allLines.count)

        var bodyLines: [String] = []
        var usedChars = 0
        var actualEnd = startIndex
        let charBudget = 14_000
        for idx in startIndex..<requestedEnd {
            let formatted = String(format: "%5d | %@", idx + 1, allLines[idx])
            if usedChars + formatted.count > charBudget && !bodyLines.isEmpty {
                break
            }
            bodyLines.append(formatted)
            usedChars += formatted.count + 1
            actualEnd = idx + 1
        }

        let moreHint = actualEnd < allLines.count
            ? " — restan \(allLines.count - actualEnd) líneas; usa start_line: \(actualEnd + 1) o fs_outline para saltar a otra sección"
            : " — fin del archivo"
        let header = "Archivo: \(url.path) (líneas \(startIndex + 1)-\(actualEnd) de \(allLines.count)\(moreHint))"
        return ([header] + bodyLines).joined(separator: "\n")
    }
}

// MARK: - 3. fs_search (Green — Ripgrep / Line-Numbered Deterministic Search)

public struct FileSystemSearchTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "fs_search",
        description: "Busca texto o nombres de archivo dentro de un directorio devolviendo rutas, números de línea exactos y fragmentos coincidentes (usa ripgrep si está disponible).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "directory": {
              "type": "string",
              "description": "Directorio base donde buscar."
            },
            "query": {
              "type": "string",
              "description": "Texto literal o patrón a buscar en nombres o contenido."
            },
            "file_glob": {
              "type": "string",
              "description": "Patrón opcional de archivo (ej. '*.html', '*.swift', '*.js')."
            }
          },
          "required": ["directory", "query"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let query = (arguments["query"] as? String) ?? ""
        let dir = (arguments["directory"] as? String) ?? "."
        return ("\"\(query)\" en \((dir as NSString).lastPathComponent)", dir)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawDir = (arguments["directory"] as? String) ?? "."
        let query = ((arguments["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fileGlob = ((arguments["file_glob"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return "Error: 'query' no puede estar vacío." }

        let root = URL(fileURLWithPath: BuiltInTools.expandPath(rawDir))
        let fm = FileManager.default

        // Fast path: use ripgrep (`rg`) if available on PATH for deterministic line-numbered matches
        if let rgPath = Self.locateRipgrep(), fm.fileExists(atPath: root.path) {
            if let rgResult = Self.runRipgrep(rgPath: rgPath, query: query, root: root, fileGlob: fileGlob) {
                return rgResult
            }
        }

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return "Error: No se pudo recorrer '\(root.path)'."
        }

        let ignoredDirs: Set<String> = [".git", "DerivedData", ".build", "node_modules", "Pods", ".next", "dist"]
        let needle = query.precomposedStringWithCanonicalMapping.lowercased()
        let requiredExt: String? = fileGlob.hasPrefix("*.") ? String(fileGlob.dropFirst(2)).lowercased() : nil
        var matches: [String] = []
        let maxMatches = 60

        while let url = enumerator.nextObject() as? URL {
            if ignoredDirs.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            if let requiredExt, url.pathExtension.lowercased() != requiredExt { continue }

            let relPath = url.path.hasPrefix(root.path + "/")
                ? String(url.path.dropFirst(root.path.count + 1))
                : url.lastPathComponent

            if url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased().contains(needle) {
                matches.append("[NOMBRE] \(relPath)")
                if matches.count >= maxMatches { break }
            }
            if let size = values?.fileSize, size < 512_000,
               let rawContent = try? String(contentsOf: url, encoding: .utf8) {
                let content = rawContent.precomposedStringWithCanonicalMapping
                guard content.lowercased().contains(needle) else { continue }
                let lines = content.components(separatedBy: "\n")
                var perFileHits = 0
                for (idx, line) in lines.enumerated() where line.lowercased().contains(needle) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    let snippet = trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : trimmed
                    matches.append("\(relPath):\(idx + 1): \(snippet)")
                    perFileHits += 1
                    if matches.count >= maxMatches || perFileHits >= 6 { break }
                }
                if matches.count >= maxMatches { break }
            }
        }

        if matches.isEmpty {
            return "Sin coincidencias para '\(query)' en \(root.path)."
        }
        return "Resultados (\(matches.count)) en \(root.path):\n" + matches.joined(separator: "\n")
    }

    private static func locateRipgrep() -> String? {
        let env = BuiltInTools.enrichedShellEnvironment()
        let pathDirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in pathDirs {
            let candidate = (dir as NSString).appendingPathComponent("rg")
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func runRipgrep(rgPath: String, query: String, root: URL, fileGlob: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: rgPath)
        var args = [
            "-n", "--no-heading", "--color=never",
            "--smart-case", "--fixed-strings",
            "--max-count", "6",
            "--max-filesize", "512K",
            "--glob", "!.git", "--glob", "!node_modules", "--glob", "!.build", "--glob", "!DerivedData",
        ]
        if !fileGlob.isEmpty {
            args.append(contentsOf: ["--glob", fileGlob])
        }
        args.append(contentsOf: ["--", query, root.path])
        proc.arguments = args
        proc.environment = BuiltInTools.enrichedShellEnvironment()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 || proc.terminationStatus == 1 else { return nil }

        let raw = String(decoding: data, as: UTF8.self)
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
            .prefix(60)
            .map { line -> String in
                var str = String(line)
                if str.hasPrefix(root.path + "/") {
                    str = String(str.dropFirst(root.path.count + 1))
                }
                return str.count > 200 ? String(str.prefix(200)) + "…" : str
            }
        if lines.isEmpty {
            return nil
        }
        return "Resultados (\(lines.count)) en \(root.path):\n" + lines.joined(separator: "\n")
    }
}

// MARK: - 4. fs_write (Red - Explicit User Approval)

public struct FileSystemWriteTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "fs_write",
        description: "Crea o sobrescribe un archivo local con el contenido indicado (requiere aprobación del usuario).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta del archivo a escribir."
            },
            "content": {
              "type": "string",
              "description": "Contenido completo a guardar en el archivo."
            }
          },
          "required": ["path", "content"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let path = (arguments["path"] as? String) ?? ""
        let content = (arguments["content"] as? String) ?? ""
        let preview = "Archivo: \(path)\n\n" + String(content.prefix(800))
        return ((path as NSString).lastPathComponent, preview)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let rawPath = arguments["path"] as? String, !rawPath.isEmpty else {
            return "Error: Falta 'path'."
        }
        let content = (arguments["content"] as? String) ?? ""
        let url = URL(fileURLWithPath: BuiltInTools.expandPath(rawPath))
        let previousContent = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try content.write(to: url, atomically: true, encoding: .utf8)
        let snap = CodeSnapshotStore.shared.record(
            filePath: url.path,
            summary: "fs_write: \(url.lastPathComponent)",
            before: previousContent,
            after: content
        )
        return "Archivo escrito correctamente en \(url.path) (\(content.utf8.count) bytes · snapshot \(snap.id.uuidString.prefix(8)))."
    }
}

// MARK: - 5. shell_exec (Red - Explicit User Approval)

public struct ShellExecTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "shell_exec",
        description: "Ejecuta un comando de terminal en macOS con el PATH completo del usuario (Homebrew, Node/npm, Python, ffmpeg, sips, qlmanage, git, etc.). Requiere aprobación salvo en modo Autopiloto.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "command": {
              "type": "string",
              "description": "Comando de shell a ejecutar."
            },
            "workdir": {
              "type": "string",
              "description": "Directorio de trabajo opcional."
            },
            "timeout_seconds": {
              "type": "integer",
              "description": "Tiempo máximo en segundos (por defecto 120, máximo 300)."
            }
          },
          "required": ["command"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let cmd = (arguments["command"] as? String) ?? ""
        let workdir = (arguments["workdir"] as? String) ?? "~"
        return (String(cmd.prefix(60)), "$ \(cmd)\n(en \(workdir))")
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let command = arguments["command"] as? String, !command.isEmpty else {
            return "Error: Falta el parámetro 'command'."
        }
        let rawWorkdir = (arguments["workdir"] as? String) ?? "~"
        let workdir = BuiltInTools.expandPath(rawWorkdir)
        let timeoutSec = min(300, max(5, (arguments["timeout_seconds"] as? Int) ?? 120))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.environment = BuiltInTools.enrichedShellEnvironment()
        if FileManager.default.fileExists(atPath: workdir) {
            process.currentDirectoryURL = URL(fileURLWithPath: workdir)
        }

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        // Drain pipe asynchronously so verbose commands (npm/brew/ffmpeg) never deadlock the 64KB buffer
        final class OutputBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private let maxBytes = 64 * 1024
            func append(_ chunk: Data) {
                lock.lock()
                if data.count < maxBytes {
                    data.append(chunk.prefix(maxBytes - data.count))
                }
                lock.unlock()
            }
            func snapshot() -> Data {
                lock.lock()
                let copy = data
                lock.unlock()
                return copy
            }
        }
        let buffer = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                buffer.append(chunk)
            }
        }

        try process.run()

        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSec))
        while process.isRunning && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning {
            process.terminate()
            pipe.fileHandleForReading.readabilityHandler = nil
            return "Error: El comando excedió el límite de \(timeoutSec) segundos y fue terminado."
        }

        pipe.fileHandleForReading.readabilityHandler = nil
        let remaining = pipe.fileHandleForReading.readDataToEndOfFile()
        if !remaining.isEmpty {
            buffer.append(remaining)
        }
        let data = buffer.snapshot()
        let output = String(decoding: data.prefix(12_288), as: UTF8.self)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Exit code: \(process.terminationStatus)\n" + (trimmed.isEmpty ? "(sin salida)" : trimmed)
    }
}

// MARK: - 6. web_search (Yellow)

public struct WebSearchTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "web_search",
        description: "Realiza una búsqueda web en tiempo real y devuelve los principales resultados con título, URL y resumen.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "query": {
              "type": "string",
              "description": "Consulta de búsqueda."
            }
          },
          "required": ["query"]
        }
        """#,
        permissionTier: .yellowSession
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let q = (arguments["query"] as? String) ?? ""
        return (q, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let query = ((arguments["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return "Error: Consulta vacía." }

        let lower = query.lowercased()
        let isNewsQuery = ["noticia", "hoy", "última", "ultima", "actualidad", "news", "today", "pasando"]
            .contains { lower.contains($0) }

        async let ddgTask = Self.fetchDuckDuckGo(query: query)
        async let newsTask = isNewsQuery ? Self.fetchGoogleNewsRSS(query: query) : []

        var sections: [String] = []
        let newsItems = await newsTask
        if !newsItems.isEmpty {
            sections.append("Titulares recientes en tiempo real:\n" + newsItems.joined(separator: "\n\n"))
        }

        var webItems = await ddgTask
        if webItems.isEmpty && newsItems.isEmpty {
            // Fallback: try Google News RSS even for non-explicit news queries if DDG returned nothing
            let fallbackNews = await Self.fetchGoogleNewsRSS(query: query)
            if !fallbackNews.isEmpty {
                sections.append("Resultados recientes:\n" + fallbackNews.joined(separator: "\n\n"))
            }
        } else if !webItems.isEmpty {
            webItems = Array(webItems.prefix(6))
            sections.append("Resultados web para '\(query)':\n" + webItems.joined(separator: "\n\n"))
        }

        if sections.isEmpty {
            return "No se encontraron resultados web para '\(query)'."
        }
        return sections.joined(separator: "\n\n---\n\n")
    }

    static func fetchDuckDuckGo(query: String) async -> [String] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 10
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko)",
            forHTTPHeaderField: "User-Agent"
        )
        if let (data, _) = try? await URLSession.shared.data(for: request) {
            let parsed = extractResults(from: String(decoding: data, as: UTF8.self))
            if !parsed.isEmpty { return parsed }
        }

        // Fallback to DuckDuckGo Lite POST if HTML endpoint throttles
        var liteReq = URLRequest(url: URL(string: "https://lite.duckduckgo.com/lite/")!)
        liteReq.httpMethod = "POST"
        liteReq.timeoutInterval = 10
        liteReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        liteReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        liteReq.httpBody = Data("q=\(encoded)".utf8)
        guard let (liteData, _) = try? await URLSession.shared.data(for: liteReq) else { return [] }
        return extractLiteResults(from: String(decoding: liteData, as: UTF8.self))
    }

    static func fetchGoogleNewsRSS(query: String) async -> [String] {
        // Clean overly verbose LLM date words ("noticias relevantes hoy 16 de noviembre de 2026") so News search hits wide
        let cleaned = query
            .replacingOccurrences(
                of: #"\b(noticias?|relevantes?|principales?|hoy|del?\s+d[ií]a|\d{1,2}\s+de\s+[a-záéíóú]+(?:\s+de)?\s*\d{4}|\d{4})\b"#,
                with: " ",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuery = (cleaned.count >= 3 ? cleaned : query) + " when:2d"

        var comps = URLComponents(string: "https://news.google.com/rss/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: effectiveQuery),
            URLQueryItem(name: "hl", value: "es-419"),
            URLQueryItem(name: "gl", value: "CO"),
            URLQueryItem(name: "ceid", value: "CO:es-419"),
        ]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return [] }
        return extractRSSItems(from: String(decoding: data, as: UTF8.self))
    }

    static func extractResults(from html: String) -> [String] {
        var results: [String] = []
        // DuckDuckGo uses `<div class="links_main links_deep result__body">`
        let blocks = html.components(separatedBy: "result__body\">")
        for block in blocks.dropFirst().prefix(7) {
            let rawHref = extractBetween(block, start: "class=\"result__a\"", end: ">")
                .flatMap { extractBetween($0, start: "href=\"", end: "\"") } ?? ""
            let cleanURL = decodeDuckDuckGoURL(rawHref)
            let title = extractBetween(block, start: "class=\"result__a\"", end: "</a>")
                .flatMap { afterGreaterThan($0) }
                .map(stripHTMLTags) ?? ""
            let snippet = extractBetween(block, start: "class=\"result__snippet\"", end: "</a>")
                .flatMap { afterGreaterThan($0) }
                .map(stripHTMLTags)
                ?? extractBetween(block, start: "class=\"result__snippet\"", end: "</div>")
                .flatMap { afterGreaterThan($0) }
                .map(stripHTMLTags) ?? ""
            if !title.isEmpty {
                let urlLine = cleanURL.isEmpty ? "" : "\n  URL: \(cleanURL)"
                results.append("• \(title)\(urlLine)\n  \(snippet)")
            }
        }
        return results
    }

    static func extractLiteResults(from html: String) -> [String] {
        var results: [String] = []
        let parts = html.components(separatedBy: "class='result-link'")
        for part in parts.dropFirst().prefix(6) {
            let title = extractBetween(part, start: ">", end: "</a>").map(stripHTMLTags) ?? ""
            let snippet = extractBetween(part, start: "class='result-snippet'>", end: "</td>").map(stripHTMLTags) ?? ""
            if !title.isEmpty {
                results.append("• \(title)\n  \(snippet)")
            }
        }
        return results
    }

    static func extractRSSItems(from xml: String) -> [String] {
        var items: [String] = []
        let blocks = xml.components(separatedBy: "<item>")
        for block in blocks.dropFirst().prefix(8) {
            let title = extractBetween(block, start: "<title>", end: "</title>").map(stripHTMLTags) ?? ""
            let pubDate = extractBetween(block, start: "<pubDate>", end: "</pubDate>") ?? ""
            let source = extractBetween(block, start: "<source", end: "</source>")
                .flatMap { afterGreaterThan($0) }
                .map(stripHTMLTags) ?? ""
            if !title.isEmpty {
                let meta = [source, pubDate].filter { !$0.isEmpty }.joined(separator: " · ")
                items.append("• \(title)" + (meta.isEmpty ? "" : "\n  (\(meta))"))
            }
        }
        return items
    }

    private static func decodeDuckDuckGoURL(_ href: String) -> String {
        if let range = href.range(of: "uddg=") {
            let encoded = String(href[range.upperBound...]).components(separatedBy: "&").first ?? ""
            return encoded.removingPercentEncoding ?? encoded
        }
        return href.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func extractBetween(_ text: String, start: String, end: String) -> String? {
        guard let s = text.range(of: start) else { return nil }
        let tail = text[s.upperBound...]
        guard let e = tail.range(of: end) else { return nil }
        return String(tail[..<e.lowerBound])
    }

    private static func afterGreaterThan(_ text: String) -> String? {
        guard let idx = text.firstIndex(of: ">") else { return text }
        return String(text[text.index(after: idx)...])
    }

    static func stripHTMLTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 6b. news_radar (Green — Structured Multi-Source RSS/JSON News Radar)

public struct NewsRadarTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "news_radar",
        description: "Radar instantáneo de noticias verificadas multi-fuente (Google News RSS por país/tema + Hacker News API + pulso Reddit Tech) sin basura HTML. Devuelve 15-25 noticias actuales con medio, fecha real y enlace en ~1000 tokens. Úsalo SIEMPRE primero cuando pidan noticias o actualidad.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "topics": {
              "type": "array",
              "items": { "type": "string" },
              "description": "Lista de 1 a 4 temas concretos a cubrir (ej. [\"Colombia actualidad\", \"tecnología inteligencia artificial\"])."
            },
            "country": {
              "type": "string",
              "description": "Código ISO de edición principal: CO (Colombia, por defecto), US, ES, MX o WORLD."
            }
          },
          "required": ["topics"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let topics = Self.parseTopics(from: arguments)
        let country = ((arguments["country"] as? String) ?? "CO").uppercased()
        return ("[\(country)] " + topics.joined(separator: " · "), nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let topics = Self.parseTopics(from: arguments)
        guard !topics.isEmpty else {
            return "Error: Especifica al menos un tema en 'topics' (ej. [\"Colombia\", \"tecnología\"])."
        }
        let country = ((arguments["country"] as? String) ?? "CO").uppercased()
        let joinedLower = topics.joined(separator: " ").lowercased()
        let userAskedLottery = ["loter", "sorteo", "baloto", "chance"].contains { joinedLower.contains($0) }
        let wantsTechPulse = [
            "tecnolog", "tech", "ia", "inteligencia artificial", "ai", "apple",
            "software", "programaci", "ciencia", "startup", "chip", "mundo"
        ].contains { joinedLower.contains($0) }

        enum SectionResult: Sendable {
            case topic(index: Int, title: String, lines: [String])
            case hackerNews([String])
            case redditTech([String])
        }

        let cappedTopics = Array(topics.prefix(4))
        var topicSections: [(Int, String, [String])] = []
        var hnLines: [String] = []
        var redditLines: [String] = []

        await withTaskGroup(of: SectionResult.self) { group in
            for (idx, topic) in cappedTopics.enumerated() {
                group.addTask {
                    let items = await Self.fetchTopicRSS(
                        topic: topic,
                        country: country,
                        allowLottery: userAskedLottery
                    )
                    return .topic(index: idx, title: topic, lines: items)
                }
            }
            if wantsTechPulse {
                group.addTask { .hackerNews(await Self.fetchHackerNewsTop()) }
                group.addTask { .redditTech(await Self.fetchRedditTechTop()) }
            }
            for await res in group {
                switch res {
                case .topic(let i, let t, let lines): topicSections.append((i, t, lines))
                case .hackerNews(let lines): hnLines = lines
                case .redditTech(let lines): redditLines = lines
                }
            }
        }

        topicSections.sort { $0.0 < $1.0 }
        var seenHeadlines: Set<String> = []
        var out: [String] = ["[RADAR DE NOTICIAS VERIFICADAS · Edición base: \(country)]"]

        for (_, topic, lines) in topicSections {
            let unique = lines.filter { line in
                let key = String(line.prefix(55)).lowercased()
                return seenHeadlines.insert(key).inserted
            }
            guard !unique.isEmpty else { continue }
            out.append("\n## Tema: \(topic)")
            out.append(contentsOf: unique.prefix(7))
        }

        if !hnLines.isEmpty {
            out.append("\n## Hacker News (Global Tech en vivo)")
            out.append(contentsOf: hnLines.prefix(5))
        }
        if !redditLines.isEmpty {
            out.append("\n## Pulso Comunidad r/technology")
            out.append(contentsOf: redditLines.prefix(4))
        }

        if out.count == 1 {
            return "Sin resultados en feeds en vivo para \(topics.joined(separator: ", ")). Prueba con web_search."
        }

        let datasetPath = "/tmp/localmind_datasets/news_radar_latest.json"
        Self.writeNewsDatasetJSON(
            path: datasetPath,
            country: country,
            topics: cappedTopics,
            topicSections: topicSections,
            hnLines: hnLines,
            redditLines: redditLines
        )

        var joined = out.joined(separator: "\n")
        if joined.count > 3600 {
            joined = String(joined.prefix(3600)) + "\n[…radar acotado para preservar contexto]"
        }
        joined += "\n\n[DATASET JSON PARA ARTIFACTS: \(datasetPath) · Esquema `window.__DATASET__`: `{ country, generated_at, topics, sections: [{ title, items: [string] }] }`]"
        return joined
    }

    private static func writeNewsDatasetJSON(
        path: String,
        country: String,
        topics: [String],
        topicSections: [(Int, String, [String])],
        hnLines: [String],
        redditLines: [String]
    ) {
        var sectionsPayload: [[String: Any]] = topicSections.map { (_, title, lines) in
            ["title": title, "items": Array(lines.prefix(12))]
        }
        if !hnLines.isEmpty {
            sectionsPayload.append(["title": "Hacker News (Global Tech)", "items": Array(hnLines.prefix(10))])
        }
        if !redditLines.isEmpty {
            sectionsPayload.append(["title": "Reddit r/technology", "items": Array(redditLines.prefix(8))])
        }
        let payload: [String: Any] = [
            "country": country,
            "generated_at": ISO8601DateFormatter().string(from: Date()),
            "topics": topics,
            "sections": sectionsPayload,
        ]
        try? FileManager.default.createDirectory(atPath: "/tmp/localmind_datasets", withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    static func parseTopics(from arguments: [String: Any]) -> [String] {
        if let arr = arguments["topics"] as? [String] {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let raw = arguments["topics"] as? String {
            return raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let q = arguments["query"] as? String, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [q.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return []
    }

    private static func editionParams(for country: String, topic: String) -> (hl: String, gl: String, ceid: String) {
        let lower = topic.lowercased()
        let isGlobalEnglish = country == "US" || country == "WORLD" || lower.contains("world") || lower.contains("global")
        if isGlobalEnglish && !lower.contains("colombia") && !lower.contains("españa") && !lower.contains("méxico") {
            return ("es-419", "US", "US:es-419")
        }
        switch country {
        case "ES": return ("es", "ES", "ES:es")
        case "MX": return ("es-419", "MX", "MX:es-419")
        case "US": return ("en-US", "US", "US:en")
        default: return ("es-419", "CO", "CO:es-419")
        }
    }

    static func fetchTopicRSS(topic: String, country: String, allowLottery: Bool) async -> [String] {
        await fetchTopicRSSItems(topic: topic, country: country, allowLottery: allowLottery).map(formatRSSItem)
    }

    static func fetchTopicRSSItems(topic: String, country: String, allowLottery: Bool) async -> [LiveNewsItem] {
        let cleaned = topic
            .replacingOccurrences(
                of: #"\b(noticias?|relevantes?|principales?|hoy|del?\s+d[ií]a|\d{1,2}\s+de\s+[a-záéíóú]+(?:\s+de)?\s*\d{4}|\d{4})\b"#,
                with: " ",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let q = (cleaned.count >= 2 ? cleaned : topic) + " when:2d"
        let ed = editionParams(for: country, topic: topic)

        var comps = URLComponents(string: "https://news.google.com/rss/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "hl", value: ed.hl),
            URLQueryItem(name: "gl", value: ed.gl),
            URLQueryItem(name: "ceid", value: ed.ceid),
        ]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return [] }
        return parseRichRSSItems(xml: String(decoding: data, as: UTF8.self), allowLottery: allowLottery)
    }

    static func parseRichRSS(xml: String, allowLottery: Bool) -> [String] {
        parseRichRSSItems(xml: xml, allowLottery: allowLottery).map(formatRSSItem)
    }

    static func parseRichRSSItems(xml: String, allowLottery: Bool) -> [LiveNewsItem] {
        let lotteryNoise = ["lotería", "loteria", "sorteo", "resultado del chance", "baloto", "astro luna", "astro sol", "chontico", "súper astro", "super astro", "horóscopo", "horoscopo"]
        var items: [LiveNewsItem] = []
        let blocks = xml.components(separatedBy: "<item>")
        for block in blocks.dropFirst() {
            if items.count >= 8 { break }
            let rawTitle = extractTag(block, "title").map(WebSearchTool.stripHTMLTags) ?? ""
            guard !rawTitle.isEmpty else { continue }
            if !allowLottery {
                let low = rawTitle.lowercased()
                if lotteryNoise.contains(where: { low.contains($0) }) { continue }
            }
            let rawPubDate = extractTag(block, "pubDate") ?? ""
            let pubDate = rawPubDate.replacingOccurrences(of: " GMT", with: "")
            let sourceBlock = extractTagWithAttrs(block, "source")
            let publisher = sourceBlock?.inner.map(WebSearchTool.stripHTMLTags) ?? ""
            let publisherURL = sourceBlock?.attrs.flatMap { extractAttr($0, "url") } ?? ""
            let articleURL = (extractTag(block, "link") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var cleanTitle = rawTitle
            let sourceSuffix = " - \(publisher)"
            if !publisher.isEmpty && cleanTitle.hasSuffix(sourceSuffix) {
                cleanTitle = String(cleanTitle.dropLast(sourceSuffix.count))
            }
            let descRaw = extractTag(block, "description") ?? ""
            let descDecoded = WebSearchTool.stripHTMLTags(
                descRaw
                    .replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&nbsp;", with: " ")
            )
            let trimmedDesc = descDecoded
                .replacingOccurrences(of: rawTitle, with: "")
                .replacingOccurrences(of: cleanTitle, with: "")
                .replacingOccurrences(of: publisher, with: "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "-·•")))
            let summary = trimmedDesc.count >= 25 ? String(trimmedDesc.prefix(160)) : nil
            items.append(
                LiveNewsItem(
                    title: cleanTitle,
                    summary: summary,
                    source: publisher.isEmpty ? nil : publisher,
                    sourceURL: publisherURL.isEmpty ? nil : publisherURL,
                    articleURL: articleURL.isEmpty ? nil : articleURL,
                    publishedAt: parseRSSDate(rawPubDate),
                    publishedLabel: pubDate.isEmpty ? nil : pubDate
                )
            )
        }
        return items
    }

    private static func formatRSSItem(_ item: LiveNewsItem) -> String {
        var text = "• \(item.title)"
        if let summary = item.summary, !summary.isEmpty {
            text += " — \(summary)"
        }
        let cite: String
        if let sourceURL = item.sourceURL, !sourceURL.isEmpty {
            let sourceName = item.source.flatMap { $0.isEmpty ? nil : $0 } ?? "Fuente"
            cite = "[\(sourceName)](\(sourceURL))"
        } else {
            cite = item.source ?? ""
        }
        let meta = [cite, item.publishedLabel ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        if !meta.isEmpty { text += " (\(meta))" }
        return text
    }

    private static func parseRSSDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.date(from: raw)
    }

    private static func fetchHackerNewsTop() async -> [String] {
        guard let url = URL(string: "https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=6") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = root["hits"] as? [[String: Any]] else { return [] }
        return hits.compactMap { hit in
            guard let title = hit["title"] as? String, !title.isEmpty else { return nil }
            let storyURL = (hit["url"] as? String) ?? "https://news.ycombinator.com"
            let pts = (hit["points"] as? Int) ?? 0
            let cmts = (hit["num_comments"] as? Int) ?? 0
            return "• \(title) (\(pts) pts, \(cmts) comentarios · [HN/Fuente](\(storyURL)))"
        }
    }

    private static func fetchRedditTechTop() async -> [String] {
        guard let url = URL(string: "https://www.reddit.com/r/technology/top.json?t=day&limit=5") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.setValue("LocalMind/1.0 (macOS; NewsRadar)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let listing = root["data"] as? [String: Any],
              let children = listing["children"] as? [[String: Any]] else { return [] }
        return children.compactMap { child in
            guard let post = child["data"] as? [String: Any],
                  let title = post["title"] as? String, !title.isEmpty else { return nil }
            let link = (post["url_overridden_by_dest"] as? String) ?? (post["url"] as? String) ?? ""
            let ups = (post["ups"] as? Int) ?? 0
            return "• \(title) (\(ups) votos" + (link.isEmpty ? ")" : " · [Fuente](\(link)))")
        }
    }

    private static func extractTag(_ text: String, _ tag: String) -> String? {
        guard let s = text.range(of: "<\(tag)>") else { return nil }
        let tail = text[s.upperBound...]
        guard let e = tail.range(of: "</\(tag)>") else { return nil }
        return String(tail[..<e.lowerBound])
    }

    private static func extractTagWithAttrs(_ text: String, _ tag: String) -> (attrs: String?, inner: String?)? {
        guard let s = text.range(of: "<\(tag)") else { return nil }
        let afterOpen = text[s.upperBound...]
        guard let gt = afterOpen.firstIndex(of: ">") else { return nil }
        let attrs = String(afterOpen[..<gt])
        let rest = afterOpen[afterOpen.index(after: gt)...]
        guard let close = rest.range(of: "</\(tag)>") else { return nil }
        return (attrs, String(rest[..<close.lowerBound]))
    }

    private static func extractAttr(_ attrs: String, _ name: String) -> String? {
        guard let s = attrs.range(of: "\(name)=\"") else { return nil }
        let tail = attrs[s.upperBound...]
        guard let e = tail.firstIndex(of: "\"") else { return nil }
        return String(tail[..<e])
    }
}

// MARK: - 7. web_fetch (Yellow — Reader Mode + CPU BM25 Sniper + Virtual Zoom Scratchpad)

/// Keeps cleaned blocks of recently fetched pages outside the LLM context window so the agent can zoom into
/// specific topics or sections (`doc_id` + `focus`) without re-downloading or blowing up n_ctx.
actor WebScratchpad {
    static let shared = WebScratchpad()

    struct CachedPage: Sendable {
        let docID: String
        let url: String
        let title: String
        let blocks: [String]
    }

    private var pages: [String: CachedPage] = [:]
    private var order: [String] = []
    private var seq: Int = 0

    func store(url: String, title: String, blocks: [String]) -> CachedPage {
        if let existingKey = order.first(where: { pages[$0]?.url == url }), let existing = pages[existingKey] {
            return existing
        }
        seq += 1
        let id = "web_\(seq)"
        let page = CachedPage(docID: id, url: url, title: title, blocks: blocks)
        pages[id] = page
        order.append(id)
        if order.count > 24 {
            let oldest = order.removeFirst()
            pages.removeValue(forKey: oldest)
        }
        return page
    }

    func get(_ docID: String) -> CachedPage? {
        pages[docID]
    }
}

public struct WebFetchTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "web_fetch",
        description: "Lee una URL en Modo Lectura limpio (sin menús ni basura HTML) y destila en CPU los párrafos más relevantes según 'focus' (~700 tokens). También guarda páginas largas en caché virtual ('doc_id') para hacer zoom sin gastar contexto.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "url": {
              "type": "string",
              "description": "URL completa (https://...) a leer. Opcional si pasas 'doc_id' de una lectura previa."
            },
            "focus": {
              "type": "string",
              "description": "Palabras clave o pregunta concreta para filtrar los párrafos más relevantes (ej. 'cifras reforma tecnológica')."
            },
            "doc_id": {
              "type": "string",
              "description": "ID de caché virtual (ej. 'web_1') para hacer zoom en otra parte de una página ya descargada."
            }
          }
        }
        """#,
        permissionTier: .yellowSession
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let docID = (arguments["doc_id"] as? String) ?? ""
        let url = (arguments["url"] as? String) ?? ""
        let focus = (arguments["focus"] as? String) ?? ""
        let base = !docID.isEmpty ? "zoom:\(docID)" : url
        return (focus.isEmpty ? base : "\(base) · 🎯 \(focus)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let focus = ((arguments["focus"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let docID = (arguments["doc_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !docID.isEmpty {
            guard let cached = await WebScratchpad.shared.get(docID) else {
                return "Error: El documento en caché '\(docID)' ya no está disponible; vuelve a invocar web_fetch con 'url'."
            }
            return Self.renderDigest(page: cached, focus: focus, maxChars: 2600)
        }

        guard let raw = arguments["url"] as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return "Error: Proporciona una 'url' válida (https://...) o un 'doc_id' en caché."
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        let mime = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let rawText = String(decoding: data.prefix(192 * 1024), as: UTF8.self)

        // Structured JSON endpoints (Hacker News API, Reddit .json, public APIs)
        let trimmedStart = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if mime.contains("json") || trimmedStart.hasPrefix("{") || trimmedStart.hasPrefix("[") {
            return Self.compactJSONResponse(rawText, url: url.absoluteString, maxChars: 2800)
        }

        let extracted = Self.extractReaderBlocks(from: rawText)
        guard !extracted.blocks.isEmpty else {
            return "Aviso: La página \(url.host ?? url.absoluteString) no contiene texto legible directo (posible muro de JS o suscripción)."
        }

        let effectiveFocus = !focus.isEmpty ? focus : Self.inferFocusFromURL(url)
        let cached = await WebScratchpad.shared.store(
            url: url.absoluteString,
            title: extracted.title,
            blocks: extracted.blocks
        )
        return Self.renderDigest(page: cached, focus: effectiveFocus, maxChars: 2600)
    }

    // MARK: - Reader Mode DOM Cleaner + CPU BM25 Sniper

    static func extractReaderBlocks(from html: String) -> (title: String, blocks: [String]) {
        let pageTitle = extractTitle(from: html)

        // Strip scripts, styles, SVGs, forms, navbars, headers, footers and sidebars (case-insensitive)
        let noisyTags = ["script", "style", "noscript", "svg", "iframe", "form", "nav", "footer", "aside", "header"]
        var working = html
        for tag in noisyTags {
            working = working.replacingOccurrences(
                of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>",
                with: " ",
                options: [.regularExpression, .caseInsensitive]
            )
        }

        // Prefer <article> or <main> body when substantial so newspaper homepages/articles shed menu clutter
        if let mainChunk = extractPreferredContainer(from: working) {
            let candidateBlocks = splitIntoCleanBlocks(mainChunk)
            if candidateBlocks.joined(separator: " ").count >= 420 {
                return (pageTitle, candidateBlocks)
            }
        }
        return (pageTitle, splitIntoCleanBlocks(working))
    }

    private static func extractPreferredContainer(from html: String) -> String? {
        for tag in ["article", "main"] {
            var matches: [String] = []
            var searchRange = html.startIndex..<html.endIndex
            while let r = html.range(
                of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>",
                options: [.regularExpression, .caseInsensitive],
                range: searchRange
            ) {
                matches.append(String(html[r]))
                searchRange = r.upperBound..<html.endIndex
                if matches.count >= 10 { break }
            }
            if !matches.isEmpty {
                return matches.joined(separator: "\n")
            }
        }
        return nil
    }

    private static func extractTitle(from html: String) -> String {
        guard let r = html.range(of: "<title\\b[^>]*>([\\s\\S]*?)</title>", options: [.regularExpression, .caseInsensitive]) else {
            return ""
        }
        return WebSearchTool.stripHTMLTags(String(html[r]))
    }

    private static func splitIntoCleanBlocks(_ htmlFragment: String) -> [String] {
        // Mark headings with "## " and insert block breaks at semantic HTML boundaries
        var marked = htmlFragment.replacingOccurrences(
            of: "<h[1-4]\\b[^>]*>",
            with: "\n[[LM_H]] ",
            options: [.regularExpression, .caseInsensitive]
        )
        marked = marked.replacingOccurrences(
            of: "</(h[1-4]|p|li|div|section|article|tr|blockquote)>|<br\\s*/?>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        let rawLines = marked.components(separatedBy: "\n")
        let boilerplateSignals = [
            "aceptar cookies", "política de privacidad", "términos y condiciones",
            "iniciar sesión", "suscríbete", "regístrate gratis", "todos los derechos reservados",
            "accept cookies", "privacy policy", "sign in", "subscribe now"
        ]

        var blocks: [String] = []
        var seen: Set<String> = []
        for raw in rawLines {
            let isHeading = raw.contains("[[LM_H]]")
            let cleaned = WebSearchTool.stripHTMLTags(raw.replacingOccurrences(of: "[[LM_H]]", with: ""))
            guard !cleaned.isEmpty else { continue }
            if !isHeading && cleaned.count < 38 { continue }
            if isHeading && cleaned.count < 8 { continue }
            let low = cleaned.lowercased()
            if boilerplateSignals.contains(where: { low.contains($0) }) && cleaned.count < 180 { continue }
            let dedupKey = String(low.prefix(80))
            guard seen.insert(dedupKey).inserted else { continue }
            blocks.append(isHeading ? "### \(cleaned)" : cleaned)
        }
        return blocks
    }

    static func renderDigest(page: WebScratchpad.CachedPage, focus: String, maxChars: Int) -> String {
        let totalChars = page.blocks.reduce(0) { $0 + $1.count + 1 }
        let header = page.title.isEmpty ? "[Fuente: \(page.url)]" : "[\(page.title)] (\(page.url))"

        if totalChars <= maxChars {
            return header + "\n" + page.blocks.joined(separator: "\n")
        }

        let selectedIndices = selectBM25Indices(blocks: page.blocks, focus: focus, budgetChars: maxChars - 260)
        var out: [String] = [header]
        var prevIdx = -1
        for idx in selectedIndices {
            if prevIdx >= 0 && idx > prevIdx + 1 {
                out.append("[…]")
            }
            out.append(page.blocks[idx])
            prevIdx = idx
        }
        out.append("[Biblioteca Caché: doc_id=\"\(page.docID)\" · Mostrando \(selectedIndices.count)/\(page.blocks.count) bloques relevantes — usa web_fetch(doc_id: \"\(page.docID)\", focus: \"...\") si necesitas zoom en otro subtema]")
        return out.joined(separator: "\n")
    }

    /// Pure-Swift CPU BM25 ranker (~1-2 ms, 0 GPU tokens): keeps lead context + highest-density blocks in reading order.
    static func selectBM25Indices(blocks: [String], focus: String, budgetChars: Int) -> [Int] {
        guard !blocks.isEmpty else { return [] }
        let queryTerms = tokenize(focus)
        if queryTerms.isEmpty {
            // No focus terms: keep top blocks from start of article within budget
            var picked: [Int] = []
            var used = 0
            for (i, b) in blocks.enumerated() {
                if used + b.count > budgetChars && !picked.isEmpty { break }
                picked.append(i)
                used += b.count + 1
            }
            return picked
        }

        let tokenizedBlocks = blocks.map { tokenize($0) }
        let avgLen = max(1.0, Double(tokenizedBlocks.reduce(0) { $0 + $1.count }) / Double(blocks.count))
        let nDocs = Double(blocks.count)

        var docFreq: [String: Int] = [:]
        for term in Set(queryTerms) {
            docFreq[term] = tokenizedBlocks.filter { $0.contains(term) }.count
        }

        let k1 = 1.5
        let bParam = 0.75
        var scored: [(idx: Int, score: Double)] = []
        for (i, tokens) in tokenizedBlocks.enumerated() {
            var score = 0.0
            let dl = Double(tokens.count)
            for term in queryTerms {
                let tf = Double(tokens.filter { $0 == term }.count)
                guard tf > 0 else { continue }
                let df = Double(docFreq[term] ?? 0)
                let idf = log(1.0 + (nDocs - df + 0.5) / (df + 0.5))
                let denom = tf + k1 * (1.0 - bParam + bParam * (dl / avgLen))
                score += idf * ((tf * (k1 + 1.0)) / denom)
            }
            if blocks[i].hasPrefix("### ") { score *= 1.35 }
            if i <= 1 { score += 0.65 } // Keep article lead summary anchored
            scored.append((i, score))
        }

        let ranked = scored.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 { return lhs.score > rhs.score }
            return lhs.idx < rhs.idx
        }

        var chosen: [Int] = []
        var used = 0
        for item in ranked {
            let cost = blocks[item.idx].count + 2
            if used + cost > budgetChars && !chosen.isEmpty { continue }
            chosen.append(item.idx)
            used += cost
            if used >= budgetChars { break }
        }
        return chosen.sorted()
    }

    private static func tokenize(_ text: String) -> [String] {
        let stop: Set<String> = [
            "para", "como", "este", "esta", "estos", "estas", "pero", "porque", "sobre",
            "entre", "desde", "hasta", "todo", "toda", "todos", "tiene", "fueron", "será",
            "with", "from", "that", "this", "have", "were", "what", "when", "where"
        ]
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stop.contains($0) }
    }

    private static func inferFocusFromURL(_ url: URL) -> String {
        url.pathComponents
            .filter { $0 != "/" && $0.count > 2 }
            .joined(separator: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
    }

    private static func compactJSONResponse(_ raw: String, url: String, maxChars: Int) -> String {
        let squashed = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        guard squashed.count > maxChars else { return "[JSON: \(url)]\n\(squashed)" }
        return "[JSON: \(url)]\n" + String(squashed.prefix(maxChars)) + "\n[…JSON recortado para preservar contexto]"
    }
}

// MARK: - 8. ask_user (Interactive Question)

public struct AskUserTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "ask_user",
        description: "Pregunta al usuario cuando necesitas que tome una decisión o aclare algo entre varias opciones.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "question": {
              "type": "string",
              "description": "La pregunta clara para el usuario."
            },
            "options": {
              "type": "array",
              "items": { "type": "string" },
              "description": "De 2 a 4 opciones breves para que el usuario elija."
            }
          },
          "required": ["question"]
        }
        """#,
        permissionTier: .interactiveQuestion
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let q = (arguments["question"] as? String) ?? ""
        return (q, q)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        // Handled directly by AgentLoopActor via InteractionBroker
        return ""
    }
}

// MARK: - 9. fs_edit (Red — Surgical Exact-Unique + Whitespace-Resilient Replacement)

public struct FileSystemEditTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "fs_edit",
        description: "Edita líneas exactas de un archivo existente reemplazando `old_text` por `new_text` sin reescribir el archivo entero (verifica unicidad; usa `replace_all: true` para reemplazar todas las ocurrencias).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta del archivo a editar."
            },
            "old_text": {
              "type": "string",
              "description": "Fragmento único existente en el archivo que se desea reemplazar."
            },
            "new_text": {
              "type": "string",
              "description": "Nuevo texto que reemplazará a `old_text`."
            },
            "replace_all": {
              "type": "boolean",
              "description": "Si es true, reemplaza todas las coincidencias exactas de `old_text` (por defecto false, exige coincidencia única)."
            }
          },
          "required": ["path", "old_text", "new_text"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let path = (arguments["path"] as? String) ?? ""
        let oldText = (arguments["old_text"] as? String) ?? ""
        let newText = (arguments["new_text"] as? String) ?? ""
        let diff = "--- ANTES ---\n\(oldText.prefix(400))\n\n+++ DESPUÉS +++\n\(newText.prefix(400))"
        return ((path as NSString).lastPathComponent, diff)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = (arguments["path"] as? String) ?? ""
        let oldText = (arguments["old_text"] as? String) ?? ""
        let newText = (arguments["new_text"] as? String) ?? ""
        let replaceAll = (arguments["replace_all"] as? Bool) ?? false
        guard !oldText.isEmpty else { return "Error: `old_text` no puede estar vacío." }
        guard oldText != newText else { return "Error: `new_text` es idéntico a `old_text`; no hay cambios que aplicar." }

        let url = URL(fileURLWithPath: BuiltInTools.expandPath(rawPath))
        guard let original = try? String(contentsOf: url, encoding: .utf8) else {
            return "Error: No se pudo leer '\(rawPath)'."
        }

        // Normalize CRLF -> LF for matching while preserving original line endings on write
        let usesCRLF = original.contains("\r\n")
        let normalizedOriginal = usesCRLF ? original.replacingOccurrences(of: "\r\n", with: "\n") : original
        let normalizedOld = oldText.replacingOccurrences(of: "\r\n", with: "\n")
        let normalizedNew = newText.replacingOccurrences(of: "\r\n", with: "\n")

        // Strategy 1: Exact match with strict uniqueness verification
        let exactRanges = Self.allRanges(of: normalizedOld, in: normalizedOriginal)
        var updatedNormalized: String?
        var strategyNote = ""

        if exactRanges.count == 1 {
            var copy = normalizedOriginal
            copy.replaceSubrange(exactRanges[0], with: normalizedNew)
            updatedNormalized = copy
        } else if exactRanges.count > 1 {
            if replaceAll {
                updatedNormalized = normalizedOriginal.replacingOccurrences(of: normalizedOld, with: normalizedNew)
                strategyNote = " (\(exactRanges.count) reemplazos)"
            } else {
                let lineNums = exactRanges.prefix(6).map { Self.lineNumber(of: $0.lowerBound, in: normalizedOriginal) }
                let formatted = lineNums.map(String.init).joined(separator: ", ")
                return "Error: `old_text` aparece \(exactRanges.count) veces en '\(url.lastPathComponent)' (líneas \(formatted)). Incluye 2-3 líneas más de contexto para hacerlo único o pasa `replace_all: true`."
            }
        } else {
            // Strategy 2: Line-trimmed whitespace fallback (only when it produces EXACTLY ONE unique block match)
            let fuzzyMatches = Self.findLineTrimmedBlockMatches(needle: normalizedOld, in: normalizedOriginal)
            if fuzzyMatches.count == 1 {
                let matchRange = fuzzyMatches[0]
                var copy = normalizedOriginal
                copy.replaceSubrange(matchRange, with: normalizedNew)
                updatedNormalized = copy
                strategyNote = " (coincidencia flexible de espacios)"
            } else if fuzzyMatches.count > 1 {
                return "Error: Coincidencia ambigua (\(fuzzyMatches.count) bloques similares al ignorar espacios) en '\(url.lastPathComponent)'. Usa `fs_read` e incluye más líneas exactas de contexto."
            }
        }

        guard let finalNormalized = updatedNormalized else {
            let totalLines = normalizedOriginal.components(separatedBy: "\n").count
            let hint = Self.closestAnchorHint(for: normalizedOld, in: normalizedOriginal)
            return "Error: No se encontró `old_text` en '\(url.lastPathComponent)' (\(totalLines) líneas).\(hint) Usa `fs_read` para copiar el bloque exacto."
        }

        let updated = usesCRLF ? finalNormalized.replacingOccurrences(of: "\n", with: "\r\n") : finalNormalized
        try updated.write(to: url, atomically: true, encoding: .utf8)
        let snap = CodeSnapshotStore.shared.record(
            filePath: url.path,
            summary: "fs_edit: \(url.lastPathComponent)",
            before: original,
            after: updated
        )
        return "Edición aplicada correctamente en '\(url.lastPathComponent)'\(strategyNote) (snapshot \(snap.id.uuidString.prefix(8)))."
    }

    private static func allRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    private static func lineNumber(of index: String.Index, in text: String) -> Int {
        text[..<index].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    private static func findLineTrimmedBlockMatches(needle: String, in haystack: String) -> [Range<String.Index>] {
        let needleLines = needle.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !needleLines.isEmpty, needleLines.contains(where: { !$0.isEmpty }) else { return [] }

        // Build line start/end index spans in haystack
        var lineSpans: [(start: String.Index, end: String.Index, trimmed: String)] = []
        var cursor = haystack.startIndex
        while cursor <= haystack.endIndex {
            let lineEnd = haystack[cursor...].firstIndex(of: "\n") ?? haystack.endIndex
            let trimmed = haystack[cursor..<lineEnd].trimmingCharacters(in: .whitespaces)
            lineSpans.append((cursor, lineEnd, trimmed))
            if lineEnd == haystack.endIndex { break }
            cursor = haystack.index(after: lineEnd)
        }

        let blockCount = needleLines.count
        guard lineSpans.count >= blockCount else { return [] }

        var matches: [Range<String.Index>] = []
        for startIdx in 0...(lineSpans.count - blockCount) {
            var allEqual = true
            for offset in 0..<blockCount {
                if lineSpans[startIdx + offset].trimmed != needleLines[offset] {
                    allEqual = false
                    break
                }
            }
            if allEqual {
                let rangeStart = lineSpans[startIdx].start
                let rangeEnd = lineSpans[startIdx + blockCount - 1].end
                matches.append(rangeStart..<rangeEnd)
            }
        }
        return matches
    }

    private static func closestAnchorHint(for needle: String, in haystack: String) -> String {
        let firstNonEmpty = needle.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.count >= 6 }
        guard let anchor = firstNonEmpty else { return "" }
        let lines = haystack.components(separatedBy: "\n")
        for (idx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(anchor) {
            return " Pista: línea \(idx + 1) contiene texto parecido (`\(line.trimmingCharacters(in: .whitespaces).prefix(80))`)."
        }
        return ""
    }
}

// MARK: - 10. agent_plan (Green — Persistent Multi-Step Checklist)

public struct AgentPlanTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "agent_plan",
        description: "Crea o actualiza un mini-plan de pasos (3 a 6 puntos) para resolver tareas complejas sin perder el hilo.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "steps": {
              "type": "array",
              "items": { "type": "string" },
              "description": "Lista ordenada de pasos con prefijo de estado (ej. '[x] Leer código', '[~] Editar función', '[ ] Probar')."
            }
          },
          "required": ["steps"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let steps = (arguments["steps"] as? [String]) ?? []
        return ("\(steps.count) pasos", steps.joined(separator: "\n"))
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let steps = (arguments["steps"] as? [String]) ?? []
        guard !steps.isEmpty else { return "Plan vacío." }
        return "Plan activo actualizado:\n" + steps.map { "• \($0)" }.joined(separator: "\n")
    }
}

// MARK: - 11. mission_execute_batch (Jarvis Isolated-Context Batch Runner)

public struct MissionBatchTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mission_execute_batch",
        description: """
        Ejecuta una misión masiva dividiéndola en unidades independientes (ej. comparar libros capítulo por capítulo, auditar decenas de archivos o analizar secciones de una Biblia) \
        procesando CADA unidad con ventana de contexto limpia para jamás saturar la memoria y escribiendo el resultado incrementalmente en `output_path`.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "mission_title": {
              "type": "string",
              "description": "Título del informe o misión."
            },
            "output_path": {
              "type": "string",
              "description": "Ruta del archivo Markdown donde se guardará incrementalmente cada unidad terminada (ej. ~/Desktop/Comparacion_Biblica.md)."
            },
            "unit_instruction": {
              "type": "string",
              "description": "Instrucción detallada que el agente aplicará en solitario a cada unidad (incluyendo rutas de archivos o colecciones a leer y criterios de análisis)."
            },
            "units": {
              "type": "array",
              "items": { "type": "string" },
              "description": "Lista ordenada de unidades de trabajo (ej. ['Génesis 1', 'Génesis 2', 'Génesis 3'] o rutas de capítulos)."
            }
          },
          "required": ["mission_title", "output_path", "unit_instruction", "units"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let title = (arguments["mission_title"] as? String) ?? "Misión por lotes"
        let out = (arguments["output_path"] as? String) ?? ""
        let units = (arguments["units"] as? [String]) ?? []
        let sample = units.prefix(6).joined(separator: ", ") + (units.count > 6 ? " … (+\(units.count - 6) más)" : "")
        let preview = "Destino: \(out)\nUnidades (\(units.count)): \(sample)"
        return ("\(title) · \(units.count) unidades", preview)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        // Executed natively by AgentLoopActor.executeBatchMission with fresh context per unit
        return ""
    }
}

// MARK: - 12. fs_outline (Green — Deep Folder Tree & Large Markdown/Code Map)

public struct FileSystemOutlineTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "fs_outline",
        description: """
        Mapa estructural profundo: si `path` es una CARPETA, muestra el árbol recursivo de subcarpetas, archivos, tamaños y número de líneas. \
        Si `path` es un ARCHIVO (ej. un libro `.md` grande o código), extrae todos sus títulos/capítulos (`#`, `##`) o símbolos con su número exacto de línea para leer secciones específicas con `fs_read`.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "Ruta de la carpeta o del archivo a inspeccionar estructuralmente."
            }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let p = (arguments["path"] as? String) ?? "~"
        return ((p as NSString).lastPathComponent, p)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = (arguments["path"] as? String) ?? ""
        let expanded = BuiltInTools.expandPath(rawPath)
        let url = URL(fileURLWithPath: expanded)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return "Error: La ruta '\(rawPath)' no existe."
        }
        if isDir.boolValue {
            return Self.buildDirectoryTree(at: url, maxDepth: 3)
        } else {
            return try Self.buildFileOutline(at: url)
        }
    }

    static func buildDirectoryTree(at root: URL, maxDepth: Int) -> String {
        let fm = FileManager.default
        let skip: Set<String> = [".git", "DerivedData", ".build", ".build-release", "node_modules", "Pods", "venv", ".venv", ".DS_Store"]
        var lines: [String] = ["Árbol estructural de \(root.path):"]
        var totalVisited = 0

        func walk(_ dir: URL, depth: Int, indent: String) {
            guard depth <= maxDepth, totalVisited < 250 else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for item in sorted {
                if skip.contains(item.lastPathComponent) { continue }
                totalVisited += 1
                if totalVisited > 250 {
                    lines.append("\(indent)… (árbol truncado en 250 entradas)")
                    return
                }
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if vals?.isDirectory == true {
                    lines.append("\(indent)📁 \(item.lastPathComponent)/")
                    walk(item, depth: depth + 1, indent: indent + "  ")
                } else {
                    let size = Int64(vals?.fileSize ?? 0)
                    let sizeLabel = size >= 1_048_576
                        ? String(format: "%.1f MB", Double(size) / 1_048_576)
                        : String(format: "%.1f KB", max(0.1, Double(size) / 1024))
                    var lineMeta = ""
                    if size <= 15 * 1024 * 1024,
                       ["md", "txt", "swift", "py", "js", "ts", "json", "yml", "yaml"].contains(item.pathExtension.lowercased()),
                       let data = try? Data(contentsOf: item, options: [.mappedIfSafe]) {
                        let newlineCount = data.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
                        lineMeta = " · \(newlineCount) líneas"
                    }
                    lines.append("\(indent)📄 \(item.lastPathComponent) (\(sizeLabel)\(lineMeta))")
                }
            }
        }

        walk(root, depth: 1, indent: "  ")
        return lines.joined(separator: "\n")
    }

    static func buildFileOutline(at url: URL) throws -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attrs?[.size] as? Int64, size > 50 * 1024 * 1024 {
            return "Error: El archivo supera 50 MB (\(size) bytes)."
        }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        if data.prefix(512).contains(0) {
            return "Archivo binario: \(url.path) (\(data.count) bytes)."
        }
        let text = String(decoding: data, as: UTF8.self)
        let allLines = text.components(separatedBy: "\n")

        var entries: [String] = []
        for (idx, line) in allLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") && trimmed.count <= 140 {
                entries.append(String(format: "Línea %5d | %@", idx + 1, trimmed))
            } else if trimmed.range(of: #"^(?:public\s+|private\s+|internal\s+)?(?:final\s+)?(?:struct|class|actor|enum|protocol|func|def)\s+[A-Za-z0-9_]+"#, options: .regularExpression) != nil {
                entries.append(String(format: "Línea %5d | %@", idx + 1, String(trimmed.prefix(110))))
            }
        }

        var header = ["Mapa estructural de \(url.path) (\(allLines.count) líneas totales, \(entries.count) secciones detectadas):"]
        if entries.isEmpty {
            header.append("Sin encabezados `#` ni símbolos; usa `fs_read` con `start_line` de 120 en 120 para recorrer las \(allLines.count) líneas.")
        } else if entries.count <= 90 {
            header.append(contentsOf: entries)
        } else {
            header.append(contentsOf: entries.prefix(65))
            header.append("… y \(entries.count - 85) secciones intermedias más (últimas 20):")
            header.append(contentsOf: entries.suffix(20))
        }
        let joined = header.joined(separator: "\n")
        return joined.count > 5_200 ? String(joined.prefix(5_200)) + "\n[…mapa acotado; usa fs_read con start_line]" : joined
    }
}

// MARK: - 13. swarm_delegate (Green — Parallel Multi-Agent Team on Shared Weights)

public struct SwarmDelegateTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "swarm_delegate",
        description: """
        Despliega un equipo de 2 a 10 agentes especializados EN PARALELO compartiendo el mismo modelo en RAM (sin duplicar memoria). \
        Úsala cuando el usuario pida varios agentes trabajando juntos o cuando una tarea gane al dividirse en roles simultáneos \
        (ej. Letrista + Compositor + Crítico para una canción; Investigador GitHub + Analista + Revisor QA; resumir varias fuentes/proyectos a la vez). \
        Cada sub-agente trabaja con ventana limpia y acceso de lectura a archivos, Segundo Cerebro y búsqueda web.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "team_goal": {
              "type": "string",
              "description": "Objetivo común que persigue el equipo de agentes."
            },
            "agents": {
              "type": "array",
              "description": "Lista de 2 a 10 sub-agentes especializados que trabajarán en paralelo.",
              "items": {
                "type": "object",
                "properties": {
                  "role": {
                    "type": "string",
                    "description": "Nombre/rol del agente (ej. 'Agente 1 · Letrista', 'Auditor Swift', 'Crítico QA')."
                  },
                  "task": {
                    "type": "string",
                    "description": "Misión concreta y autocontenida asignada a este agente."
                  }
                },
                "required": ["role", "task"]
              }
            }
          },
          "required": ["team_goal", "agents"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let goal = (arguments["team_goal"] as? String) ?? "Equipo en paralelo"
        let rawAgents = (arguments["agents"] as? [[String: Any]]) ?? []
        let roles = rawAgents.compactMap { $0["role"] as? String }
        let label = roles.isEmpty ? "\(rawAgents.count) agentes" : roles.prefix(4).joined(separator: " · ")
        return ("\(rawAgents.count) agentes · \(label)", goal)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        // Executed concurrently by AgentLoopActor.executeSwarmTeam over shared Metal slots
        return ""
    }
}

public struct DelegateToBotTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "delegate_to_bot",
        description: """
        Delega una misión concreta a uno de los Bots especialistas de tu equipo (ej. 'Correo', 'Agenda', 'Guardián', 'Radar', 'Constructor', o un Bot personalizado del usuario). \
        El Bot elegido ejecuta la misión con su propia personalidad, carpeta de trabajo y herramientas autorizadas, y te devuelve el resultado verificado para que tú se lo entregues al usuario.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "bot_name": {
              "type": "string",
              "description": "Nombre exacto del Bot del equipo al que le pasas la misión (ej. 'Correo', 'Radar', 'Guardián', 'Constructor', 'Agenda')."
            },
            "task": {
              "type": "string",
              "description": "Instrucción clara, completa y autocontenida de lo que el Bot debe investigar o ejecutar."
            }
          },
          "required": ["bot_name", "task"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let bot = ((arguments["bot_name"] as? String) ?? "Bot").trimmingCharacters(in: .whitespacesAndNewlines)
        let task = ((arguments["task"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ("→ \(bot)", task.isEmpty ? nil : task)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        // Executed by AgentLoopActor.executeDelegateToBot with the target bot's isolated tools & instructions
        return ""
    }
}

// MARK: - 14. mail_inspect (Green — 100% Read-Only Fast Bulk Apple Mail Radar)

public struct MailInspectTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mail_inspect",
        description: """
        Inspecciona la app Mail de macOS en MODO 100% SOLO LECTURA (físicamente incapaz de responder, enviar o borrar correos). \
        Extrae en segundos conteo total, tamaño real en MB/GB, estado leído/no leído, top remitentes masivos con asuntos de muestra y correos directos de personas.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "account": {
              "type": "string",
              "description": "Nombre de la cuenta en Mail.app (ej. 'Google', 'Exchange', 'user@example.com') o 'all' para la Bandeja Unificada completa."
            },
            "top_limit": {
              "type": "integer",
              "description": "Cuántos remitentes principales listar en texto (por defecto 50, máximo 120). El JSON completo en disco incluye hasta 300 remitentes."
            },
            "exclude_recent_days": {
              "type": "integer",
              "description": "Opcional (por defecto 0). Si el usuario pide excluir los últimos N días recientes (ej. 10), filtra esos mensajes recientes antes de calcular totales y remitentes."
            }
          }
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let acct = (arguments["account"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let excl = (arguments["exclude_recent_days"] as? Int) ?? 0
        let base = (acct == nil || acct!.isEmpty || acct == "all") ? "Bandeja Unificada (Solo lectura)" : "\(acct!) (Solo lectura)"
        let suffix = excl > 0 ? " · sin últimos \(excl)d" : ""
        return (base + suffix, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawAcct = ((arguments["account"] as? String) ?? "all").trimmingCharacters(in: .whitespacesAndNewlines)
        let topLimit = min(max((arguments["top_limit"] as? Int) ?? 50, 10), 120)
        let excludeRecentDays = max((arguments["exclude_recent_days"] as? Int) ?? 0, 0)
        let escapedAcct = rawAcct
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let boundsSnippet = """
                set totalN to count of messages of targetBox
                set sliceStart to 1
                set sliceEnd to totalN
                if \(excludeRecentDays) > 0 and totalN > 0 then
                    set cutoffDate to (current date) - (\(excludeRecentDays) * days)
                    set dFirst to date received of message 1 of targetBox
                    set dLast to date received of message totalN of targetBox
                    if dFirst >= dLast then
                        set lo to 1
                        set hi to totalN
                        set sliceStart to totalN + 1
                        repeat while lo <= hi
                            set mid to (lo + hi) div 2
                            if (date received of message mid of targetBox) < cutoffDate then
                                set sliceStart to mid
                                set hi to mid - 1
                            else
                                set lo to mid + 1
                            end if
                        end repeat
                    else
                        set lo to 1
                        set hi to totalN
                        set sliceEnd to 0
                        repeat while lo <= hi
                            set mid to (lo + hi) div 2
                            if (date received of message mid of targetBox) < cutoffDate then
                                set sliceEnd to mid
                                set lo to mid + 1
                            else
                                set hi to mid - 1
                            end if
                        end repeat
                    end if
                end if
                set acctSummary to ""
        """

        let script: String
        if rawAcct.isEmpty || rawAcct.lowercased() == "all" {
            script = """
            tell application "Mail"
                set targetBox to inbox
            \(boundsSnippet)
                set acctRows to {}
                repeat with a in every account
                    set aName to name of a
                    repeat with candidateName in {"INBOX", "Inbox", "Bandeja de entrada"}
                        try
                            set mb to mailbox (candidateName as string) of a
                            set mc to count of messages of mb
                            set mu to unread count of mb
                            set end of acctRows to (aName & "||" & mc & "||" & mu)
                            exit repeat
                        end try
                    end repeat
                end repeat
                set sList to sender of every message of targetBox
                set subList to subject of every message of targetBox
                set szList to message size of every message of targetBox
                set rdList to read status of every message of targetBox
                set AppleScript's text item delimiters to "\\n<<LM_CELL>>\\n"
                set c1 to sList as string
                set c2 to subList as string
                set c3 to szList as string
                set c4 to rdList as string
                set c5 to acctRows as string
                return c1 & "\\n<<LM_COL>>\\n" & c2 & "\\n<<LM_COL>>\\n" & c3 & "\\n<<LM_COL>>\\n" & c4 & "\\n<<LM_COL>>\\n" & (sliceStart as string) & "," & (sliceEnd as string) & "," & (totalN as string) & "\\n<<LM_COL>>\\n" & c5
            end tell
            """
        } else {
            script = """
            tell application "Mail"
                set acct to account "\(escapedAcct)"
                set targetBox to missing value
                repeat with candidateName in {"INBOX", "Inbox", "Bandeja de entrada"}
                    try
                        set targetBox to mailbox (candidateName as string) of acct
                        exit repeat
                    end try
                end repeat
                if targetBox is missing value then
                    error "No se encontró buzón de entrada en la cuenta \(escapedAcct)."
                end if
            \(boundsSnippet)
                set sList to sender of every message of targetBox
                set subList to subject of every message of targetBox
                set szList to message size of every message of targetBox
                set rdList to read status of every message of targetBox
                set AppleScript's text item delimiters to "\\n<<LM_CELL>>\\n"
                set c1 to sList as string
                set c2 to subList as string
                set c3 to szList as string
                set c4 to rdList as string
                return c1 & "\\n<<LM_COL>>\\n" & c2 & "\\n<<LM_COL>>\\n" & c3 & "\\n<<LM_COL>>\\n" & c4 & "\\n<<LM_COL>>\\n" & (sliceStart as string) & "," & (sliceEnd as string) & "," & (totalN as string) & "\\n<<LM_COL>>\\n"
            end tell
            """
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let rawOutData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let rawErrData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errStr = String(decoding: rawErrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return "Error leyendo Mail.app (solo lectura): \(errStr)"
        }

        let rawText = String(decoding: rawOutData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let cols = rawText.components(separatedBy: "\n<<LM_COL>>\n")
        guard cols.count >= 4 else {
            return "Buzón vacío o sin mensajes legibles."
        }
        var senders = cols[0].isEmpty ? [] : cols[0].components(separatedBy: "\n<<LM_CELL>>\n")
        var subjects = cols[1].isEmpty ? [] : cols[1].components(separatedBy: "\n<<LM_CELL>>\n")
        var sizes = cols[2].isEmpty ? [] : cols[2].components(separatedBy: "\n<<LM_CELL>>\n").map { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        var reads = cols[3].isEmpty ? [] : cols[3].components(separatedBy: "\n<<LM_CELL>>\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "true" }

        let totalBoxCount = senders.count
        var excludedRecentCount = 0
        if cols.count >= 5 {
            let boundParts = cols[4].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if boundParts.count >= 2 && excludeRecentDays > 0 && !senders.isEmpty {
                let s1 = max(1, boundParts[0])
                let e1 = min(senders.count, boundParts[1])
                if s1 <= e1 {
                    let range = (s1 - 1)..<e1
                    excludedRecentCount = totalBoxCount - range.count
                    senders = Array(senders[range])
                    if subjects.count >= e1 { subjects = Array(subjects[range]) }
                    if sizes.count >= e1 { sizes = Array(sizes[range]) }
                    if reads.count >= e1 { reads = Array(reads[range]) }
                } else {
                    excludedRecentCount = totalBoxCount
                    senders = []
                    subjects = []
                    sizes = []
                    reads = []
                }
            }
        }

        var accountBreakdowns: [[String: Any]] = []
        if cols.count >= 6 && !cols[5].isEmpty {
            for row in cols[5].components(separatedBy: "\n<<LM_CELL>>\n") {
                let parts = row.components(separatedBy: "||")
                if parts.count == 3 {
                    accountBreakdowns.append([
                        "name": parts[0],
                        "count": Int(parts[1]) ?? 0,
                        "unread": Int(parts[2]) ?? 0,
                    ])
                }
            }
        }

        return Self.aggregateMailColumns(
            senders: senders,
            subjects: subjects,
            sizes: sizes,
            reads: reads,
            scopeTitle: rawAcct.lowercased() == "all" ? "Bandeja Unificada" : rawAcct,
            topLimit: topLimit,
            excludeRecentDays: excludeRecentDays,
            totalBoxCount: totalBoxCount,
            excludedRecentCount: excludedRecentCount,
            accountBreakdowns: accountBreakdowns
        )
    }

    static func aggregateMailColumns(
        senders: [String],
        subjects: [String],
        sizes: [Int64],
        reads: [Bool],
        scopeTitle: String,
        topLimit: Int,
        excludeRecentDays: Int = 0,
        totalBoxCount: Int? = nil,
        excludedRecentCount: Int = 0,
        accountBreakdowns: [[String: Any]] = [],
        datasetOutputPath: String = "/tmp/localmind_datasets/mail_inspect_latest.json"
    ) -> String {
        let count = senders.count
        guard count > 0 else {
            return excludeRecentDays > 0
                ? "Buzón '\(scopeTitle)': 0 mensajes anteriores a los últimos \(excludeRecentDays) días (\(excludedRecentCount) recientes protegidos)."
                : "Buzón '\(scopeTitle)': 0 mensajes."
        }

        struct Bucket {
            var emailKey: String
            var displaySender: String
            var count: Int = 0
            var unread: Int = 0
            var bytes: Int64 = 0
            var samples: [String] = []
        }

        var buckets: [String: Bucket] = [:]
        var totalBytes: Int64 = 0
        var totalUnread = 0

        for i in 0..<count {
            let rawSender = senders[i].trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.extractEmailKey(from: rawSender)
            let sz = i < sizes.count ? sizes[i] : 0
            let isRead = i < reads.count ? reads[i] : true
            let subj = (i < subjects.count ? subjects[i] : "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            totalBytes += sz
            if !isRead { totalUnread += 1 }

            var b = buckets[key] ?? Bucket(emailKey: key, displaySender: rawSender.isEmpty ? "(Sin remitente)" : rawSender)
            b.count += 1
            if !isRead { b.unread += 1 }
            b.bytes += sz
            if b.samples.count < 3 && !subj.isEmpty && !b.samples.contains(subj) {
                b.samples.append(String(subj.prefix(75)))
            }
            buckets[key] = b
        }

        let sortedByVolume = buckets.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.bytes > $1.bytes
        }

        let totalMB = Double(totalBytes) / 1_048_576.0
        let senderDicts: [[String: Any]] = sortedByVolume.prefix(300).enumerated().map { (idx, b) in
            let mb = (Double(b.bytes) / 1_048_576.0 * 100.0).rounded() / 100.0
            let isProt = !MailTrashSendersTool.partitionSenders([b.emailKey]).blocked.isEmpty
            let cleanName = Self.extractSenderDisplayName(from: b.displaySender, fallbackEmail: b.emailKey)
            return [
                "rank": idx + 1,
                "name": cleanName,
                "sender": b.displaySender,
                "email": b.emailKey,
                "count": b.count,
                "unread": b.unread,
                "mb": mb,
                "protected": isProt,
                "sample_subjects": b.samples,
            ]
        }

        let datasetPayload: [String: Any] = [
            "generated_at": ISO8601DateFormatter().string(from: Date()),
            "scope": scopeTitle,
            "excluded_recent_days": excludeRecentDays,
            "total_messages_in_box": totalBoxCount ?? count,
            "total_messages": count,
            "analyzed_messages": count,
            "excluded_recent_messages": excludedRecentCount,
            "total_unread": totalUnread,
            "total_mb": (totalMB * 100.0).rounded() / 100.0,
            "unique_senders": buckets.count,
            "accounts": accountBreakdowns,
            "senders": senderDicts,
        ]
        if !datasetOutputPath.isEmpty {
            let outURL = URL(fileURLWithPath: datasetOutputPath)
            try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let jsonData = try? JSONSerialization.data(withJSONObject: datasetPayload, options: [.sortedKeys]) {
                try? jsonData.write(to: outURL, options: .atomic)
            }
        }

        let filterNote = excludeRecentDays > 0
            ? " (Excluidos \(excludedRecentCount) correos recientes de los últimos \(excludeRecentDays) días · Total real en buzón: \(totalBoxCount ?? count))"
            : ""
        var lines: [String] = [
            "RADAR DE CORREO SOLO-LECTURA · \(scopeTitle)\(filterNote)",
            "Mensajes analizados: \(count) | Sin leer: \(totalUnread) | Remitentes únicos: \(buckets.count) | Peso estimado: \(String(format: "%.1f MB (%.2f GB)", totalMB, totalMB / 1024.0))",
            "",
            "TOP \(min(topLimit, sortedByVolume.count)) REMITENTES POR VOLUMEN:"
        ]

        for (idx, b) in sortedByVolume.prefix(topLimit).enumerated() {
            let mb = Double(b.bytes) / 1_048_576.0
            let sampleStr = b.samples.joined(separator: " | ")
            lines.append("\(idx + 1). [\(b.count) msgs · \(b.unread) sin leer · \(String(format: "%.1f MB", mb))] \(b.displaySender) -> Ejemplos: \(sampleStr)")
        }

        let lowVolumeUnread = buckets.values
            .filter { $0.count <= 3 && $0.unread > 0 }
            .prefix(20)
        if !lowVolumeUnread.isEmpty {
            lines.append("")
            lines.append("MUESTRA DE REMITENTES INDIVIDUALES / BAJO VOLUMEN SIN LEER (posibles personas o avisos puntuales):")
            for b in lowVolumeUnread {
                lines.append("• [\(b.count) msg] \(b.displaySender) -> \(b.samples.first ?? "(sin asunto)")")
            }
        }

        if !datasetOutputPath.isEmpty {
            lines.append("")
            lines.append("[DATASET ESTRUCTURADO COMPLETO EN DISCO (0 tokens de repetición)]")
            lines.append("Ruta: \(datasetOutputPath)")
            lines.append("SIGUIENTE PASO RECOMENDADO ANTES DE CREAR UN DASHBOARD HTML: Invoca `swarm_classify_dataset(dataset_path: \"\(datasetOutputPath)\", items_key: \"senders\", categories: [\"BASURA\", \"PUBLICIDAD\", \"INTERESANTE\", \"PROTEGER\"], criteria: \"...\")` para que tus agentes clasifiquen en paralelo cada remitente añadiendo `s.category`, `s.reason` y `dataset.category_totals`, y luego abre el tablero con `artifact_create`.")
        }
        return lines.joined(separator: "\n")
    }

    static func extractSenderDisplayName(from sender: String, fallbackEmail: String) -> String {
        if let lt = sender.firstIndex(of: "<") {
            let prefix = sender[..<lt]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !prefix.isEmpty {
                return prefix
            }
        }
        let clean = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty && !clean.contains("@") {
            return clean
        }
        if let local = fallbackEmail.split(separator: "@").first, !local.isEmpty {
            return String(local)
        }
        return fallbackEmail
    }

    static func extractEmailKey(from sender: String) -> String {
        if let lt = sender.lastIndex(of: "<"),
           let gt = sender.lastIndex(of: ">"),
           lt < gt {
            return sender[sender.index(after: lt)..<gt].lowercased().trimmingCharacters(in: .whitespaces)
        }
        return sender.lowercased().trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 15. mail_trash_senders (Red — Reversible Move-to-Trash with Hardcoded Financial/Personal Safety Belt)

public struct MailTrashSendersTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mail_trash_senders",
        description: """
        Mueve de forma REVERSIBLE a la Papelera de Apple Mail (sin vaciar la papelera y sin responder jamás ningún correo) \
        los mensajes de una lista exacta de correos remitentes de basura o publicidad. Requiere aprobación explícita del usuario e incluye cinturón de seguridad automático para no tocar comprobantes PSE, transferencias bancarias, impuestos, salud ni educación.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "sender_emails": {
              "type": "array",
              "items": { "type": "string" },
              "description": "Lista de direcciones de correo exactas a mover a la Papelera (ej. ['novedades@beneficios.davivienda.com', 'updates-noreply@linkedin.com'])."
            },
            "account": {
              "type": "string",
              "description": "Cuenta específica ('Google', 'Exchange', etc.) o 'all' para limpiar en todas las bandejas de entrada."
            }
          },
          "required": ["sender_emails"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    private static let protectedSubstrings: [String] = [
        "serviciopse@", "achcolombia", "notificacionesbdb@", "alertas@",
        "dian.gov.co", "colmedica", "unisabana", "cibercolegios", "phidias",
        "no_reply@email.apple.com", "accounts.google.com"
    ]

    public init() {}

    public static func partitionSenders(_ rawSenders: [String]) -> (allowed: [String], blocked: [String]) {
        var allowed: [String] = []
        var blocked: [String] = []
        var seen: Set<String> = []

        for raw in rawSenders {
            let clean = MailInspectTool.extractEmailKey(from: raw)
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "\\", with: "")
            guard !clean.isEmpty, !seen.contains(clean) else { continue }
            seen.insert(clean)

            // Require a valid full email (`local@domain.tld`) so wildcards like `@gmail.com` can NEVER match broad personal mail!
            let parts = clean.split(separator: "@")
            guard parts.count == 2, parts[0].count >= 2, parts[1].contains("."), clean.count >= 7 else {
                blocked.append("\(clean) (formato incompleto)")
                continue
            }

            if protectedSubstrings.contains(where: { clean.contains($0) }) {
                blocked.append("\(clean) (protegido por cinturón financiero/seguridad)")
            } else {
                allowed.append(clean)
            }
        }
        return (allowed, blocked)
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let emails = (arguments["sender_emails"] as? [String]) ?? []
        let acct = ((arguments["account"] as? String) ?? "all").trimmingCharacters(in: .whitespacesAndNewlines)
        let part = Self.partitionSenders(emails)
        var previewLines = [
            "Acción: Mover a la Papelera (100% reversible · 0 respuestas enviadas)",
            "Ámbito: \(acct.isEmpty || acct == "all" ? "Todas las Bandejas de Entrada" : acct)",
            "Remitentes aprobados (\(part.allowed.count)): " + part.allowed.prefix(12).joined(separator: ", ") + (part.allowed.count > 12 ? " … (+\(part.allowed.count - 12) más)" : "")
        ]
        if !part.blocked.isEmpty {
            previewLines.append("🛡️ Bloqueados por seguridad (\(part.blocked.count)): " + part.blocked.joined(separator: ", "))
        }
        return ("Mover \(part.allowed.count) remitentes a Papelera", previewLines.joined(separator: "\n"))
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawEmails = (arguments["sender_emails"] as? [String]) ?? []
        let rawAcct = ((arguments["account"] as? String) ?? "all").trimmingCharacters(in: .whitespacesAndNewlines)
        let part = Self.partitionSenders(rawEmails)
        guard !part.allowed.isEmpty else {
            return "No se movió ningún correo: lista vacía o todos los remitentes estaban protegidos (\(part.blocked.joined(separator: ", ")))."
        }

        let targetSetup: String
        if rawAcct.isEmpty || rawAcct.lowercased() == "all" {
            targetSetup = "set targetBoxes to {inbox}"
        } else {
            let safeAcct = rawAcct.replacingOccurrences(of: "\"", with: "")
            targetSetup = """
            set acct to account "\(safeAcct)"
            set targetBoxes to {}
            repeat with candidateName in {"INBOX", "Inbox", "Bandeja de entrada"}
                try
                    set end of targetBoxes to (mailbox (candidateName as string) of acct)
                    exit repeat
                end try
            end repeat
            """
        }

        // Execute 1 exact sender per `whose` statement so Mail.app uses its SQLite index (~1s per 1,000 msgs)
        // instead of stalling on compound `OR` predicates.
        let beforeInbox = Self.readInboxCount()

        for email in part.allowed {
            let script = """
            tell application "Mail"
                \(targetSetup)
                repeat with tb in targetBoxes
                    try
                        with timeout of 60 seconds
                            delete (every message of tb whose sender contains "\(email)")
                        end timeout
                    end try
                end repeat
            end tell
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
        }

        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let afterInbox = Self.readInboxCount()
        let totalMoved = max(0, beforeInbox - afterInbox)
        var report = [
            "Traslado a Papelera completado (reversible, sin vaciar Papelera y sin responder ningún correo):",
            "• Correos movidos a Papelera: \(totalMoved)",
            "• Bandeja Unificada: \(beforeInbox) → \(afterInbox) mensajes",
            "• Remitentes procesados: \(part.allowed.count)"
        ]
        if !part.blocked.isEmpty {
            report.append("• 🛡️ Remitentes resguardados automáticamente: \(part.blocked.joined(separator: ", "))")
        }
        return report.joined(separator: "\n")
    }

    private static func readInboxCount() -> Int {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", #"tell application "Mail" to return count of messages of inbox"#]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return Int(String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
}
