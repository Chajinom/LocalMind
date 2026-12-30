import Foundation
import CoreDomain

// MARK: - Project Detection & Aider-Style Repo Map (Sprint 4A)

public struct DetectedProjectToolchain: Sendable, Equatable {
    public let kind: String
    public let buildCommand: String
    public let testCommand: String

    public init(kind: String, buildCommand: String, testCommand: String) {
        self.kind = kind
        self.buildCommand = buildCommand
        self.testCommand = testCommand
    }
}

public enum RepoMapGenerator {
    static let ignoredDirectoryNames: Set<String> = [
        ".git", ".build", ".swiftpm", "DerivedData", "node_modules", ".venv", "venv",
        "__pycache__", "dist", "build", "target", ".next", ".nuxt", "Pods", ".idea", ".vscode",
        ".DS_Store", "xcuserdata"
    ]

    static let sourceExtensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "rs", "go", "kt", "java",
        "c", "h", "cpp", "hpp", "m", "mm", "rb", "php", "sh", "sql", "yml", "yaml"
    ]

    public static func detectToolchain(at rootURL: URL) -> DetectedProjectToolchain {
        let fm = FileManager.default
        let has: (String) -> Bool = { fm.fileExists(atPath: rootURL.appendingPathComponent($0).path) }

        if has("Package.swift") {
            return DetectedProjectToolchain(kind: "Swift Package", buildCommand: "swift build", testCommand: "swift test")
        }
        if let contents = try? fm.contentsOfDirectory(atPath: rootURL.path),
           let xcodeproj = contents.first(where: { $0.hasSuffix(".xcodeproj") }) {
            let scheme = (xcodeproj as NSString).deletingPathExtension
            return DetectedProjectToolchain(
                kind: "Xcode Project",
                buildCommand: "xcodebuild -project \"\(xcodeproj)\" -scheme \"\(scheme)\" -configuration Debug build",
                testCommand: "xcodebuild -project \"\(xcodeproj)\" -scheme \"\(scheme)\" test"
            )
        }
        if has("Cargo.toml") {
            return DetectedProjectToolchain(kind: "Rust / Cargo", buildCommand: "cargo build", testCommand: "cargo test")
        }
        if has("go.mod") {
            return DetectedProjectToolchain(kind: "Go Module", buildCommand: "go build ./...", testCommand: "go test ./...")
        }
        if has("package.json") {
            return DetectedProjectToolchain(kind: "Node / JS", buildCommand: "npm run build", testCommand: "npm test")
        }
        if has("pyproject.toml") || has("pytest.ini") || has("requirements.txt") {
            return DetectedProjectToolchain(kind: "Python", buildCommand: "python3 -m compileall -q .", testCommand: "pytest -q")
        }
        if let rootEntries = try? fm.contentsOfDirectory(atPath: rootURL.path),
           rootEntries.contains(where: { $0.lowercased().hasSuffix(".html") || $0.lowercased().hasSuffix(".htm") }) {
            return DetectedProjectToolchain(kind: "Web Estática (HTML/CSS/JS)", buildCommand: "", testCommand: "")
        }
        return DetectedProjectToolchain(kind: "Proyecto Genérico", buildCommand: "", testCommand: "")
    }

    public static let mediaAssetExtensions: Set<String> = [
        "mp4", "mov", "webm", "m4v", "png", "jpg", "jpeg", "webp", "gif", "svg", "mp3", "wav", "m4a",
        "pdf", "xlsx", "xls", "docx", "doc", "pptx", "rtf", "csv"
    ]

    /// Generates a compact Aider-style repository map: relative file paths + key symbol signatures
    /// + media assets (videos/images) so the agent never misses real files in the folder.
    public static func generate(
        at rootURL: URL,
        maxFiles: Int = 120,
        maxChars: Int = 9_000,
        focusQuery: String? = nil
    ) -> String {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return "Error: no se pudo enumerar \(rootURL.path)"
        }

        var files: [URL] = []
        var mediaAssets: [(relPath: String, sizeBytes: Int64)] = []
        let rootPath = rootURL.standardizedFileURL.path

        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if vals?.isDirectory == true { continue }
            let ext = url.pathExtension.lowercased()
            let size = Int64(vals?.fileSize ?? 0)
            if mediaAssetExtensions.contains(ext) {
                if mediaAssets.count < 80 {
                    mediaAssets.append((relativePath(of: url, rootPath: rootPath), size))
                }
                continue
            }
            guard sourceExtensions.contains(ext) else { continue }
            if size > 512 * 1024 { continue }
            files.append(url)
        }

        let needle = focusQuery?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        files.sort { a, b in
            let pa = relativePath(of: a, rootPath: rootPath)
            let pb = relativePath(of: b, rootPath: rootPath)
            if !needle.isEmpty {
                let ma = pa.lowercased().contains(needle)
                let mb = pb.lowercased().contains(needle)
                if ma != mb { return ma }
            }
            return pa < pb
        }

        let toolchain = detectToolchain(at: rootURL)
        var out: [String] = [
            "REPO MAP: \(rootURL.lastPathComponent) (\(files.count) archivos fuente · \(toolchain.kind))",
            "Ruta: \(rootPath)"
        ]
        if !toolchain.buildCommand.isEmpty {
            out.append("Build: `\(toolchain.buildCommand)` | Test: `\(toolchain.testCommand)`")
        }
        out.append("")

        var totalChars = out.joined(separator: "\n").count
        var includedFiles = 0

        for url in files.prefix(maxFiles) {
            let rel = relativePath(of: url, rootPath: rootPath)
            let symbols = extractSymbols(from: url)
            var block = "\(rel):"
            if symbols.isEmpty {
                block += " (sin símbolos top-level)"
            } else {
                for sym in symbols.prefix(18) {
                    block += "\n  \(sym)"
                }
                if symbols.count > 18 {
                    block += "\n  … (+\(symbols.count - 18) símbolos)"
                }
            }
            if totalChars + block.count + 2 > maxChars {
                out.append("… [Mapa truncado en \(includedFiles)/\(files.count) archivos para cuidar el contexto; usa `focus` para filtrar]")
                break
            }
            out.append(block)
            totalChars += block.count + 1
            includedFiles += 1
        }

        if !mediaAssets.isEmpty {
            let sortedMedia = mediaAssets.sorted { $0.relPath < $1.relPath }
            out.append("")
            out.append("ASSETS MULTIMEDIA DEL PROYECTO (\(sortedMedia.count)):")
            for asset in sortedMedia.prefix(60) {
                let kb = max(1, asset.sizeBytes / 1024)
                let sizeLabel = kb >= 1024 ? String(format: "%.1f MB", Double(kb) / 1024.0) : "\(kb) KB"
                out.append("  • \(asset.relPath) (\(sizeLabel))")
            }
        }

        return out.joined(separator: "\n")
    }

    static func relativePath(of url: URL, rootPath: String) -> String {
        let p = url.standardizedFileURL.path
        if p.hasPrefix(rootPath + "/") {
            return String(p.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }

    public static func extractSymbols(from url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let ext = url.pathExtension.lowercased()
        let lines = text.components(separatedBy: .newlines)
        var symbols: [String] = []

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("//"), !trimmed.hasPrefix("#"), !trimmed.hasPrefix("/*") else {
                continue
            }
            let indent = rawLine.prefix { $0 == " " || $0 == "\t" }.count
            guard indent <= 4 else { continue }

            if isSymbolDeclaration(trimmed, ext: ext) {
                let clean = trimmed
                    .replacingOccurrences(of: "{", with: "")
                    .trimmingCharacters(in: .whitespaces)
                let capped = clean.count > 105 ? String(clean.prefix(105)) + "…" : clean
                symbols.append("L\(idx + 1): \(capped)")
            }
        }
        return symbols
    }

    private static func isSymbolDeclaration(_ line: String, ext: String) -> Bool {
        switch ext {
        case "swift":
            let prefixes = [
                "public ", "internal ", "private ", "fileprivate ", "open ", "final ", "static ", "@MainActor ",
                "struct ", "class ", "actor ", "enum ", "protocol ", "extension ", "func ", "init("
            ]
            guard prefixes.contains(where: { line.hasPrefix($0) }) else { return false }
            let keywords = ["struct ", "class ", "actor ", "enum ", "protocol ", "extension ", "func ", "init("]
            return keywords.contains(where: { line.contains($0) })
        case "py":
            return line.hasPrefix("class ") || line.hasPrefix("def ") || line.hasPrefix("async def ")
        case "ts", "tsx", "js", "jsx":
            let keywords = ["export ", "function ", "async function ", "class ", "interface ", "type "]
            return keywords.contains(where: { line.hasPrefix($0) })
        case "rs":
            let keywords = ["pub fn ", "fn ", "pub struct ", "struct ", "pub enum ", "enum ", "pub trait ", "trait ", "impl "]
            return keywords.contains(where: { line.hasPrefix($0) })
        case "go":
            return line.hasPrefix("func ") || line.hasPrefix("type ")
        default:
            return line.hasPrefix("class ") || line.hasPrefix("func ") || line.hasPrefix("def ") || line.hasPrefix("function ")
        }
    }
}

