import XCTest
@testable import CoreDomain

final class HardwareProfileTests: XCTestCase {

    func testFitClassification() {
        // Simulate a 16 GB Mac (Metal reports ~10.7 GB working set typically; use 12 GB here)
        let profile = HardwareProfile(
            totalMemoryBytes: 16 * 1024 * 1024 * 1024,
            usableVRAMBytes: 12 * 1024 * 1024 * 1024,
            cpuBrand: "Apple M4",
            isAppleSilicon: true
        )
        let gb: Int64 = 1024 * 1024 * 1024
        XCTAssertEqual(profile.fit(for: 5 * gb), .comfortable)
        XCTAssertEqual(profile.fit(for: 8 * gb), .tight)
        XCTAssertEqual(profile.fit(for: 11 * gb), .risky)
    }

    func testEightGigabyteMacSimulationAndAdvisor() {
        let actual = HardwareProfile.detect()
        let mac8GB = HardwareSimulationPreset.mac8GB.resolve(actual: actual)
        let gb: Double = 1024 * 1024 * 1024

        // On 8 GB: qwen3:4b (~2.6 GB) is comfortable, ~4.5 GB is tight, gemma4:12b (~7.4 GB) is risky
        XCTAssertEqual(mac8GB.fit(for: Int64(2.6 * gb)), .comfortable)
        XCTAssertEqual(mac8GB.fit(for: Int64(4.5 * gb)), .tight)
        XCTAssertEqual(mac8GB.fit(for: Int64(7.4 * gb)), .risky)

        let recs = HardwareAdvisor.recommendations(for: mac8GB)
        XCTAssertEqual(recs.first?.fit, .comfortable)
        XCTAssertTrue(recs.prefix(3).contains { $0.spec.ollamaTag == "qwen3:4b" })
    }

    func testDetection() {
        let profile = HardwareProfile.detect()
        XCTAssertGreaterThan(profile.totalMemoryBytes, 0)
        XCTAssertGreaterThan(profile.usableVRAMBytes, 0)
        XCTAssertFalse(profile.cpuBrand.isEmpty)
    }
}

final class ToolDefinitionTests: XCTestCase {
    func testPayloadSerialization() throws {
        let tool = ToolDefinition(
            name: "fs_read",
            description: "Lee un archivo",
            parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}"#
        )
        let payload = tool.payload
        XCTAssertEqual(payload["type"] as? String, "function")
        let fn = payload["function"] as? [String: Any]
        XCTAssertEqual(fn?["name"] as? String, "fs_read")
        let params = fn?["parameters"] as? [String: Any]
        XCTAssertEqual(params?["type"] as? String, "object")
    }

    func testGenerationPreferencesCleanEmphasisAndCoolMode() {
        let cleaned = GenerationPreferences.cleanMarkdownEmphasis("### Titular\nEsto es **importante** hoy.")
        XCTAssertEqual(cleaned, "Titular\nEsto es importante hoy.")

        let coolPrefs = GenerationPreferences(plainCleanText: true, includeSources: true, macBookAirCoolMode: true, verbosity: .concise)
        XCTAssertEqual(coolPrefs.effectiveMaxTokens, 768)
        XCTAssertTrue(coolPrefs.promptDirective.contains("NO uses negritas"))
        XCTAssertTrue(coolPrefs.promptDirective.contains("Fuentes:"))
        XCTAssertTrue(coolPrefs.promptDirective.contains("[SOUL · IDENTIDAD Y LÍNEAS ROJAS DEL AGENTE]"))
        XCTAssertTrue(coolPrefs.promptDirective.contains("[SKILLS ACTIVAS]"))

        // Backward-compatible JSON decoding from v1 payloads without agentSoul / skills
        let legacyJSON = #"{"plainCleanText":true,"includeSources":false,"macBookAirCoolMode":true,"verbosity":"concise","thinkingEnabled":false}"#.data(using: .utf8)!
        let migrated = try! JSONDecoder().decode(GenerationPreferences.self, from: legacyJSON)
        XCTAssertFalse(migrated.agentSoul.isEmpty)
        XCTAssertGreaterThanOrEqual(migrated.skills.count, 3)
    }

    func testShortModelNamesAliasesAndConversationSmartTitler() {
        let qwen4B = LocalModel(
            displayName: "DeepSeek-V4-Pro-Qwen3.5-4B-UNCENSORED-heretic.Q4_K_M",
            fileURL: URL(fileURLWithPath: "/tmp/DeepSeek-V4-Pro-Qwen3.5-4B-UNCENSORED-heretic.Q4_K_M.gguf"),
            fileSizeBytes: 2_780_000_000,
            architecture: .qwen,
            source: .importedFile,
            estimatedVRAMBytes: 3_000_000_000
        )
        XCTAssertEqual(qwen4B.defaultShortName, "Qwen 3.5 · 4B")
        XCTAssertEqual(qwen4B.defaultSymbolName, "bolt.fill")

        let inkling = LocalModel(
            displayName: "Inkling-2-Mini-Uncensored-AD-IQ2_M",
            fileURL: URL(fileURLWithPath: "/tmp/Inkling-2-Mini-Uncensored-AD-IQ2_M.gguf"),
            fileSizeBytes: 8_670_000_000,
            architecture: .inkling,
            source: .importedFile,
            estimatedVRAMBytes: 8_800_000_000
        )
        XCTAssertEqual(inkling.defaultShortName, "Inkling 2 Mini")
        XCTAssertEqual(inkling.defaultSymbolName, "cpu.fill")

        var prefs = GenerationPreferences()
        prefs.modelAliases[qwen4B.customizationKey] = "Jarvis"
        prefs.modelIcons[qwen4B.customizationKey] = "crown.fill"
        XCTAssertEqual(prefs.resolvedTitle(for: qwen4B), "Jarvis")
        XCTAssertEqual(prefs.resolvedIcon(for: qwen4B), "crown.fill")

        let smart = ConversationTitler.instantSmartTitle(
            from: "amigo querido dame un analisis de las noticias de hoy en colombia y en el mundo de la tecnologia :D por favor"
        )
        XCTAssertFalse(smart.lowercased().hasPrefix("amigo"))
        XCTAssertTrue(smart.lowercased().contains("noticias"))

        let droppedDocTitle = ConversationTitler.instantSmartTitle(
            from: "/tmp/localmind-demo/01_GEN_pericopas_v28.md que opinas de este documento?"
        )
        XCTAssertFalse(droppedDocTitle.contains("/Users/"))
        XCTAssertTrue(droppedDocTitle.contains("01_GEN_pericopas_v28.md"))
    }
}
