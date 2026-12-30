import XCTest
import CoreDomain
@testable import AgentHarness

final class CodingToolsTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind-coding-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testRepoMapExtractsSymbolsAndDetectsSwiftToolchain() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try "// swift-tools-version: 6.0".write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let srcDir = dir.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let swiftFile = srcDir.appendingPathComponent("Greeter.swift")
        try """
        import Foundation

        public struct Greeter {
            public func greet(name: String) -> String {
                "Hola \\(name)"
            }
        }
        """.write(to: swiftFile, atomically: true, encoding: .utf8)

        // Ignored dir should not appear
        let buildDir = dir.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
        try "struct Ignored {}".write(to: buildDir.appendingPathComponent("Junk.swift"), atomically: true, encoding: .utf8)

        let tc = RepoMapGenerator.detectToolchain(at: dir)
        XCTAssertEqual(tc.kind, "Swift Package")
        XCTAssertEqual(tc.buildCommand, "swift build")
        XCTAssertEqual(tc.testCommand, "swift test")

        let map = RepoMapGenerator.generate(at: dir)
        XCTAssertTrue(map.contains("Sources/Greeter.swift:"))
        XCTAssertTrue(map.contains("public struct Greeter"))
        XCTAssertTrue(map.contains("public func greet(name: String) -> String"))
        XCTAssertFalse(map.contains("Junk.swift"))
    }

    func testCodePatchEngineAppliesExactAndTrimmedHunks() throws {
        let original = """
        func add(_ a: Int, _ b: Int) -> Int {
            return a - b
        }
        """
        let patch = """
        <<<<<<< SEARCH
            return a - b
        =======
            return a + b
        >>>>>>> REPLACE
        """
        let hunks = CodePatchEngine.parseHunks(from: patch)
        XCTAssertEqual(hunks.count, 1)

        let updated = try CodePatchEngine.apply(hunks: hunks, to: original)
        XCTAssertTrue(updated.contains("return a + b"))
        XCTAssertFalse(updated.contains("return a - b"))

        // Whitespace-trimmed fallback (model dropped leading spaces)
        let sloppyPatch = """
        <<<<<<< SEARCH
        return a + b
        =======
            return a + b + 0
        >>>>>>> REPLACE
        """
        let updated2 = try CodePatchEngine.apply(hunks: CodePatchEngine.parseHunks(from: sloppyPatch), to: updated)
        XCTAssertTrue(updated2.contains("return a + b + 0"))
    }

    func testCodePatchEngineRejectsMissingOrAmbiguousHunksAtomically() {
        let original = "let x = 1\nlet x = 1\n"
        let ambiguous = """
        <<<<<<< SEARCH
        let x = 1
        =======
        let x = 2
        >>>>>>> REPLACE
        """
        XCTAssertThrowsError(try CodePatchEngine.apply(hunks: CodePatchEngine.parseHunks(from: ambiguous), to: original))

        let missing = """
        <<<<<<< SEARCH
        let nonexistent = 99
        =======
        let nonexistent = 100
        >>>>>>> REPLACE
        """
        XCTAssertThrowsError(try CodePatchEngine.apply(hunks: CodePatchEngine.parseHunks(from: missing), to: original))
    }

    func testCodePatchToolAndSnapshotRestoreRoundTrip() async throws {
        let dir = try makeTempDir()
        let snapDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: snapDir)
        }

        let file = dir.appendingPathComponent("calc.py")
        let initial = "def double(n):\n    return n * 3\n"
        try initial.write(to: file, atomically: true, encoding: .utf8)

        let store = CodeSnapshotStore(directory: snapDir)
        let tool = CodePatchTool(snapshotStore: store)
        let patch = """
        <<<<<<< SEARCH
            return n * 3
        =======
            return n * 2
        >>>>>>> REPLACE
        """

        let summary = tool.summarize(arguments: ["path": file.path, "patch": patch, "summary": "Arreglar double"])
        XCTAssertTrue(summary.summary.contains("calc.py"))
        XCTAssertTrue(summary.preview?.contains("-     return n * 3") == true)
        XCTAssertTrue(summary.preview?.contains("+     return n * 2") == true)

        let out = try await tool.execute(arguments: ["path": file.path, "patch": patch, "summary": "Arreglar double"])
        XCTAssertTrue(out.contains("Parche aplicado limpiamente"))

        let noop = """
        <<<<<<< SEARCH
            return n * 2
        =======
            return n * 2
        >>>>>>> REPLACE
        """
        let noopOut = try await tool.execute(arguments: ["path": file.path, "patch": noop, "summary": "No-op"])
        XCTAssertTrue(noopOut.contains("no produce ningún cambio real"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "def double(n):\n    return n * 2\n")

        let snaps = store.listSnapshots(forProjectRoot: dir.path)
        XCTAssertEqual(snaps.count, 1)
        XCTAssertEqual(snaps[0].addedLines, 1)
        XCTAssertEqual(snaps[0].removedLines, 1)

        try store.restore(snaps[0])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), initial)
    }

    func testCodeVerifyToolReportsPassAndFailClearly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let tool = CodeVerifyTool()
        let okOut = try await tool.execute(arguments: ["path": dir.path, "command": "echo 'ALL GREEN'"])
        XCTAssertTrue(okOut.hasPrefix("VERIFICACIÓN EXITOSA"))

        let failOut = try await tool.execute(arguments: ["path": dir.path, "command": "echo 'error: missing semicolon' >&2; exit 1"])
        XCTAssertTrue(failOut.hasPrefix("VERIFICACIÓN FALLIDA"))
        XCTAssertTrue(failOut.contains("error: missing semicolon"))
    }

    func testConstructorAllowsCodingToolsWhileMailBotBlocksThem() {
        let constructor = AgentPersona.starterSpecialists.first(where: { $0.id == AgentPersona.constructorBotID })!
        let mailBot = AgentPersona.starterSpecialists.first(where: { $0.id == AgentPersona.correoBotID })!

        for toolName in ["repo_map", "code_patch", "code_verify", "git_inspect"] {
            XCTAssertTrue(constructor.allowsTool(named: toolName), "Constructor should allow \(toolName)")
            XCTAssertFalse(mailBot.allowsTool(named: toolName), "Correo bot must block \(toolName)")
        }
    }
}