// MARK: - Unified Diff & Validated SEARCH/REPLACE Patch Engine

public struct DiffLine: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case context
        case added
        case removed
        case header
    }
    public let id: Int
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String

    public init(id: Int, kind: Kind, oldLineNumber: Int? = nil, newLineNumber: Int? = nil, text: String) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }
}

public struct PatchHunk: Sendable, Equatable {
    public let search: String
    public let replace: String

    public init(search: String, replace: String) {
        self.search = search
        self.replace = replace
    }
}

public enum PatchError: LocalizedError, Sendable {
    case emptyPatch
    case hunkNotFound(index: Int, snippet: String)
    case hunkAmbiguous(index: Int, count: Int, snippet: String)

    public var errorDescription: String? {
        switch self {
        case .emptyPatch:
            return "El parche no contiene ningún bloque SEARCH/REPLACE válido."
        case .hunkNotFound(let idx, let snippet):
            return "Bloque #\(idx + 1) no encontrado en el archivo. Revisa el contenido real con `fs_read` antes de parchar. Buscado: `\(snippet)`"
        case .hunkAmbiguous(let idx, let count, let snippet):
            return "Bloque #\(idx + 1) aparece \(count) veces en el archivo (ambiguo). Incluye 2-3 líneas más de contexto en SEARCH. Buscado: `\(snippet)`"
        }
    }
}

