import XCTest
@testable import PersistenceStore
import CoreDomain

final class KnowledgeRepositoryTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind-knowledge-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("test.sqlite")

        try """
        # Arquitectura de LocalMind

        LocalMind usa llama.cpp con Metal para inferencia local.
        El motor se ejecuta en un proceso hijo supervisado.
        """.write(to: tempDir.appendingPathComponent("arquitectura.md"), atomically: true, encoding: .utf8)

        try """
        # Receta de pasta

        La receta de pasta requiere ajo, aceite de oliva y parmesano.
        Se cocina al dente durante 10 minutos.
        """.write(to: tempDir.appendingPathComponent("receta.md"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testIngestAndHybridSearch() async throws {
        let repo = try KnowledgeRepository.open(at: dbURL)
        let collection = try await repo.createCollection(name: "Notas", folderPath: tempDir.path)

        let stats = try await repo.ingestDirectory(tempDir, into: collection.id)
        XCTAssertEqual(stats.indexed, 2)

        // Second ingest must detect no changes via SHA-256.
        let second = try await repo.ingestDirectory(tempDir, into: collection.id)
        XCTAssertEqual(second.indexed, 0)
        XCTAssertEqual(second.unchanged, 2)

        let hits = try await repo.search(query: "inferência llama metal gpu", limit: 4)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.contains { $0.fileName == "arquitectura.md" })
    }

    func testCollectionsListing() async throws {
        let repo = try KnowledgeRepository.open(at: dbURL)
        let collection = try await repo.createCollection(name: "Docs", folderPath: tempDir.path)
        _ = try await repo.ingestDirectory(tempDir, into: collection.id)

        let collections = try await repo.listCollections()
        XCTAssertEqual(collections.count, 1)
        XCTAssertEqual(collections.first?.name, "Docs")
        XCTAssertGreaterThan(collections.first?.chunkCount ?? 0, 0)

        try await repo.deleteCollection(id: collection.id)
        let remaining = try await repo.listCollections()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testScopedSpecialistPersonasAndPortableCartridges() async throws {
        let repo = try KnowledgeRepository.open(at: dbURL)

        let swiftDir = tempDir.appendingPathComponent("swift_books")
        let medDir = tempDir.appendingPathComponent("med_books")
        try FileManager.default.createDirectory(at: swiftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: medDir, withIntermediateDirectories: true)

        try "# Concurrencia en Swift 6\nLos actores en Swift 6 aíslan el estado mutable con Sendable."
            .write(to: swiftDir.appendingPathComponent("swift6.md"), atomically: true, encoding: .utf8)
        try "# Protocolo Médico\nEn deshidratación aguda administrar sales de rehidratación oral."
            .write(to: medDir.appendingPathComponent("medicina.md"), atomically: true, encoding: .utf8)

        let swiftCol = try await repo.createCollection(name: "Swift", folderPath: swiftDir.path)
        let medCol = try await repo.createCollection(name: "Medicina", folderPath: medDir.path)
        _ = try await repo.ingestDirectory(swiftDir, into: swiftCol.id)
        _ = try await repo.ingestDirectory(medDir, into: medCol.id)

        // Save a specialized Swift Persona
        let swiftExpert = AgentPersona(
            name: "Experto en Swift",
            icon: "swift",
            systemInstructions: "Solo Swift 6",
            scopedCollectionIDs: [swiftCol.id]
        )
        try await repo.savePersona(swiftExpert)
        let personas = try await repo.listPersonas()
        XCTAssertEqual(personas.count, 2) // SuperExpert + SwiftExpert

        // Scoped search on Swift collection must NOT leak medicine hits
        let scopedSwiftHits = try await repo.search(
            query: "rehidratación oral actores Swift",
            collectionIDs: swiftExpert.scopedCollectionIDs,
            limit: 6
        )
        XCTAssertTrue(scopedSwiftHits.allSatisfy { $0.collectionID == swiftCol.id })
        XCTAssertFalse(scopedSwiftHits.contains { $0.fileName == "medicina.md" })

        // SuperExpert (empty scope) sees BOTH Swift and Medicine
        let allHits = try await repo.search(
            query: "rehidratación oral actores Swift",
            collectionIDs: AgentPersona.superExpert.scopedCollectionIDs,
            limit: 6
        )
        XCTAssertTrue(allHits.contains { $0.fileName == "swift6.md" })
        XCTAssertTrue(allHits.contains { $0.fileName == "medicina.md" })

        // Export Medicine collection as a portable `.brain.sqlite` cartridge and import into a clean DB
        let cartridgeURL = tempDir.appendingPathComponent("Medicina.brain.sqlite")
        try await repo.exportCartridge(collectionID: medCol.id, to: cartridgeURL)

        let secondMachineDB = tempDir.appendingPathComponent("second_mac.sqlite")
        let repo2 = try KnowledgeRepository.open(at: secondMachineDB)
        let importedCount = try await repo2.importCartridge(from: cartridgeURL)
        XCTAssertEqual(importedCount, 1)

        let secondHits = try await repo2.search(query: "deshidratación sales rehidratación", limit: 4)
        XCTAssertTrue(secondHits.contains { $0.fileName == "medicina.md" })
    }

    func testStarterTeamSeedingAndCustomBotFullPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("localmind-bots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let repo = try KnowledgeRepository.open(at: tempDir.appendingPathComponent("bots.sqlite"))
        try await repo.seedStarterTeamIfNeeded()
        // Calling a second time must be idempotent
        try await repo.seedStarterTeamIfNeeded()

        let seeded = try await repo.listPersonas()
        XCTAssertEqual(seeded.count, 6) // Director + 5 starter specialists
        XCTAssertEqual(seeded.first?.name, "Director")
        XCTAssertTrue(seeded.first?.isOrchestrator == true)
        XCTAssertTrue(seeded.contains(where: { $0.name == "Correo" && $0.allowedToolGroups.contains(.mail) }))
        XCTAssertTrue(seeded.contains(where: { $0.name == "Guardián" && $0.workingFolderPath == "~/Downloads" }))

        // Create a custom Bot with full metadata (e.g. Cazador de Empleo)
        let jobBot = AgentPersona(
            name: "Cazador de Empleo",
            icon: "briefcase.fill",
            tagline: "Busca vacantes remotas de Swift 6.",
            badgeLabel: "Empleo",
            accentColor: .indigo,
            isOrchestrator: false,
            isBuiltInTeam: false,
            systemInstructions: "Filtra vacantes remotas en LATAM.",
            workingFolderPath: "~/Documents/Empleos",
            allowedToolGroups: [.web, .artifacts, .files],
            scopedCollectionIDs: [],
            starterPrompts: ["Busca vacantes remotas de Swift esta semana"]
        )
        try await repo.savePersona(jobBot)

        let updated = try await repo.listPersonas()
        XCTAssertEqual(updated.count, 7)
        let loaded = try XCTUnwrap(updated.first(where: { $0.id == jobBot.id }))
        XCTAssertEqual(loaded.tagline, "Busca vacantes remotas de Swift 6.")
        XCTAssertEqual(loaded.badgeLabel, "Empleo")
        XCTAssertEqual(loaded.accentColor, .indigo)
        XCTAssertEqual(loaded.workingFolderPath, "~/Documents/Empleos")
        XCTAssertEqual(loaded.allowedToolGroups, [.web, .artifacts, .files])
        XCTAssertEqual(loaded.starterPrompts, ["Busca vacantes remotas de Swift esta semana"])

        // Deleting a custom bot works; deleting Director is ignored
        try await repo.deletePersona(id: jobBot.id)
        try await repo.deletePersona(id: AgentPersona.superExpertID)
        let afterDelete = try await repo.listPersonas()
        XCTAssertEqual(afterDelete.count, 6)
        XCTAssertTrue(afterDelete.contains(where: { $0.id == AgentPersona.superExpertID }))
    }
}
