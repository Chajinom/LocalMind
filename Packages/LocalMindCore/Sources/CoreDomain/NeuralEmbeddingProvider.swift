import Foundation

/// A neural embedding backend (e.g. EmbeddingGemma served by llama.cpp) that produces
/// semantic vectors for retrieval. Implementations live outside CoreDomain (InferenceEngine);
/// consumers (PersistenceStore repositories) depend only on this protocol so module
/// dependency direction stays clean.
public protocol NeuralEmbeddingProvider: Sendable {
    /// Output vector dimension (EmbeddingGemma = 768).
    var dimension: Int { get }

    /// Whether the backend can currently serve embeddings (model file present, server reachable or startable).
    func isUsable() async -> Bool

    /// Embeds retrieval documents. Implementations MUST apply the backend's required
    /// document prompt format (for EmbeddingGemma: `title: {title|"none"} | text: {content}`).
    func embedDocuments(_ items: [(text: String, title: String?)]) async throws -> [[Float]]

    /// Embeds a retrieval query. Implementations MUST apply the backend's required
    /// query prompt format (for EmbeddingGemma: `task: search result | query: {content}`).
    func embedQuery(_ text: String) async throws -> [Float]
}

/// Prompt formatting rules for Google's EmbeddingGemma, as published in its model card.
/// Keeping them pure and static makes them trivially testable.
public enum EmbeddingGemmaPrompts {
    /// Retrieval query side. The default task description is `search result`.
    public static func query(_ content: String, task: String = "search result") -> String {
        "task: \(task) | query: \(content)"
    }

    /// Retrieval document side. A real title measurably improves retrieval quality;
    /// pass nil when unknown and the required literal `none` is used.
    public static func document(_ content: String, title: String? = nil) -> String {
        "title: \(title ?? "none") | text: \(content)"
    }
}
