import XCTest
@testable import PersistenceStore
import CoreDomain

final class CloudUsageRepositoryTests: XCTestCase {

    private func tempDBURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cloud-usage-test-\(UUID().uuidString).sqlite")
    }

    func testRecordsAndAggregatesTodayMonthAndAllTimeSpend() async throws {
        let url = tempDBURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let repo = try CloudUsageRepository.open(at: url)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 4, day: 15, hour: 14))!
        let earlierThisMonth = calendar.date(from: DateComponents(year: 2026, month: 4, day: 2, hour: 10))!
        let lastMonth = calendar.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 10))!

        try await repo.record(CloudCostRecord(
            modelID: "google/gemini-3-flash-preview",
            modelDisplayName: "Gemini 3 Flash",
            promptTokens: 2000,
            completionTokens: 500,
            costUSD: 0.0025,
            createdAt: now
        ))
        try await repo.record(CloudCostRecord(
            modelID: "google/gemini-2.5-flash-lite",
            modelDisplayName: "Gemini 2.5 Flash Lite",
            promptTokens: 4000,
            completionTokens: 1000,
            costUSD: 0.0008,
            createdAt: earlierThisMonth
        ))
        try await repo.record(CloudCostRecord(
            modelID: "google/gemini-3-flash-preview",
            modelDisplayName: "Gemini 3 Flash",
            promptTokens: 10_000,
            completionTokens: 2000,
            costUSD: 0.0110,
            createdAt: lastMonth
        ))

        let summary = try await repo.summary(referenceDate: now, calendar: calendar)
        XCTAssertEqual(summary.todayUSD, 0.0025, accuracy: 1e-9)
        XCTAssertEqual(summary.monthUSD, 0.0033, accuracy: 1e-9)
        XCTAssertEqual(summary.allTimeUSD, 0.0143, accuracy: 1e-9)
        XCTAssertEqual(summary.totalTurns, 3)
        XCTAssertEqual(summary.totalPromptTokens, 16_000)
        XCTAssertEqual(summary.totalCompletionTokens, 3_500)
        XCTAssertEqual(summary.byModel.count, 2)
        XCTAssertEqual(summary.byModel.first?.modelID, "google/gemini-3-flash-preview")
        XCTAssertEqual(summary.byModel.first?.totalCostUSD ?? -1, 0.0135, accuracy: 1e-9)

        try await repo.clearAll()
        let empty = try await repo.summary(referenceDate: now, calendar: calendar)
        XCTAssertEqual(empty.totalTurns, 0)
        XCTAssertEqual(empty.allTimeUSD, 0, accuracy: 1e-9)
    }

    func testChatRepositoryPersistsMessageUsageAndModelLabel() async throws {
        let url = tempDBURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let chatRepo = try ChatRepository.open(at: url)
        let convo = Conversation(title: "Portafolio")
        try await chatRepo.createConversation(convo)

        var msg = ChatMessage(
            role: .assistant,
            content: "Listo el hero",
            status: .completed,
            usage: GenerationUsage(promptTokens: 1200, completionTokens: 400, totalTokens: 1600, costUSD: 0.0018),
            modelLabel: "Gemini 3 Flash"
        )
        try await chatRepo.insert(message: msg, conversationID: convo.id)
        msg.content = "Listo el hero y el footer"
        try await chatRepo.update(message: msg)

        let loaded = try await chatRepo.messages(in: convo.id)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.modelLabel, "Gemini 3 Flash")
        XCTAssertEqual(loaded.first?.usage?.costUSD ?? -1, 0.0018, accuracy: 1e-9)
        XCTAssertEqual(loaded.first?.usage?.totalTokens, 1600)
    }
}
