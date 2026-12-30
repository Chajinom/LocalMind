// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LocalMindCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CoreDomain", targets: ["CoreDomain"]),
        .library(name: "PersistenceStore", targets: ["PersistenceStore"]),
        .library(name: "InferenceEngine", targets: ["InferenceEngine"]),
        .library(name: "ModelHub", targets: ["ModelHub"]),
        .library(name: "MemorySystem", targets: ["MemorySystem"]),
        .library(name: "AgentHarness", targets: ["AgentHarness"]),
    ],
    targets: [
        .target(name: "CoreDomain"),
        .target(
            name: "PersistenceStore",
            dependencies: ["CoreDomain"]
        ),
        .target(
            name: "InferenceEngine",
            dependencies: ["CoreDomain"]
        ),
        .target(
            name: "ModelHub",
            dependencies: ["CoreDomain", "InferenceEngine"]
        ),
        .target(
            name: "MemorySystem",
            dependencies: ["CoreDomain", "PersistenceStore"]
        ),
        .target(
            name: "AgentHarness",
            dependencies: ["CoreDomain", "InferenceEngine", "MemorySystem", "PersistenceStore"]
        ),
        .testTarget(name: "CoreDomainTests", dependencies: ["CoreDomain"]),
        .testTarget(name: "PersistenceStoreTests", dependencies: ["PersistenceStore", "InferenceEngine"]),
        .testTarget(name: "InferenceEngineTests", dependencies: ["InferenceEngine"]),
        .testTarget(name: "ModelHubTests", dependencies: ["ModelHub"]),
        .testTarget(name: "MemorySystemTests", dependencies: ["MemorySystem", "PersistenceStore", "CoreDomain"]),
        .testTarget(name: "AgentHarnessTests", dependencies: ["AgentHarness", "MemorySystem", "PersistenceStore", "CoreDomain", "InferenceEngine"]),
        .testTarget(name: "KnowledgeTests", dependencies: ["PersistenceStore", "CoreDomain"]),
    ],
    swiftLanguageModes: [.v6]
)
