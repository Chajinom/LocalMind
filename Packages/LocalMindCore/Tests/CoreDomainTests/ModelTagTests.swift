import XCTest
@testable import CoreDomain

final class ModelTagTests: XCTestCase {
    private func model(named name: String, gb: Double) -> LocalModel {
        LocalModel(
            displayName: name,
            fileURL: URL(fileURLWithPath: "/tmp/x.gguf"),
            fileSizeBytes: Int64(gb * 1_073_741_824),
            source: .downloadedOllamaRegistry,
            estimatedVRAMBytes: 0
        )
    }

    func testCoderCanAlsoBeExperimental() {
        let tags = model(named: "LFM2.5-8B-A1B-Hermes-Agentic-Coder-Abliterated-v2", gb: 4.8).tags
        XCTAssertTrue(tags.contains(.coder))
        XCTAssertTrue(tags.contains(.experimental), "el finetune comunitario debe avisar ambas cosas")
    }

    func testMedicalAndWeightTags() {
        let med = model(named: "medgemma-2-E4B-it-Q4_K_M", gb: 5.3).tags
        XCTAssertTrue(med.contains(.medical))
        XCTAssertTrue(med.contains(.heavy))

        let deepseek = model(named: "DeepSeek-V4-Pro-Qwen3.5-4B-UNCENSORED-heretic", gb: 2.6).tags
        XCTAssertFalse(deepseek.contains(.experimental), "el heretic daily-driver NO es experimental")
        XCTAssertTrue(deepseek.contains(.light))

        let mid = model(named: "x", gb: 4.2).tags
        XCTAssertFalse(mid.contains(.light))
        XCTAssertFalse(mid.contains(.heavy), "zona media sin etiqueta de peso")
    }
}