public enum CodePatchEngine {
    /// Parses Aider-style SEARCH/REPLACE blocks:
    /// ```
    /// <<<<<<< SEARCH
    /// old lines
    /// =======
    /// new lines
    /// >>>>>>> REPLACE
    /// ```
    public static func parseHunks(from patchText: String) -> [PatchHunk] {
        let lines = patchText.components(separatedBy: "\n")
        var hunks: [PatchHunk] = []
        var state = 0 // 0=idle, 1=search, 2=replace
        var searchBuf: [String] = []
        var replaceBuf: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("<<<<<<<") && trimmed.uppercased().contains("SEARCH") {
                state = 1
                searchBuf = []
                replaceBuf = []
            } else if state == 1 && trimmed.hasPrefix("=======") {
                state = 2
            } else if state == 2 && trimmed.hasPrefix(">>>>>>>") && trimmed.uppercased().contains("REPLACE") {
                hunks.append(PatchHunk(
                    search: searchBuf.joined(separator: "\n"),
                    replace: replaceBuf.joined(separator: "\n")
                ))
                state = 0
            } else if state == 1 {
                searchBuf.append(line)
            } else if state == 2 {
                replaceBuf.append(line)
            }
        }
        return hunks
    }

    /// Atomically validates and applies all hunks in memory. Never mutates disk if any hunk fails.
    public static func apply(hunks: [PatchHunk], to original: String) throws -> String {
        guard !hunks.isEmpty else { throw PatchError.emptyPatch }
        var current = original

        for (index, hunk) in hunks.enumerated() {
            if hunk.search.isEmpty {
                // Append to end of file if search is empty
                current += (current.isEmpty || current.hasSuffix("\n") ? "" : "\n") + hunk.replace
                continue
            }

            let ranges = findAllRanges(of: hunk.search, in: current)
            if ranges.count == 1, let r = ranges.first {
                current.replaceSubrange(r, with: hunk.replace)
                continue
            } else if ranges.count > 1 {
                let preview = String(hunk.search.prefix(80)).replacingOccurrences(of: "\n", with: " ⏎ ")
                throw PatchError.hunkAmbiguous(index: index, count: ranges.count, snippet: preview)
            }

            // Fallback: whitespace-trimmed line sequence match (models occasionally slip 1 space of indentation)
            if let lineRange = findUniqueTrimmedLineMatch(search: hunk.search, in: current) {
                var lines = current.components(separatedBy: "\n")
                let replacementLines = hunk.replace.components(separatedBy: "\n")
                lines.replaceSubrange(lineRange, with: replacementLines)
                current = lines.joined(separator: "\n")
                continue
            }

            let preview = String(hunk.search.prefix(80)).replacingOccurrences(of: "\n", with: " ⏎ ")
            throw PatchError.hunkNotFound(index: index, snippet: preview)
        }
        return current
    }

    private static func findAllRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = haystack.startIndex
        while start < haystack.endIndex,
              let r = haystack.range(of: needle, range: start..<haystack.endIndex) {
            ranges.append(r)
            start = r.upperBound
        }
        return ranges
    }

    private static func findUniqueTrimmedLineMatch(search: String, in text: String) -> Range<Int>? {
        let targetLines = search.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !targetLines.isEmpty, targetLines.contains(where: { !$0.isEmpty }) else { return nil }
        let sourceLines = text.components(separatedBy: "\n")
        guard sourceLines.count >= targetLines.count else { return nil }

        var matches: [Range<Int>] = []
        let limit = sourceLines.count - targetLines.count
        for i in 0...limit {
            var allEqual = true
            for j in 0..<targetLines.count {
                if sourceLines[i + j].trimmingCharacters(in: .whitespaces) != targetLines[j] {
                    allEqual = false
                    break
                }
            }
            if allEqual {
                matches.append(i..<(i + targetLines.count))
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Computes a clean line-by-line diff (using Swift's stdlib Myers difference!) for UI & approval cards.
    public static func computeDiff(old: String, new: String, contextLines: Int = 3) -> [DiffLine] {
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        let diff = newLines.difference(from: oldLines)

        var removedIndices = Set<Int>()
        var insertedByOffset: [Int: String] = [:]
        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedIndices.insert(offset)
            case .insert(let offset, let element, _):
                insertedByOffset[offset] = element
            }
        }

        // Walk old and new together to emit ordered diff lines
        var raw: [DiffLine] = []
        var idCounter = 0
        var oi = 0
        var ni = 0
        while oi < oldLines.count || ni < newLines.count {
            if oi < oldLines.count && removedIndices.contains(oi) {
                raw.append(DiffLine(id: idCounter, kind: .removed, oldLineNumber: oi + 1, newLineNumber: nil, text: oldLines[oi]))
                idCounter += 1
                oi += 1
            } else if ni < newLines.count && insertedByOffset[ni] != nil {
                raw.append(DiffLine(id: idCounter, kind: .added, oldLineNumber: nil, newLineNumber: ni + 1, text: newLines[ni]))
                idCounter += 1
                ni += 1
            } else if oi < oldLines.count && ni < newLines.count {
                raw.append(DiffLine(id: idCounter, kind: .context, oldLineNumber: oi + 1, newLineNumber: ni + 1, text: oldLines[oi]))
                idCounter += 1
                oi += 1
                ni += 1
            } else if oi < oldLines.count {
                raw.append(DiffLine(id: idCounter, kind: .removed, oldLineNumber: oi + 1, newLineNumber: nil, text: oldLines[oi]))
                idCounter += 1
                oi += 1
            } else {
                raw.append(DiffLine(id: idCounter, kind: .added, oldLineNumber: nil, newLineNumber: ni + 1, text: newLines[ni]))
                idCounter += 1
                ni += 1
            }
        }

        // Filter to changed lines +/- contextLines
        let changedIndexes = raw.indices.filter { raw[$0].kind != .context }
        guard !changedIndexes.isEmpty else { return [] }

        var keep = Set<Int>()
        for idx in changedIndexes {
            let lo = max(0, idx - contextLines)
            let hi = min(raw.count - 1, idx + contextLines)
            for k in lo...hi { keep.insert(k) }
        }

        var compact: [DiffLine] = []
        var lastIncluded = -2
        for idx in raw.indices where keep.contains(idx) {
            if lastIncluded >= 0 && idx > lastIncluded + 1 {
                compact.append(DiffLine(id: 100_000 + idx, kind: .header, text: "@@ … @@"))
            }
            compact.append(raw[idx])
            lastIncluded = idx
        }
        return compact
    }

    public static func formatUnifiedDiff(old: String, new: String, fileName: String) -> String {
        let lines = computeDiff(old: old, new: new, contextLines: 2)
        guard !lines.isEmpty else { return "(sin cambios)" }
        var out = ["--- a/\(fileName)", "+++ b/\(fileName)"]
        for line in lines.prefix(80) {
            switch line.kind {
            case .added: out.append("+ \(line.text)")
            case .removed: out.append("- \(line.text)")
            case .context: out.append("  \(line.text)")
            case .header: out.append(line.text)
            }
        }
        if lines.count > 80 {
            out.append("… (+\(lines.count - 80) líneas)")
        }
        return out.joined(separator: "\n")
    }
}

// MARK: - Snapshot History & 1-Click Rollback Store (Sprint 4C)

public struct CodeFileSnapshot: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let filePath: String
    public let fileName: String
    public let summary: String
    public let timestamp: Date
    public let beforeContent: String
    public let afterContent: String
    public let addedLines: Int
    public let removedLines: Int

    public init(
        id: UUID = UUID(),
        filePath: String,
        summary: String,
        timestamp: Date = .init(),
        beforeContent: String,
        afterContent: String
    ) {
        self.id = id
        self.filePath = filePath
        self.fileName = URL(fileURLWithPath: filePath).lastPathComponent
        self.summary = summary
        self.timestamp = timestamp
        self.beforeContent = beforeContent
        self.afterContent = afterContent
        let diff = CodePatchEngine.computeDiff(old: beforeContent, new: afterContent, contextLines: 0)
        self.addedLines = diff.filter { $0.kind == .added }.count
        self.removedLines = diff.filter { $0.kind == .removed }.count
    }
}

