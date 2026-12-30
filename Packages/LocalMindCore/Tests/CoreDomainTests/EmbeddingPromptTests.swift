import XCTest
@testable import CoreDomain

final class EmbeddingPromptTests: XCTestCase {

    func testQueryPrefixMatchesEmbeddingGemmaSpec() {
        let out = EmbeddingGemmaPrompts.query("cómo purificar agua")
        XCTAssertEqual(out, "task: search result | query: cómo purificar agua")
    }

    func testQueryCustomTask() {
        let out = EmbeddingGemmaPrompts.query("agua", task: "question answering")
        XCTAssertEqual(out, "task: question answering | query: agua")
    }

    func testDocumentWithRealTitle() {
        let out = EmbeddingGemmaPrompts.document("El contenido del chunk", title: "supervivencia.md")
        XCTAssertEqual(out, "title: supervivencia.md | text: El contenido del chunk")
    }

    func testDocumentWithoutTitleUsesNone() {
        let out = EmbeddingGemmaPrompts.document("texto sin título", title: nil)
        XCTAssertEqual(out, "title: none | text: texto sin título")
    }
}
