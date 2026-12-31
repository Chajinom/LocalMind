import XCTest
@testable import CoreDomain

final class LiveResponsePlannerTests: XCTestCase {
    func testClockCardIsPlannedForSpanishTimeQuestion() {
        let zone = TimeZone(identifier: "America/Bogota")!
        let components = LiveResponsePlanner.components(
            forUserText: "gordito, ¿qué hora es?",
            enabled: true,
            timeZone: zone
        )
        XCTAssertEqual(components.count, 1)
        XCTAssertEqual(components.first?.kind, .clockCard)
        XCTAssertEqual(components.first?.props["timezone"], "America/Bogota")
    }

    func testClockCardIsPlannedForEnglishTimeQuestion() {
        let components = LiveResponsePlanner.components(
            forUserText: "What time is it right now?",
            enabled: true,
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(components.first?.kind, .clockCard)
    }

    func testNoComponentWhenDisabledOrUnrelated() {
        XCTAssertTrue(LiveResponsePlanner.components(forUserText: "¿qué hora es?", enabled: false).isEmpty)
        XCTAssertTrue(LiveResponsePlanner.components(forUserText: "compara estas dos noticias", enabled: true).isEmpty)
        XCTAssertTrue(LiveResponsePlanner.components(forUserText: "¿qué hora es en Tokio?", enabled: true).isEmpty)
        XCTAssertTrue(LiveResponsePlanner.components(forUserText: "¿qué hora es y además dame noticias?", enabled: true).isEmpty)
    }

    func testLegacyChatMessageDecodesWithoutResponseComponents() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","role":"assistant","content":"ok"}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertTrue(message.responseComponents.isEmpty)
        XCTAssertEqual(message.content, "ok")
    }

    func testNewsDigestIntentAndTopicsForSpanishDigestQuestion() {
        let prompt = "noticias de hoy relevantes en Colombia, el mundo y tecnología"
        XCTAssertEqual(LiveResponsePlanner.directIntent(forUserText: prompt), .newsDigest)
        XCTAssertEqual(
            LiveResponsePlanner.newsTopics(forUserText: prompt),
            ["Colombia actualidad", "Mundo actualidad", "Tecnología inteligencia artificial"]
        )
    }

    func testNewsDigestIntentForEnglishQuestionAndRejectsUnrelatedText() {
        XCTAssertEqual(LiveResponsePlanner.directIntent(forUserText: "latest technology news"), .newsDigest)
        XCTAssertNil(LiveResponsePlanner.directIntent(forUserText: "compara estas dos noticias"))
        XCTAssertNil(LiveResponsePlanner.directIntent(forUserText: "escribe un ensayo sobre la historia de las noticias"))
    }

    func testNewsDigestComponentPayloadRoundTripAndMarkdownFallback() throws {
        let item = LiveNewsItem(
            title: "Colombia impulsa centros de datos",
            summary: "Inversión regional en infraestructura cloud.",
            source: "El Tiempo",
            sourceURL: "https://www.eltiempo.com",
            articleURL: "https://news.google.com/example",
            publishedAt: Date(timeIntervalSince1970: 1_000),
            publishedLabel: "Tue, 24 Nov 2026 18:30:00"
        )
        let payload = LiveNewsDigestPayload(
            country: "CO",
            generatedAt: Date(timeIntervalSince1970: 2_000),
            sections: [LiveNewsSection(title: "Colombia actualidad", items: [item])]
        )
        let component = try XCTUnwrap(LiveResponseComponent.newsDigest(payload: payload))
        XCTAssertEqual(component.kind, .newsDigest)
        XCTAssertEqual(component.decodedNewsDigestPayload?.sections.first?.items.first?.title, item.title)
        XCTAssertTrue(payload.markdownFallback().contains("Colombia impulsa centros de datos"))
        XCTAssertTrue(payload.markdownFallback().contains("El Tiempo"))
    }

}