public final class CodeSnapshotStore: @unchecked Sendable {
    public static let shared = CodeSnapshotStore()

    private let directory: URL
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = appSupport.appendingPathComponent("LocalMind/code_snapshots", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    @discardableResult
    public func record(filePath: String, summary: String, before: String, after: String) -> CodeFileSnapshot {
        let snap = CodeFileSnapshot(filePath: filePath, summary: summary, beforeContent: before, afterContent: after)
        lock.lock()
        defer { lock.unlock() }
        let fileURL = directory.appendingPathComponent("\(Int(snap.timestamp.timeIntervalSince1970 * 1000))_\(snap.id.uuidString).json")
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: fileURL, options: .atomic)
        }
        pruneOldLocked(keeping: 60)
        return snap
    }

    public func listSnapshots(forProjectRoot projectRoot: String? = nil, limit: Int = 30) -> [CodeFileSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        let jsonURLs = urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }

        var results: [CodeFileSnapshot] = []
        let normalizedRoot = projectRoot.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        for url in jsonURLs {
            guard let data = try? Data(contentsOf: url),
                  let snap = try? JSONDecoder().decode(CodeFileSnapshot.self, from: data) else { continue }
            if let normalizedRoot, !snap.filePath.hasPrefix(normalizedRoot) { continue }
            results.append(snap)
            if results.count >= limit { break }
        }
        return results
    }

    public func restore(_ snapshot: CodeFileSnapshot) throws {
        let url = URL(fileURLWithPath: snapshot.filePath)
        let current = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try snapshot.beforeContent.write(to: url, atomically: true, encoding: .utf8)
        // Record the rollback itself so the user can even undo an undo
        _ = record(
            filePath: snapshot.filePath,
            summary: "Deshacer: \(snapshot.summary)",
            before: current,
            after: snapshot.beforeContent
        )
    }

    private func pruneOldLocked(keeping maxCount: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let sorted = urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        if sorted.count > maxCount {
            for old in sorted.dropFirst(maxCount) {
                try? fm.removeItem(at: old)
            }
        }
    }
}

// MARK: - Git Service (Read-Only Inspection + Safe Revert for Workshop)

public struct GitRepoStatus: Sendable, Equatable {
    public let isGitRepo: Bool
    public let branch: String
    public let modifiedFiles: [String]
    public let untrackedFiles: [String]
    public let recentCommits: [String]

    public var totalChangedCount: Int { modifiedFiles.count + untrackedFiles.count }
}

