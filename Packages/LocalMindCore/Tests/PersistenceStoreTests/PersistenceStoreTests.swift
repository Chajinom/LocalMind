import XCTest
@testable import PersistenceStore
import CoreDomain

final class PersistenceStoreTests: XCTestCase {

    private func makeRepo() throws -> (ChatRepository, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalMindTests-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("test.sqlite")
        let repo = try ChatRepository.open(at: url)
        return (repo, dir)
    }

    func testConversationAndMessageRoundTrip() async throws {
        let (repo, dir) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conversation = Conversation(title: "Prueba")
        try await repo.createConversation(conversation)

        let message = ChatMessage(role: .user, content: "Hola mundo")
        try await repo.insert(message: message, conversationID: conversation.id)

        let conversations = try await repo.listConversations()
        XCTAssertEqual(conversations.count, 1)
        XCTAssertEqual(conversations.first?.title, "Prueba")

        let messages = try await repo.messages(in: conversation.id)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?.content, "Hola mundo")
        XCTAssertEqual(messages.first?.role, .user)
    }

    func testMessageUpdate() async throws {
        let (repo, dir) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conversation = Conversation(title: "Streaming")
        try await repo.createConversation(conversation)
        var message = ChatMessage(role: .assistant, content: "par", status: .streaming)
        try await repo.insert(message: message, conversationID: conversation.id)

        message.content = "parcial completo"
        message.thinking = "razoné así"
        message.status = .completed
        try await repo.update(message: message)

        let messages = try await repo.messages(in: conversation.id)
        XCTAssertEqual(messages.first?.content, "parcial completo")
        XCTAssertEqual(messages.first?.thinking, "razoné así")
        XCTAssertEqual(messages.first?.status, .completed)
    }

    func testDeleteConversationCascades() async throws {
        let (repo, dir) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conversation = Conversation(title: "Borrar")
        try await repo.createConversation(conversation)
        try await repo.insert(
            message: ChatMessage(role: .user, content: "x"),
            conversationID: conversation.id
        )

        try await repo.deleteConversation(id: conversation.id)
        let messages = try await repo.messages(in: conversation.id)
        XCTAssertTrue(messages.isEmpty)
    }

    func testResponseComponentsRoundTrip() async throws {
        let (repo, dir) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conversation = Conversation(title: "Componentes")
        try await repo.createConversation(conversation)
        let component = LiveResponseComponent(
            kind: .clockCard,
            props: ["timezone": "America/Bogota", "style": "digital"]
        )
        let message = ChatMessage(
            role: .assistant,
            content: "Son las 3:06 p.m.",
            responseComponents: [component]
        )
        try await repo.insert(message: message, conversationID: conversation.id)

        let messages = try await repo.messages(in: conversation.id)
        XCTAssertEqual(messages.first?.responseComponents.count, 1)
        XCTAssertEqual(messages.first?.responseComponents.first?.kind, .clockCard)
        XCTAssertEqual(messages.first?.responseComponents.first?.props["timezone"], "America/Bogota")
    }

}
