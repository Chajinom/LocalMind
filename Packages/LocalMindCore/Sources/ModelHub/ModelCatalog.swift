import Foundation
import CoreDomain
import InferenceEngine

/// Orchestrates model discovery across local folders (Ollama, LM Studio) and remote registries.
public actor ModelCatalog {

    private let scanner: OllamaScanner
    private let inspector = GGUFInspector()
    private let registryClient = OllamaRegistryClient()
    private let hfClient = HuggingFaceClient()
    public private(set) var models: [LocalModel] = []

    public init() {
        self.scanner = OllamaScanner()
    }

    /// Re-scans all local model sources and re-evaluates hardware fit.
    @discardableResult
    public func refreshLocalModels() async -> [LocalModel] {
        let profile = HardwareProfile.detect()
        var found = scanner.scan()

        // Re-evaluate fit against the live hardware profile.
        found = found.map { model in
            var copy = model
            copy.hardwareFit = profile.fit(for: model.fileSizeBytes)
            return copy
        }

        // Scan LocalMind's own downloaded models directory (`~/Library/Application Support/LocalMind/models`).
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let ownModelsDir = appSupport.appendingPathComponent("LocalMind/models")
            if let downloaded = scanFlatGGUFDirectory(ownModelsDir, source: .downloadedOllamaRegistry, profile: profile) {
                for model in downloaded where !found.contains(where: { $0.fileURL == model.fileURL }) {
                    found.append(model)
                }
            }
        }

        // Also scan LM Studio's flat model directory, if present.
        let lmStudio = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".lmstudio/models")
        if let discovered = scanFlatGGUFDirectory(lmStudio, source: .localLMStudio, profile: profile) {
            for model in discovered where !found.contains(where: { $0.fileURL == model.fileURL }) {
                found.append(model)
            }
        }

        models = found
        return found
    }

    /// Scans a directory tree for `.gguf` files (LM Studio layout: publisher/model/file.gguf).
    private func scanFlatGGUFDirectory(
        _ root: URL,
        source: ModelSource,
        profile: HardwareProfile
    ) -> [LocalModel]? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return nil }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var results: [LocalModel] = []
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "gguf" else { continue }
            // The embeddings/ subdirectory is reserved for embedding-only models
            // (EmbeddingGemma) managed by EmbeddingService — never chat candidates.
            if url.pathComponents.contains("embeddings") { continue }
            let lowerName = url.lastPathComponent.lowercased()
            if lowerName.hasSuffix(".mmproj.gguf") || lowerName.contains("mmproj") || lowerName.hasSuffix(".draft.gguf") {
                continue
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let metadata = (try? inspector.inspect(url: url)) ?? GGUFMetadata()
            // Embedding-only models (e.g. EmbeddingGemma) cannot chat; they power the RAG
            // pipeline via EmbeddingService, so they must not appear as selectable LLMs.
            if metadata.architecture?.lowercased().contains("embedding") == true { continue }
            let baseName = url.deletingPathExtension().lastPathComponent
            let family = architectureFamily(for: metadata.architecture, name: metadata.name ?? baseName)
            let companionMMProj = url.deletingPathExtension().appendingPathExtension("mmproj.gguf")
            let mmprojURL = fileManager.fileExists(atPath: companionMMProj.path) ? companionMMProj : nil
            let companionDraft = url.deletingPathExtension().appendingPathExtension("draft.gguf")
            let draftURL = fileManager.fileExists(atPath: companionDraft.path) ? companionDraft : nil
            results.append(
                LocalModel(
                    displayName: baseName,
                    fileURL: url,
                    fileSizeBytes: size,
                    architecture: family,
                    source: source,
                    estimatedVRAMBytes: size,
                    hardwareFit: profile.fit(for: size),
                    isMultimodal: mmprojURL != nil || metadata.isMultimodal,
                    mmprojURL: mmprojURL,
                    draftModelURL: draftURL,
                    parameterCount: metadata.parameterCount,
                    quantization: metadata.quantizationLabel,
                    contextLength: metadata.contextLength
                )
            )
        }
        return results.isEmpty ? nil : results
    }

    /// Registers a freshly downloaded file into the catalog.
    public func register(fileURL: URL, source: ModelSource, registryTag: String? = nil) -> LocalModel {
        let profile = HardwareProfile.detect()
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        let metadata = (try? inspector.inspect(url: fileURL)) ?? GGUFMetadata()
        let family = architectureFamily(
            for: metadata.architecture,
            name: metadata.name ?? fileURL.deletingPathExtension().lastPathComponent
        )
        let companionMMProj = fileURL
            .deletingPathExtension()
            .appendingPathExtension("mmproj.gguf")
        let mmprojURL = FileManager.default.fileExists(atPath: companionMMProj.path) ? companionMMProj : nil
        let companionDraft = fileURL
            .deletingPathExtension()
            .appendingPathExtension("draft.gguf")
        let draftURL = FileManager.default.fileExists(atPath: companionDraft.path) ? companionDraft : nil

        let model = LocalModel(
            displayName: registryTag ?? metadata.name ?? fileURL.deletingPathExtension().lastPathComponent,
            registryTag: registryTag,
            fileURL: fileURL,
            fileSizeBytes: size,
            architecture: family,
            source: source,
            estimatedVRAMBytes: size,
            hardwareFit: profile.fit(for: size),
            isMultimodal: mmprojURL != nil || metadata.isMultimodal,
            mmprojURL: mmprojURL,
            draftModelURL: draftURL,
            parameterCount: metadata.parameterCount,
            quantization: metadata.quantizationLabel,
            contextLength: metadata.contextLength
        )
        if !models.contains(where: { $0.fileURL == fileURL }) {
            models.append(model)
        }
        return model
    }

    /// Removes a model from disk when owned by LocalMind (or unlinks an Ollama tag / external GGUF safely).
    public func removeModelFromDisk(_ model: LocalModel) throws {
        let fm = FileManager.default
        switch model.source {
        case .downloadedOllamaRegistry, .downloadedHuggingFace:
            if fm.fileExists(atPath: model.fileURL.path) {
                try fm.removeItem(at: model.fileURL)
            }
            if let mmproj = model.mmprojURL, fm.fileExists(atPath: mmproj.path) {
                try? fm.removeItem(at: mmproj)
            }
            if let draft = model.draftModelURL, fm.fileExists(atPath: draft.path) {
                try? fm.removeItem(at: draft)
            }
        case .localOllama:
            // Remove the Ollama tag manifest; remove its blob only if no other manifest still references it.
            if let tag = model.registryTag {
                let parts = tag.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    let manifestURL = fm.homeDirectoryForCurrentUser
                        .appendingPathComponent(".ollama/models/manifests/registry.ollama.ai/library/\(parts[0])/\(parts[1])")
                    try? fm.removeItem(at: manifestURL)
                }
            }
            let remaining = OllamaScanner().scan()
            if !remaining.contains(where: { $0.fileURL == model.fileURL }),
               fm.fileExists(atPath: model.fileURL.path) {
                try? fm.removeItem(at: model.fileURL)
            }
            if let mmproj = model.mmprojURL,
               !remaining.contains(where: { $0.mmprojURL == mmproj }),
               fm.fileExists(atPath: mmproj.path) {
                try? fm.removeItem(at: mmproj)
            }
        case .importedFile, .localLMStudio, .cloudOpenRouter:
            // External user/USB files and cloud models are only unlinked from LocalMind's catalog so we never destroy USB backups.
            break
        }
        models.removeAll { $0.id == model.id || $0.fileURL == model.fileURL }
    }
}