public enum GitService {
    public static func runProcess(
        executable: String,
        arguments: [String],
        workingDirectory: URL,
        timeoutSeconds: Double = 30
    ) async -> (exitCode: Int32, stdout: String, stderr: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = BuiltInTools.enrichedShellEnvironment()
                proc.currentDirectoryURL = workingDirectory

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: (-1, "", error.localizedDescription))
                    return
                }

                let deadline = DispatchTime.now() + timeoutSeconds
                let sem = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in sem.signal() }
                if sem.wait(timeout: deadline) == .timedOut {
                    proc.terminate()
                    continuation.resume(returning: (-2, "", "Timeout tras \(Int(timeoutSeconds))s"))
                    return
                }

                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: (
                    proc.terminationStatus,
                    String(decoding: outData, as: UTF8.self),
                    String(decoding: errData, as: UTF8.self)
                ))
            }
        }
    }

    public static func status(at rootURL: URL) async -> GitRepoStatus {
        let check = await runProcess(executable: "/usr/bin/git", arguments: ["rev-parse", "--is-inside-work-tree"], workingDirectory: rootURL)
        guard check.exitCode == 0 else {
            return GitRepoStatus(isGitRepo: false, branch: "", modifiedFiles: [], untrackedFiles: [], recentCommits: [])
        }
        let branchRes = await runProcess(executable: "/usr/bin/git", arguments: ["branch", "--show-current"], workingDirectory: rootURL)
        let porcelainRes = await runProcess(executable: "/usr/bin/git", arguments: ["status", "--porcelain"], workingDirectory: rootURL)
        let logRes = await runProcess(executable: "/usr/bin/git", arguments: ["log", "-n", "8", "--oneline"], workingDirectory: rootURL)

        var modified: [String] = []
        var untracked: [String] = []
        for raw in porcelainRes.stdout.components(separatedBy: .newlines) where raw.count >= 4 {
            let code = String(raw.prefix(2))
            let path = String(raw.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if code == "??" {
                untracked.append(path)
            } else {
                modified.append(path)
            }
        }
        let commits = logRes.stdout.components(separatedBy: .newlines).filter { !$0.isEmpty }
        return GitRepoStatus(
            isGitRepo: true,
            branch: branchRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            modifiedFiles: modified,
            untrackedFiles: untracked,
            recentCommits: commits
        )
    }

    public static func diff(at rootURL: URL, filePath: String? = nil) async -> String {
        var args = ["diff", "--no-color"]
        if let filePath, !filePath.isEmpty {
            args.append("--")
            args.append(filePath)
        }
        let res = await runProcess(executable: "/usr/bin/git", arguments: args, workingDirectory: rootURL)
        return res.stdout
    }

    public static func restoreFile(at rootURL: URL, relativePath: String) async -> Bool {
        let res = await runProcess(executable: "/usr/bin/git", arguments: ["checkout", "--", relativePath], workingDirectory: rootURL)
        return res.exitCode == 0
    }
}

// MARK: - Agent Tools (Sprint 4A)

public enum CodingTools {
    public static func all() -> [any AgentTool] {
        [
            RepoMapTool(),
            CodePatchTool(),
            CodeVerifyTool(),
            GitInspectTool(),
        ]
    }
}

