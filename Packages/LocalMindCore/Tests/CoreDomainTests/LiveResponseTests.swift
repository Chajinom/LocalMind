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
}
