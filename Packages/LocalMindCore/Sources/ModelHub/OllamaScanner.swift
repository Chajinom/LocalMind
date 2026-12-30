import Foundation
import CoreDomain
import InferenceEngine

/// Discovers GGUF blobs already present in `~/.ollama/models` without copying a single byte.
public struct OllamaScanner: Sendable {

    public let ollamaHome: URL

    public init(ollamaHome: URL? = nil) {
        self.ollamaHome = ollamaHome
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".ollama")
    }

    public func scan() -> [LocalModel] {
        let manifestsRoot = ollamaHome
            .appendingPathComponent("models/manifests/registry.ollama.ai/library")
        let blobsRoot = ollamaHome.appendingPathComponent("models/blobs")
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: manifestsRoot.path) else { return [] }

        var models: [LocalModel] = []
        let profile = HardwareProfile.detect()

        guard let modelDirs = try? fileManager.contentsOfDirectory(
            at: manifestsRoot,
            includingPropertiesForKeys: nil
        ) else { return [] }

        for modelDir in modelDirs {
            let modelName = modelDir.lastPathComponent
            guard let tagFiles = try? fileManager.contentsOfDirectory(
                at: modelDir,
                includingPropertiesForKeys: nil
            ) else { continue }

            for tagFile in tagFiles {
                let tag = tagFile.lastPathComponent
                guard
                    let data = try? Data(contentsOf: tagFile),
                    let manifest = try? JSONDecoder().decode(OllamaManifest.self, from: data),
                    let modelLayer = manifest.layers.first(where: {
                        $0.mediaType == "application/vnd.ollama.image.model"
                    }),
                    let digest = modelLayer.digest.components(separatedBy: ":").last
                else { continue }

                let blobURL = blobsRoot.appendingPathComponent("sha256-\(digest)")
                guard fileManager.fileExists(atPath: blobURL.path) else { continue }

                let size = (try? fileManager.attributesOfItem(atPath: blobURL.path)[.size] as? Int64)
                    ?? modelLayer.size ?? 0

                var metadata = (try? GGUFInspector().inspect(url: blobURL)) ?? GGUFMetadata()
                metadata.isMultimodal = metadata.isMultimodal
                    || modelName.lowercased().contains("vl")
                    || modelName.lowercased().contains("vision")
                    || modelName.hasPrefix("gemma")

                let mmproj = findLayerBlob(mediaType: "application/vnd.ollama.image.projector", manifest: manifest, blobsRoot: blobsRoot)
                let draft = findLayerBlob(mediaType: "application/vnd.ollama.image.draft", manifest: manifest, blobsRoot: blobsRoot)
                let family = architectureFamily(for: metadata.architecture, name: metadata.name ?? modelName)

                models.append(
                    LocalModel(
                        displayName: "\(modelName):\(tag)",
                        registryTag: "\(modelName):\(tag)",
                        fileURL: blobURL,
                        fileSizeBytes: size,
                        architecture: family,
                        source: .localOllama,
                        estimatedVRAMBytes: size,
                        hardwareFit: profile.fit(for: size),
                        isMultimodal: mmproj != nil || metadata.isMultimodal,
                        mmprojURL: mmproj,
                        draftModelURL: draft,
                        parameterCount: metadata.parameterCount,
                        quantization: metadata.quantizationLabel,
                        contextLength: metadata.contextLength
                    )
                )
            }
        }
        return models.sorted { $0.displayName < $1.displayName }
    }

    private func findLayerBlob(mediaType: String, manifest: OllamaManifest, blobsRoot: URL) -> URL? {
        guard let layer = manifest.layers.first(where: { $0.mediaType == mediaType }),
              let digest = layer.digest.components(separatedBy: ":").last else { return nil }
        let url = blobsRoot.appendingPathComponent("sha256-\(digest)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

public struct OllamaManifest: Codable, Sendable {
    public struct Layer: Codable, Sendable {
        public let mediaType: String
        public let digest: String
        public let size: Int64?
    }
    public let layers: [Layer]
}