public struct RepoMapTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "repo_map",
        description: """
        Genera un mapa compacto estilo Aider del proyecto: lista archivos fuente con sus firmas de clases, structs, enums y funciones + detecta los comandos de build/test. \
        Úsala SIEMPRE como primer paso al trabajar en un proyecto de código para orientarte sin llenar el contexto.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Ruta raíz del proyecto (ej. ~/Desktop/devs/mi_app)." },
            "focus": { "type": "string", "description": "Opcional. Palabra clave para priorizar archivos relevantes (ej. 'auth', 'sqlite', 'view')." }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let path = (arguments["path"] as? String) ?? "."
        return ("Mapa del repo: \(URL(fileURLWithPath: BuiltInTools.expandPath(path)).lastPathComponent)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = (arguments["path"] as? String) ?? "."
        let url = URL(fileURLWithPath: BuiltInTools.expandPath(rawPath))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return "Error: la carpeta '\(url.path)' no existe."
        }
        return RepoMapGenerator.generate(at: url, focusQuery: arguments["focus"] as? String)
    }
}

public struct CodePatchTool: AgentTool {
    private let snapshotStore: CodeSnapshotStore

    public let descriptor = ToolDescriptor(
        name: "code_patch",
        description: """
        Aplica ediciones quirúrgicas a un archivo usando bloques validados estilo Aider:
        <<<<<<< SEARCH
        líneas exactas actuales
        =======
        líneas nuevas
        >>>>>>> REPLACE
        Valida todos los bloques antes de tocar el disco y guarda automáticamente un snapshot para deshacer en 1 clic. \
        Siempre lee primero el archivo con `fs_read` y luego ejecuta `code_verify` para comprobar que compila y pasa tests. El parche debe contener SOLO código final: nunca escribas monólogo interno, hipótesis, dudas ni comentarios tipo "wait/let's try" dentro del archivo.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Ruta completa del archivo a modificar." },
            "patch": { "type": "string", "description": "Uno o más bloques <<<<<<< SEARCH ... ======= ... >>>>>>> REPLACE." },
            "summary": { "type": "string", "description": "Breve descripción del cambio (para el historial de snapshots)." }
          },
          "required": ["path", "patch"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init(snapshotStore: CodeSnapshotStore = .shared) {
        self.snapshotStore = snapshotStore
    }

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let rawPath = (arguments["path"] as? String) ?? ""
        let expanded = BuiltInTools.expandPath(rawPath)
        let url = URL(fileURLWithPath: expanded)
        let label = (arguments["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = (label?.isEmpty == false) ? "\(url.lastPathComponent) — \(label!)" : "Parche en \(url.lastPathComponent)"

        if let patchStr = arguments["patch"] as? String,
           let original = try? String(contentsOf: url, encoding: .utf8) {
            let hunks = CodePatchEngine.parseHunks(from: patchStr)
            if let updated = try? CodePatchEngine.apply(hunks: hunks, to: original) {
                let diff = CodePatchEngine.formatUnifiedDiff(old: original, new: updated, fileName: url.lastPathComponent)
                return (summary, diff)
            }
            return (summary, String(patchStr.prefix(1_200)))
        }
        return (summary, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = ((arguments["path"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let patchStr = (arguments["patch"] as? String) ?? ""
        guard !rawPath.isEmpty else { return "Error: `path` es obligatorio." }
        let expanded = BuiltInTools.expandPath(rawPath)
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: expanded) else {
            return "Error: el archivo '\(expanded)' no existe. Para crear uno nuevo usa `fs_write`."
        }

        let original = try String(contentsOf: url, encoding: .utf8)
        let hunks = CodePatchEngine.parseHunks(from: patchStr)
        let updated: String
        do {
            updated = try CodePatchEngine.apply(hunks: hunks, to: original)
        } catch {
            return "Error recuperable: \(error.localizedDescription)"
        }
        guard updated != original else {
            return "Error recuperable: el parche no produce ningún cambio real en `\(url.lastPathComponent)` (SEARCH y REPLACE son equivalentes). Lee el archivo y aplica una corrección distinta."
        }

        let summary = ((arguments["summary"] as? String) ?? "Parche en \(url.lastPathComponent)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try updated.write(to: url, atomically: true, encoding: .utf8)
        let snap = snapshotStore.record(filePath: expanded, summary: summary, before: original, after: updated)
        let diff = CodePatchEngine.formatUnifiedDiff(old: original, new: updated, fileName: url.lastPathComponent)

        // Do not echo the entire diff back into the model context: the model already authored the patch,
        // the UI received the preview, and the snapshot store keeps the full before/after. Large diffs otherwise
        // consume thousands of local tokens on every edit and trigger premature context compaction.
        let compactDiff = diff.count > 1_400
            ? String(diff.prefix(1_100)) + "\n…[diff plegado; snapshot completo guardado]\n" + String(diff.suffix(180))
            : diff
        return """
        Parche aplicado limpiamente en \(url.lastPathComponent) (+\(snap.addedLines) / -\(snap.removedLines) líneas · snapshot guardado para deshacer).
        \(compactDiff)
        Siguiente paso recomendado: ejecuta `code_verify` para comprobar compilación y tests.
        """
    }
}

public struct CodeVerifyTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "code_verify",
        description: """
        El juez real del programador: compila o corre los tests de un proyecto (detecta automáticamente Swift, Xcode, Node, Python, Rust o Go, o usa un comando dado) \
        y devuelve el veredicto exacto con los errores del compilador/tests para auto-corregirte en el siguiente paso.
        """,
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Ruta raíz del proyecto." },
            "mode": { "type": "string", "enum": ["build", "test"], "description": "Si compilar ('build') o correr tests ('test'). Por defecto 'test'." },
            "command": { "type": "string", "description": "Opcional. Comando específico a ejecutar si el proyecto usa un comando custom." }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let mode = (arguments["mode"] as? String) ?? "test"
        let cmd = (arguments["command"] as? String)
        let label = cmd?.isEmpty == false ? cmd! : "Verificar (\(mode))"
        return (label, nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = ((arguments["path"] as? String) ?? ".").trimmingCharacters(in: .whitespacesAndNewlines)
        let rootURL = URL(fileURLWithPath: BuiltInTools.expandPath(rawPath))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return "Error: la carpeta '\(rootURL.path)' no existe."
        }

        let mode = ((arguments["mode"] as? String) ?? "test").lowercased()
        let customCmd = (arguments["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let toolchain = RepoMapGenerator.detectToolchain(at: rootURL)
        let command: String
        if !customCmd.isEmpty {
            command = customCmd
        } else {
            command = (mode == "build") ? toolchain.buildCommand : toolchain.testCommand
        }

        if command.isEmpty && toolchain.kind.hasPrefix("Web Estática") {
            return await Self.verifyStaticWebProject(at: rootURL)
        }

        guard !command.isEmpty else {
            return "Error: no se detectó automáticamente el comando de build/test en '\(rootURL.lastPathComponent)'. Pasa el argumento `command`."
        }

        let start = Date()
        let res = await GitService.runProcess(
            executable: "/bin/zsh",
            arguments: ["-lc", command],
            workingDirectory: rootURL,
            timeoutSeconds: 150
        )
        let elapsed = String(format: "%.1fs", Date().timeIntervalSince(start))
        let rawCombined = [res.stdout, res.stderr]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
        let combined = Self.stripANSIEscapeCodes(rawCombined)

        if res.exitCode == 0 {
            let tail = Self.compactTailLines(from: combined, maximum: 20)
            return """
            VERIFICACIÓN EXITOSA ✅ (\(toolchain.kind) · `\(command)` · \(elapsed))
            \(tail)
            """
        }

        // Small local models need the exact file/line diagnostic, not thousands of tokens of compiler
        // invocation flags. Keep the source-context lines around each error and drop toolchain noise.
        let digest = Self.focusedFailureDigest(from: combined)
        let hints = Self.remediationHints(for: combined)
        return """
        VERIFICACIÓN FALLIDA ❌ (exit \(res.exitCode) · `\(command)` · \(elapsed))
        \(digest.errors.isEmpty ? "" : "ERRORES DETECTADOS:\n\(digest.errors)\n")
        \(hints.isEmpty ? "" : "PISTAS DE CORRECCIÓN:\n\(hints)\n")
        SALIDA FINAL:
        \(digest.tail)
        Corrige el error usando `fs_read` + `code_patch` y vuelve a ejecutar `code_verify`.
        """
    }

    private static func stripANSIEscapeCodes(_ text: String) -> String {
        var out = text.replacingOccurrences(
            of: #"\u001B\[[0-9;?]*[A-Za-z]"#,
            with: "",
            options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"\u001B\]8;;.*?(?:\u0007|\u001B\\)"#,
            with: "",
            options: .regularExpression
        )
        return out
    }

    private static func remediationHints(for output: String) -> String {
        var hints: [String] = []
        let lower = output.lowercased()
        if lower.contains("escaping closure captures non-escaping parameter") {
            hints.append("• Swift 6: si un closure se captura dentro de `Task`/`Task.detached`, declara ese parámetro como `@escaping` (por ejemplo `loader: @escaping @Sendable () async throws -> Value`) o evita capturarlo en un closure escaping.")
        }
        if lower.contains("call can throw, but it is not marked with 'try'") {
            hints.append("• Falta `try`: escribe `return try evaluator.evaluate(...)` (o `try self.evaluator.evaluate(...)`) dentro del closure throwing.")
        }
        if lower.contains("invalid redeclaration") {
            hints.append("• Swift: `invalid redeclaration` significa que una propiedad/función usa el mismo nombre en el mismo tipo. Renombra el backing storage privado (ej. `private var storage = 0`) y deja el accessor público como `var count: Int`.")
        }
        if (lower.contains("non-final class") && lower.contains("sendable")) || (lower.contains("stored property") && lower.contains("sendable")) {
            hints.append("• Swift 6 Sendable: una clase mutable compartida debe ser `final` y normalmente declararse `@unchecked Sendable` con sincronización explícita (`NSLock`). Si solo necesitas contar dentro de un actor, es más simple usar una propiedad del actor + un método aislado `private func record...()` llamado con `await self.record...()` desde el closure async.")
        }
        if lower.contains("can not be mutated from a sendable closure") || lower.contains("mutation of this property is only permitted within the actor") {
            hints.append("• Swift 6 actors: NO mutues una propiedad del actor directamente dentro de un closure `@Sendable` que entregas a otro actor. Crea un método privado del actor (ej. `private func recordEvaluation() { evaluations += 1 }`) y llámalo desde el loader async con `await self.recordEvaluation()` antes de retornar el valor calculado; así el incremento ocurre solo en cache miss y compila.")
        } else if lower.contains("actor-isolated") && lower.contains("closure") {
            hints.append("• Swift 6 actors: extrae primero los valores necesarios fuera del closure o haz el closure `async` y usa `await` de forma explícita; no captures estado mutable aislado sin cruzar correctamente el actor.")
        }
        return hints.joined(separator: "\n")
    }

    private static func isToolchainNoise(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return false }
        return line.contains("swift-frontend -frontend")
            || line.contains("builtin-SwiftDriver")
            || line.contains("Command line:")
            || line.hasPrefix("Failed frontend command:")
            || line.contains("-serialize-diagnostics-path")
            || line.contains("-emit-dependencies-path")
            || line.contains("-Xcc ")
            || line.contains("-I/")
            || line.contains("-F/")
            || line.contains("-sdk ")
            || line.contains("-module-cache-path")
    }

    private static func compactDiagnosticLine(_ line: String, limit: Int = 360) -> String {
        let withoutTrailing = line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        guard withoutTrailing.count > limit else { return withoutTrailing }
        return String(withoutTrailing.prefix(limit)) + " …"
    }

    private static func compactTailLines(from combined: String, maximum: Int) -> String {
        let lines = combined.components(separatedBy: .newlines)
            .filter { !isToolchainNoise($0) }
            .map { compactDiagnosticLine($0, limit: 260) }
        return lines.suffix(maximum).joined(separator: "\n")
    }

    private static func focusedFailureDigest(from combined: String) -> (errors: String, tail: String) {
        let allLines = combined.components(separatedBy: .newlines)
        let diagnosticIndices = allLines.indices.filter { idx in
            let l = allLines[idx].lowercased()
            return l.contains("error:")
                || l.contains("failed")
                || l.contains("xctassert")
                || l.contains("assertion")
                || l.contains("traceback")
                || l.contains("syntaxerror")
                || l.contains("fatal error")
        }

        var selected = Set<Int>()
        for idx in diagnosticIndices.prefix(10) {
            let lower = max(0, idx - 2)
            let upper = min(allLines.count - 1, idx + 5)
            for lineIndex in lower...upper where !isToolchainNoise(allLines[lineIndex]) {
                selected.insert(lineIndex)
            }
        }

        let focused = selected.sorted()
            .map { compactDiagnosticLine(allLines[$0]) }
            .joined(separator: "\n")
        let cappedFocused = focused.count > 5_000 ? String(focused.prefix(5_000)) + "\n…" : focused
        return (cappedFocused, compactTailLines(from: combined, maximum: 14))
    }

    /// Mechanical verifier for standalone HTML/CSS/JS projects (no npm required):
    /// checks local `src`/`href` asset paths exist on disk and validates inline JS syntax with `node --check` when available.
    static func verifyStaticWebProject(at rootURL: URL) async -> String {
        let fm = FileManager.default
        let rootEntries = (try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let htmlFiles = rootEntries
            .filter { ["html", "htm"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(10)

        var checkedRefs = 0
        var issues: [String] = []
        let refRegex = try? NSRegularExpression(pattern: #"(?:src|href|poster)\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])
        let scriptRegex = try? NSRegularExpression(pattern: #"<script([^>]*)>([\s\S]*?)</script>"#, options: [.caseInsensitive])

        for file in htmlFiles {
            guard let content = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let ns = content as NSString

            if let refRegex {
                for match in refRegex.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
                    let rawRef = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if rawRef.isEmpty || rawRef.hasPrefix("http://") || rawRef.hasPrefix("https://")
                        || rawRef.hasPrefix("//") || rawRef.hasPrefix("data:") || rawRef.hasPrefix("mailto:")
                        || rawRef.hasPrefix("tel:") || rawRef.hasPrefix("#") || rawRef.hasPrefix("javascript:")
                        || rawRef.contains("${") || rawRef.contains("{{") {
                        continue
                    }
                    let cleanRef = rawRef.split(separator: "?").first.map(String.init)?.split(separator: "#").first.map(String.init) ?? rawRef
                    let decoded = cleanRef.removingPercentEncoding ?? cleanRef
                    let candidate = decoded.hasPrefix("/")
                        ? rootURL.appendingPathComponent(String(decoded.dropFirst()))
                        : file.deletingLastPathComponent().appendingPathComponent(decoded)
                    checkedRefs += 1
                    if !fm.fileExists(atPath: candidate.path) {
                        issues.append("\(file.lastPathComponent): ruta local rota `\(rawRef)` (no existe en disco)")
                    }
                }
            }

            if let scriptRegex {
                var idx = 0
                for match in scriptRegex.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
                    let attrs = ns.substring(with: match.range(at: 1)).lowercased()
                    let body = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !body.isEmpty else { continue }
                    if attrs.contains("importmap") || attrs.contains("application/json") || attrs.contains("application/ld+json") {
                        if (try? JSONSerialization.jsonObject(with: Data(body.utf8))) == nil {
                            issues.append("\(file.lastPathComponent): JSON inválido en `<script>` #\(idx + 1)")
                        }
                    } else {
                        let ext = attrs.contains("module") ? "mjs" : "js"
                        let tmp = fm.temporaryDirectory.appendingPathComponent("lm_webcheck_\(UUID().uuidString).\(ext)")
                        try? body.write(to: tmp, atomically: true, encoding: .utf8)
                        defer { try? fm.removeItem(at: tmp) }
                        let check = await GitService.runProcess(
                            executable: "/bin/zsh",
                            arguments: ["-lc", "command -v node >/dev/null 2>&1 && node --check '\(tmp.path)' || exit 0"],
                            workingDirectory: rootURL,
                            timeoutSeconds: 10
                        )
                        if check.exitCode != 0 {
                            let errLine = check.stderr.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? "Error de sintaxis JS"
                            issues.append("\(file.lastPathComponent): `<script>` #\(idx + 1) -> \(errLine)")
                        }
                    }
                    idx += 1
                }
            }
        }

        if issues.isEmpty {
            return "VERIFICACIÓN EXITOSA ✅ (Web Estática · \(htmlFiles.count) HTML revisados · \(checkedRefs) rutas locales verificadas sin errores)"
        }
        return """
        VERIFICACIÓN FALLIDA ❌ (Web Estática · \(issues.count) problema(s) detectado(s))
        \(issues.prefix(25).map { "• \($0)" }.joined(separator: "\n"))
        Corrige las rutas rotas o errores de sintaxis con `code_patch` y vuelve a verificar.
        """
    }
}

public struct GitInspectTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "git_inspect",
        description: "Inspecciona el estado de Git de un proyecto en modo solo lectura: rama actual, archivos modificados, diff y últimos commits.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Ruta del repositorio Git." },
            "action": { "type": "string", "enum": ["status", "diff", "log"], "description": "Qué inspeccionar (por defecto 'status')." },
            "file": { "type": "string", "description": "Opcional. Archivo relativo para `action: 'diff'`." }
          },
          "required": ["path"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let action = (arguments["action"] as? String) ?? "status"
        return ("git \(action)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let rawPath = ((arguments["path"] as? String) ?? ".").trimmingCharacters(in: .whitespacesAndNewlines)
        let rootURL = URL(fileURLWithPath: BuiltInTools.expandPath(rawPath))
        let action = ((arguments["action"] as? String) ?? "status").lowercased()

        let status = await GitService.status(at: rootURL)
        guard status.isGitRepo else {
            return "La carpeta '\(rootURL.lastPathComponent)' no es un repositorio Git."
        }

        switch action {
        case "diff":
            let diffText = await GitService.diff(at: rootURL, filePath: arguments["file"] as? String)
            if diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Sin cambios sin confirmar en git diff."
            }
            return diffText.count > 6_000 ? String(diffText.prefix(6_000)) + "\n… [diff truncado]" : diffText
        case "log":
            return "Rama: \(status.branch)\nÚltimos commits:\n" + status.recentCommits.joined(separator: "\n")
        default:
            var out = ["Rama: \(status.branch)"]
            out.append("Modificados (\(status.modifiedFiles.count)): \(status.modifiedFiles.isEmpty ? "ninguno" : status.modifiedFiles.joined(separator: ", "))")
            out.append("Sin rastrear (\(status.untrackedFiles.count)): \(status.untrackedFiles.isEmpty ? "ninguno" : status.untrackedFiles.joined(separator: ", "))")
            if !status.recentCommits.isEmpty {
                out.append("Últimos commits:\n" + status.recentCommits.prefix(5).joined(separator: "\n"))
            }
            return out.joined(separator: "\n")
        }
    }
}
