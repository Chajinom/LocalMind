import Foundation
import SwiftUI
import AppKit
import CoreDomain
import PersistenceStore
import InferenceEngine
import ModelHub
import MemorySystem
import AgentHarness

enum EngineStatus: Equatable {
    case stopped
    case starting
    case ready
    case failed(String)
}

@Observable
@MainActor
final class AppState {
    // MARK: - Published surface
    var conversations: [Conversation] = []
    var selectedConversationID: UUID?
    var messages: [ChatMessage] = []
    var models: [LocalModel] = []
    var activeModel: LocalModel?
    var engineStatus: EngineStatus = .stopped
    var engineError: String?
    var isGenerating = false
    var tokensPerSecond: Double?
    var sidebarSection: SidebarSection = .chats
    var downloadTasks: [DownloadTask] = []
    var hardwareProfile = HardwareProfile.detect()
    var hardwareSimulation: HardwareSimulationPreset = .actualMac
    var liveDirectoryModels: [RecommendedModelSpec] = HardwareAdvisor.catalog
    var isFetchingLiveDirectory = false
    var agentModeEnabled = true
    var preferences: GenerationPreferences = GenerationPreferences.load() {
        didSet { preferences.save() }
    }

    var effectiveHardwareProfile: HardwareProfile {
        hardwareSimulation.resolve(actual: hardwareProfile)
    }
    var memories: [MemoryItem] = []
    var knowledgeCollections: [KnowledgeCollection] = []
    var personas: [AgentPersona] = AgentPersona.starterTeam
    var activePersona: AgentPersona = .director
    var showCreateBotSheet = false
    var botBeingEdited: AgentPersona? = nil
    var workflows: [WorkflowDefinition] = []
    var runningWorkflowIDs: Set<UUID> = []
    var workflowLiveStatus: [UUID: String] = [:]
    var codeWorkspacePath: String? = UserDefaults.standard.string(forKey: "localmind.codeWorkspacePath")
    var codeAutopilotEnabled: Bool = UserDefaults.standard.bool(forKey: "localmind.codeAutopilotEnabled") {
        didSet {
            UserDefaults.standard.set(codeAutopilotEnabled, forKey: "localmind.codeAutopilotEnabled")
        }
    }
    var pendingAttachments: [ChatAttachment] = []
    var indexingProgress: IndexingProgress?
    let macMonitor = MacAwarenessMonitor()

    // MARK: - Skills (SKILL.md), Context Ring & Command Palette
    var installedSkills: [ForgedSkillManifest] = []
    var activeSkillSlugsByConversation: [UUID: Set<String>] = [:]
    var draftSkillSlugs: Set<String> = []
    var isCompactingConversation = false
    var showCommandPalette = false
    var lastTurnTTFTMs: Int? = nil

    var activeSkillSlugsForCurrentChat: Set<String> {
        if let id = selectedConversationID {
            return activeSkillSlugsByConversation[id] ?? []
        }
        return draftSkillSlugs
    }

    var activeContextWindowTokens: Int {
        if let model = activeModel {
            if model.isCloud {
                return max(8_192, model.contextLength ?? 128_000)
            }
            return LlamaServerSupervisor.unifiedContextPoolTokens(
                for: model,
                profile: effectiveHardwareProfile,
                requestedOverride: nil
            )
        }
        return 128_000
    }

    var estimatedUsedContextTokens: Int {
        // Prefer real server-reported token count from the most recent completed assistant turn when available
        if let lastAssistant = messages.last(where: { $0.role == .assistant && $0.status == .completed }),
           let usage = lastAssistant.usage,
           usage.promptTokens > 0 {
            let trailingMessages = messages.drop(while: { $0.id != lastAssistant.id }).dropFirst()
            let trailingChars = trailingMessages.reduce(0) { $0 + $1.content.count }
            return usage.promptTokens + usage.completionTokens + Int(Double(trailingChars) / 3.8)
        }
        let totalChars = messages.reduce(0) { partial, msg in
            let stepChars = msg.agentSteps.reduce(0) { $0 + ($1.output?.count ?? 0) / 4 }
            return partial + msg.content.count + (msg.thinking?.count ?? 0) / 4 + stepChars
        }
        let baseOverhead = messages.isEmpty ? 0 : 1_200
        return baseOverhead + Int(Double(totalChars) / 3.8)
    }

    var contextUsageFraction: Double {
        let window = Double(max(1, activeContextWindowTokens))
        return min(1.0, Double(estimatedUsedContextTokens) / window)
    }

    // MARK: - OpenRouter Cloud & Cost Tracking
    var hasOpenRouterKey = false
    var cloudUsageSummary: CloudUsageSummary = .empty
    var sessionCloudCostUSD: Double = 0
    var lastTurnCostUSD: Double? = nil
    var openRouterCredits: OpenRouterCreditsInfo? = nil
    var openRouterStatusMessage: String? = nil
    var isCheckingOpenRouter = false

    var isActiveModelCloud: Bool {
        activeModel?.isCloud == true
    }

    var allCloudSpecs: [CloudModelSpec] {
        let hidden = Set(preferences.hiddenCuratedCloudModelIDs.map { $0.lowercased() })
        var seen = Set<String>()
        var combined: [CloudModelSpec] = []
        for spec in OpenRouterCatalog.curatedModels where !hidden.contains(spec.id.lowercased()) {
            if seen.insert(spec.id.lowercased()).inserted {
                combined.append(spec)
            }
        }
        for spec in preferences.customCloudModels {
            if seen.insert(spec.id.lowercased()).inserted {
                combined.append(spec)
            }
        }
        return combined
    }

    var availableCloudModels: [LocalModel] {
        guard preferences.openRouterEnabled, hasOpenRouterKey else { return [] }
        let enabledSet = Set(preferences.enabledCloudModelIDs.map { $0.lowercased() })
        return allCloudSpecs
            .filter { enabledSet.contains($0.id.lowercased()) }
            .map { $0.toLocalModel() }
    }

    var isOverMonthlyCloudBudget: Bool {
        preferences.monthlyCloudBudgetWarningUSD > 0
            && cloudUsageSummary.monthUSD >= preferences.monthlyCloudBudgetWarningUSD
    }

    var latestMacContext: MacContextSnapshot? {
        macMonitor.latestSnapshot
    }

    // MARK: - Wiring
    private static let openRouterKeyAccount = "openrouter_api_key"
    private var chatRepo: ChatRepository?
    private var modelRepo: ModelRepository?
    private var memoryRepo: MemoryRepository?
    private var knowledgeRepo: KnowledgeRepository?
    private var workflowRepo: WorkflowRepository?
    private var cloudUsageRepo: CloudUsageRepository?
    private var automationSchedulerTask: Task<Void, Never>?
    private var memoryCoordinator: MemoryCoordinator?
    private var catalog = ModelCatalog()
    private let liveDirectory = LiveModelDirectory()
    private var engine: HybridLLMEngine?
    private var agentLoop: AgentLoopActor?
    private let interactionBroker = InteractionBroker()
    private var generationTask: Task<Void, Never>?
    private var activeDownloadHandles: [UUID: Task<Void, Never>] = [:]

    // MARK: - Paths
    let supportDirectory: URL
    let modelsDirectory: URL
    let socketPath: String
    let databaseURL: URL

    init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!.appendingPathComponent("LocalMind")
        supportDirectory = support
        modelsDirectory = support.appendingPathComponent("models")
        socketPath = support.appendingPathComponent("run/engine.sock").path
        databaseURL = support.appendingPathComponent("localmind.sqlite")
    }

    var llamaServerBinary: URL? {
        let fileManager = FileManager.default
        let candidates: [URL?] = [
            ProcessInfo.processInfo.environment["LOCALMIND_LLAMA_SERVER"]
                .map { URL(fileURLWithPath: $0) },
            Bundle.main.resourceURL?
                .appendingPathComponent("engine/bin/llama-server"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Scripts/bin/llama-server"),
            URL(fileURLWithPath: "/opt/homebrew/bin/llama-server"),
            URL(fileURLWithPath: "/usr/local/bin/llama-server"),
        ]
        return candidates.lazy
            .compactMap { $0 }
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    // MARK: - Boot

    func boot() async {
        do {
            chatRepo = try ChatRepository.open(at: databaseURL)
            modelRepo = try ModelRepository.open(at: databaseURL)
            let memRepo = try MemoryRepository.open(at: databaseURL)
            memoryRepo = memRepo
            memoryCoordinator = MemoryCoordinator(repository: memRepo)
            knowledgeRepo = try KnowledgeRepository.open(at: databaseURL)
            let wfRepo = try WorkflowRepository.open(at: databaseURL)
            workflowRepo = wfRepo
            try? await wfRepo.seedBuiltInWorkflowsIfNeeded()
            cloudUsageRepo = try CloudUsageRepository.open(at: databaseURL)
        } catch {
            engineError = error.localizedDescription
        }
        await refreshModels()
        await reloadConversations()
        await refreshMemories()
        await refreshKnowledge()
        try? await knowledgeRepo?.seedStarterTeamIfNeeded()
        await refreshPersonas()
        await refreshWorkflows()
        await refreshCloudUsage()
        loadActiveSkillsMap()
        refreshInstalledSkills()
        startAutomationScheduler()
        Task { await refreshLiveDirectory(query: nil) }

        let savedOpenRouterKey = KeychainSecretStore.load(account: Self.openRouterKeyAccount) ?? ""
        hasOpenRouterKey = !savedOpenRouterKey.isEmpty
        let localLlama = llamaServerBinary.map { LlamaEngine(binaryURL: $0, socketPath: socketPath) }
        let cloudEngine = OpenRouterEngine(apiKey: savedOpenRouterKey)
        let hybrid = HybridLLMEngine(localEngine: localLlama, cloudEngine: cloudEngine)
        engine = hybrid
        agentLoop = AgentLoopActor(
            engine: hybrid,
            broker: interactionBroker,
            memoryCoordinator: memoryCoordinator,
            knowledgeRepository: knowledgeRepo,
            workflowRepository: workflowRepo
        )

        if let binary = llamaServerBinary {
            // Neural embeddings (EmbeddingGemma): lazy supervised subprocess on its own socket.
            // Only wired when the model file is present; without it the repos keep their
            // zero-cost lexical embeddings untouched.
            let embedModelPath = ProcessInfo.processInfo.environment["LOCALMIND_EMBED_MODEL"]
                ?? modelsDirectory.appendingPathComponent("embeddings/embeddinggemma-300M-Q8_0.gguf").path
            if FileManager.default.fileExists(atPath: embedModelPath) {
                let embedSocket = supportDirectory.appendingPathComponent("run/embed.sock").path
                let embeddingService = EmbeddingService(
                    binaryURL: binary,
                    socketPath: embedSocket,
                    modelURL: URL(fileURLWithPath: embedModelPath)
                )
                Task {
                    await memoryRepo?.setNeuralEmbedder(embeddingService)
                    await knowledgeRepo?.setNeuralEmbedder(embeddingService)
                    // One-time migration of legacy 384-dim lexical vectors (idempotent).
                    if let memRepo = memoryRepo,
                       let legacy = try? await memRepo.countLegacyEmbeddings(), legacy > 0 {
                        _ = try? await memRepo.reembedAllWithNeural()
                    }
                    if let knowledgeRepo,
                       let legacy = try? await knowledgeRepo.countLegacyEmbeddings(), legacy > 0 {
                        _ = try? await knowledgeRepo.reembedAllWithNeural()
                    }
                }
            }
        }
        // Auto-load the best-fitting local model so the app "just works" (local-first).
        if activeModel == nil,
           let best = models.first(where: { $0.hardwareFit == .comfortable })
                   ?? models.first(where: { $0.hardwareFit == .tight })
                   ?? models.first
                   ?? availableCloudModels.first {
            await selectModel(best)
        }
    }

    func shutdown() async {
        await engine?.stop()
    }

    // MARK: - Models

    func refreshModels() async {
        var discovered = await catalog.refreshLocalModels()
        // Re-attach previously imported external/USB `.gguf` files that still exist on disk
        let persisted = (try? await modelRepo?.all()) ?? []
        for saved in persisted where saved.source == .importedFile {
            if FileManager.default.fileExists(atPath: saved.fileURL.path),
               !discovered.contains(where: { $0.fileURL == saved.fileURL }) {
                var copy = saved
                copy.hardwareFit = hardwareProfile.fit(for: saved.fileSizeBytes)
                discovered.append(copy)
            }
        }
        for model in discovered {
            try? await modelRepo?.upsert(model)
        }
        models = discovered
    }

    func importLocalGGUF(from fileURL: URL) async {
        let model = await catalog.register(fileURL: fileURL, source: .importedFile)
        try? await modelRepo?.upsert(model)
        await refreshModels()
        if activeModel == nil {
            await selectModel(model)
        }
    }

    func deleteModel(_ model: LocalModel) async {
        if activeModel?.id == model.id || activeModel?.fileURL == model.fileURL {
            await engine?.stop()
            activeModel = nil
            engineStatus = .stopped
        }
        do {
            try await catalog.removeModelFromDisk(model)
            try? await modelRepo?.delete(id: model.id)
            await refreshModels()
            if activeModel == nil,
               let fallback = models.first(where: { $0.hardwareFit == .comfortable })
                           ?? models.first(where: { $0.hardwareFit == .tight })
                           ?? models.first {
                await selectModel(fallback)
            }
        } catch {
            engineError = error.localizedDescription
        }
    }

    func revealModelInFinder(_ model: LocalModel) {
        NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
    }

    func refreshLiveDirectory(query: String?) async {
        isFetchingLiveDirectory = true
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fetched: [RecommendedModelSpec]
        if q.isEmpty {
            fetched = await liveDirectory.fetchFeaturedCatalog()
        } else {
            fetched = await liveDirectory.searchLive(query: q)
        }
        if !fetched.isEmpty || !q.isEmpty {
            liveDirectoryModels = fetched
        }
        isFetchingLiveDirectory = false
    }

    func selectModel(_ model: LocalModel) async {
        guard let engine else {
            engineStatus = .failed("Motor de IA no inicializado")
            return
        }
        engineStatus = .starting
        engineError = nil
        do {
            try await engine.start(
                with: model,
                preferredContextTokens: preferences.contextWindowTier.explicitTokens
            )
            activeModel = model
            engineStatus = .ready
        } catch {
            engineStatus = .failed(error.localizedDescription)
            engineError = error.localizedDescription
        }
    }

    // MARK: - OpenRouter Cloud & Cost Management

    func saveOpenRouterAPIKey(_ rawKey: String) async {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try KeychainSecretStore.save(account: Self.openRouterKeyAccount, secret: trimmed)
            hasOpenRouterKey = !trimmed.isEmpty
            await engine?.setOpenRouterAPIKey(trimmed)
            openRouterStatusMessage = trimmed.isEmpty
                ? "API Key eliminada del Llavero."
                : "API Key guardada en el Llavero de macOS."
            if !trimmed.isEmpty {
                await refreshOpenRouterCredits()
            } else {
                openRouterCredits = nil
            }
        } catch {
            openRouterStatusMessage = error.localizedDescription
        }
    }

    func clearOpenRouterAPIKey() async {
        KeychainSecretStore.delete(account: Self.openRouterKeyAccount)
        hasOpenRouterKey = false
        openRouterCredits = nil
        openRouterStatusMessage = "API Key eliminada."
        await engine?.setOpenRouterAPIKey("")
        if activeModel?.isCloud == true {
            await engine?.stop()
            activeModel = nil
            engineStatus = .stopped
            if let fallback = models.first(where: { $0.hardwareFit == .comfortable }) ?? models.first {
                await selectModel(fallback)
            }
        }
    }

    func refreshOpenRouterCredits() async {
        guard let key = KeychainSecretStore.load(account: Self.openRouterKeyAccount), !key.isEmpty else {
            openRouterCredits = nil
            openRouterStatusMessage = "Guarda primero tu API Key de OpenRouter."
            return
        }
        isCheckingOpenRouter = true
        defer { isCheckingOpenRouter = false }
        do {
            let credits = try await OpenRouterEngine.fetchCredits(apiKey: key)
            openRouterCredits = credits
            openRouterStatusMessage = "Conectado · Saldo disponible: \(CloudCostFormatter.formatUSD(credits.remainingUSD))"
        } catch {
            openRouterStatusMessage = error.localizedDescription
        }
    }

    func toggleCloudModel(_ modelID: String) {
        if let idx = preferences.enabledCloudModelIDs.firstIndex(where: { $0.caseInsensitiveCompare(modelID) == .orderedSame }) {
            preferences.enabledCloudModelIDs.remove(at: idx)
        } else {
            preferences.enabledCloudModelIDs.append(modelID)
        }
    }

    func addCustomCloudModel(modelID: String) async -> String? {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("/") else {
            return "Usa el formato proveedor/modelo (ej. google/gemini-3-flash-preview)."
        }
        if OpenRouterCatalog.curatedModels.contains(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            preferences.hiddenCuratedCloudModelIDs.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            if !preferences.enabledCloudModelIDs.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                preferences.enabledCloudModelIDs.append(trimmed)
            }
            return nil
        }
        if allCloudSpecs.contains(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            if !preferences.enabledCloudModelIDs.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                preferences.enabledCloudModelIDs.append(trimmed)
            }
            return nil
        }
        let fetched = (try? await OpenRouterEngine.fetchModelSpec(modelID: trimmed))
        let spec = fetched ?? CloudModelSpec(
            id: trimmed,
            displayName: trimmed.split(separator: "/").last.map(String.init) ?? trimmed,
            providerName: trimmed.split(separator: "/").first.map { String($0).capitalized } ?? "OpenRouter",
            summary: "Modelo personalizado de OpenRouter",
            promptPricePerMillion: 0,
            completionPricePerMillion: 0
        )
        preferences.customCloudModels.append(spec)
        if !preferences.enabledCloudModelIDs.contains(where: { $0.caseInsensitiveCompare(spec.id) == .orderedSame }) {
            preferences.enabledCloudModelIDs.append(spec.id)
        }
        return nil
    }

    func removeCloudModel(_ modelID: String) {
        preferences.customCloudModels.removeAll { $0.id.caseInsensitiveCompare(modelID) == .orderedSame }
        preferences.enabledCloudModelIDs.removeAll { $0.caseInsensitiveCompare(modelID) == .orderedSame }
        if OpenRouterCatalog.curatedModels.contains(where: { $0.id.caseInsensitiveCompare(modelID) == .orderedSame }),
           !preferences.hiddenCuratedCloudModelIDs.contains(where: { $0.caseInsensitiveCompare(modelID) == .orderedSame }) {
            preferences.hiddenCuratedCloudModelIDs.append(modelID)
        }
        if activeModel?.isCloud == true,
           activeModel?.registryTag?.caseInsensitiveCompare(modelID) == .orderedSame {
            activeModel = models.first
        }
    }

    func restoreDefaultCloudModels() {
        preferences.hiddenCuratedCloudModelIDs.removeAll()
    }

    func refreshCloudUsage() async {
        cloudUsageSummary = (try? await cloudUsageRepo?.summary()) ?? .empty
    }

    func clearCloudUsageHistory() async {
        try? await cloudUsageRepo?.clearAll()
        sessionCloudCostUSD = 0
        lastTurnCostUSD = nil
        await refreshCloudUsage()
    }

    func applyContextWindowTier(_ tier: ContextWindowTier) async {
        guard preferences.contextWindowTier != tier else { return }
        preferences.contextWindowTier = tier
        if let current = activeModel, !isGenerating {
            await selectModel(current)
        }
    }

    func shortName(for model: LocalModel) -> String {
        preferences.resolvedTitle(for: model)
    }

    func iconName(for model: LocalModel) -> String {
        preferences.resolvedIcon(for: model)
    }

    func setModelAppearance(for model: LocalModel, alias: String, icon: String) {
        let key = model.customizationKey
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedAlias.isEmpty || trimmedAlias == model.defaultShortName {
            preferences.modelAliases.removeValue(forKey: key)
        } else {
            preferences.modelAliases[key] = trimmedAlias
        }
        let trimmedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedIcon.isEmpty || trimmedIcon == model.defaultSymbolName {
            preferences.modelIcons.removeValue(forKey: key)
        } else {
            preferences.modelIcons[key] = trimmedIcon
        }
    }

    func downloadFromOllama(tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts[0]
        let version = parts.count > 1 ? parts[1] : "latest"
        let fullLabel = "\(name):\(version)"

        // Remove any previous failed entry for the same tag; ignore if already actively downloading
        if downloadTasks.contains(where: { $0.label.caseInsensitiveCompare(fullLabel) == .orderedSame && $0.errorMessage == nil }) {
            return
        }
        downloadTasks.removeAll { $0.label.caseInsensitiveCompare(fullLabel) == .orderedSame }

        let taskID = UUID()
        let task = DownloadTask(
            id: taskID,
            label: fullLabel,
            fraction: 0,
            bytesWritten: 0,
            totalBytes: 0,
            bytesPerSecond: 0,
            phase: "Iniciando…"
        )
        downloadTasks.insert(task, at: 0)

        let handle = Task { [weak self] in
            guard let self else { return }
            let client = OllamaRegistryClient()
            do {
                let url = try await client.downloadModel(
                    name: name,
                    tag: version,
                    into: modelsDirectory
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.updateDownload(id: taskID, progress: progress)
                    }
                }
                let registered = await self.catalog.register(
                    fileURL: url,
                    source: .downloadedOllamaRegistry,
                    registryTag: fullLabel
                )
                try? await self.modelRepo?.upsert(registered)
                var refreshed = await self.catalog.refreshLocalModels()
                if let idx = refreshed.firstIndex(where: { $0.fileURL == url }) {
                    refreshed[idx].displayName = fullLabel
                    refreshed[idx].registryTag = fullLabel
                } else {
                    refreshed.insert(registered, at: 0)
                }
                self.models = refreshed
                self.activeDownloadHandles.removeValue(forKey: taskID)
                self.removeDownload(id: taskID)

                // Auto-activate immediately if this Mac didn't have an active model yet!
                if self.activeModel == nil,
                   let readyModel = self.models.first(where: { $0.fileURL == url }) {
                    await self.selectModel(readyModel)
                }
            } catch RegistryError.cancelled {
                self.activeDownloadHandles.removeValue(forKey: taskID)
                self.removeDownload(id: taskID)
            } catch is CancellationError {
                self.activeDownloadHandles.removeValue(forKey: taskID)
                self.removeDownload(id: taskID)
            } catch {
                self.activeDownloadHandles.removeValue(forKey: taskID)
                self.failDownload(id: taskID, message: error.localizedDescription)
                self.engineError = error.localizedDescription
            }
        }
        activeDownloadHandles[taskID] = handle
    }

    func cancelDownload(id: UUID) {
        activeDownloadHandles[id]?.cancel()
        activeDownloadHandles.removeValue(forKey: id)
        removeDownload(id: id)
    }

    func dismissDownload(id: UUID) {
        removeDownload(id: id)
    }

    private func updateDownload(id: UUID, progress: DownloadProgress) {
        if let index = downloadTasks.firstIndex(where: { $0.id == id }) {
            downloadTasks[index].fraction = progress.fraction
            downloadTasks[index].bytesWritten = progress.bytesWritten
            downloadTasks[index].totalBytes = progress.totalBytes
            downloadTasks[index].bytesPerSecond = progress.bytesPerSecond
            downloadTasks[index].phase = progress.phase
        }
    }

    private func failDownload(id: UUID, message: String) {
        if let index = downloadTasks.firstIndex(where: { $0.id == id }) {
            downloadTasks[index].errorMessage = message
            downloadTasks[index].phase = "Error"
        }
    }

    private func removeDownload(id: UUID) {
        downloadTasks.removeAll { $0.id == id }
    }

    // MARK: - Conversations

    var selectedConversation: Conversation? {
        guard let id = selectedConversationID else { return nil }
        return conversations.first { $0.id == id }
    }

    func reloadConversations() async {
        conversations = (try? await chatRepo?.listConversations()) ?? []
        if selectedConversationID == nil { selectedConversationID = conversations.first?.id }
        await loadSelectedMessages()
    }

    func newConversation(stayInCurrentSection: Bool = false) async {
        let conversation = Conversation(title: String(localized: "chat.untitled"))
        try? await chatRepo?.createConversation(conversation)
        conversations.insert(conversation, at: 0)
        selectedConversationID = conversation.id
        if !stayInCurrentSection {
            sidebarSection = .chats
        }
        messages = []
    }

    func selectConversation(_ id: UUID) async {
        selectedConversationID = id
        sidebarSection = .chats
        await loadSelectedMessages()
    }

    func deleteConversation(_ id: UUID) async {
        try? await chatRepo?.deleteConversation(id: id)
        conversations.removeAll { $0.id == id }
        if selectedConversationID == id {
            selectedConversationID = conversations.first?.id
            await loadSelectedMessages()
        }
    }

    func renameConversation(_ id: UUID, to rawTitle: String) async {
        let cleaned = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[idx].title = String(cleaned.prefix(60))
        conversations[idx].updatedAt = .init()
        try? await chatRepo?.updateConversation(conversations[idx])
    }

    private func loadSelectedMessages() async {
        guard let id = selectedConversationID else { messages = []; return }
        var loaded = (try? await chatRepo?.messages(in: id)) ?? []
        if !isGenerating {
            for i in loaded.indices where loaded[i].status == .streaming {
                if loaded[i].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && loaded[i].agentSteps.isEmpty {
                    loaded[i].status = .failed
                    loaded[i].content = "Generación interrumpida por reinicio del sistema."
                } else {
                    loaded[i].status = .completed
                }
                try? await chatRepo?.update(message: loaded[i])
            }
        }
        messages = loaded
    }

    // MARK: - Ephemeral & Zero-Copy Attachments (Vision + Documents)

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "tif", "bmp"
    ]

    func attachFile(url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if pendingAttachments.contains(where: { $0.filePath == url.path }) { return }

        if isDir.boolValue {
            pendingAttachments.append(
                ChatAttachment(
                    kind: .directory,
                    displayName: url.lastPathComponent,
                    filePath: url.path,
                    fileSizeBytes: 0
                )
            )
            return
        }

        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let ext = url.pathExtension.lowercased()
        if Self.imageExtensions.contains(ext) {
            let dataURI = ChatAttachment.encodeImageFileToDataURI(atPath: url.path, maxDimension: 1280)
                ?? NSImage(contentsOf: url).flatMap { Self.encodeCompressedJPEGDataURI(from: $0, maxDimension: 1280) }
            if let dataURI {
                pendingAttachments.append(
                    ChatAttachment(
                        kind: .image,
                        displayName: url.lastPathComponent,
                        filePath: url.path,
                        fileSizeBytes: size,
                        ephemeralImageDataURI: dataURI
                    )
                )
                return
            }
        }
        pendingAttachments.append(
            ChatAttachment(
                kind: .document,
                displayName: url.lastPathComponent,
                filePath: url.path,
                fileSizeBytes: size
            )
        )
    }

    /// Used on `⌘V` inside chat composers: attaches copied Finder files or clipboard screenshots
    /// while letting plain-text pastes pass through untouched to the native TextField.
    @discardableResult
    func attachClipboardFilesOrImageIfNonTextPaste() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            for url in urls {
                attachFile(url: url)
            }
            return true
        }
        let hasPlainText = (pb.string(forType: .string)?.isEmpty == false)
        if !hasPlainText,
           let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = images.first {
            attachPastedOrDroppedImage(first)
            return true
        }
        return false
    }

    @discardableResult
    func attachImageFromClipboard() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            for url in urls {
                attachFile(url: url)
            }
            return true
        }
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = images.first {
            attachPastedOrDroppedImage(first)
            return true
        }
        return false
    }

    func attachPastedOrDroppedImage(_ image: NSImage) {
        guard let jpegData = Self.compressedJPEGData(from: image, maxDimension: 1024) else { return }
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("LocalMindTmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let fileName = "imagen_\(Int(Date().timeIntervalSince1970)).jpg"
        let tmpURL = tmpDir.appendingPathComponent(fileName)
        try? jpegData.write(to: tmpURL, options: .atomic)
        let uri = "data:image/jpeg;base64," + jpegData.base64EncodedString()
        pendingAttachments.append(
            ChatAttachment(
                kind: .image,
                displayName: fileName,
                filePath: tmpURL.path,
                fileSizeBytes: Int64(jpegData.count),
                ephemeralImageDataURI: uri
            )
        )
    }

    func removePendingAttachment(_ id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// Detects when Finder drag-onto-cursor or pasting a local path inserted a file/folder path into the draft
    /// (including paths with spaces or escaped `\ ` spaces) and converts it into a clean attachment chip automatically.
    func extractDroppedFilePathsIfPresent(in draft: String) -> String {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("/Users/") || trimmed.contains("/Volumes/") || trimmed.contains("/var/folders/") || trimmed.contains("/private/") || trimmed.contains("file://") else {
            return draft
        }

        let fm = FileManager.default
        // 1. Direct single-line or multi-line file/folder path paste (handles spaces like `Lista de videos youtube.xlsx`)
        let rawLines = draft.components(separatedBy: .newlines)
        var keptLines: [String] = []
        var didAttachAny = false
        for line in rawLines {
            let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            let resolvedPath: String
            if candidate.hasPrefix("file://"), let url = URL(string: candidate), url.isFileURL {
                resolvedPath = url.path
            } else {
                resolvedPath = candidate.replacingOccurrences(of: "\\ ", with: " ")
            }
            if resolvedPath.hasPrefix("/"), fm.fileExists(atPath: resolvedPath) {
                attachFile(url: URL(fileURLWithPath: resolvedPath))
                didAttachAny = true
            } else {
                keptLines.append(line)
            }
        }
        if didAttachAny {
            return keptLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 2. Inline file path embedded inside a longer sentence (supports escaped `\ ` spaces)
        let pattern = #"((?:/Users|/Volumes|/var/folders|/private/var|/private/tmp)(?:/(?:\\ |[^\s"'<>])+)+\.[A-Za-z0-9]{1,8})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return draft }
        let nsRange = NSRange(draft.startIndex..<draft.endIndex, in: draft)
        let matches = regex.matches(in: draft, range: nsRange)
        guard !matches.isEmpty else { return draft }

        var cleaned = draft
        for match in matches.reversed() {
            guard let r = Range(match.range(at: 1), in: cleaned) else { continue }
            let candidatePath = String(cleaned[r]).replacingOccurrences(of: "\\ ", with: " ")
            if fm.fileExists(atPath: candidatePath) {
                attachFile(url: URL(fileURLWithPath: candidatePath))
                cleaned.removeSubrange(r)
            }
        }
        return cleaned
            .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func compressedJPEGData(from image: NSImage, maxDimension: CGFloat) -> Data? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(srcW, srcH))
        let dstW = max(1, Int((srcW * scale).rounded()))
        let dstH = max(1, Int((srcH * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: dstW,
            pixelsHigh: dstH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            NSImage(cgImage: cgImage, size: NSSize(width: dstW, height: dstH))
                .draw(in: NSRect(x: 0, y: 0, width: dstW, height: dstH))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78])
    }

    private static func encodeCompressedJPEGDataURI(from image: NSImage, maxDimension: CGFloat) -> String? {
        guard let jpeg = compressedJPEGData(from: image, maxDimension: maxDimension) else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    // MARK: - Skills (SKILL.md), Context Compaction & Edit/Retry

    private static let activeSkillsDefaultsKey = "localmind.activeSkillsByConversation"

    func refreshInstalledSkills() {
        installedSkills = ForgedSkillStore().listSkills()
    }

    private func loadActiveSkillsMap() {
        guard let raw = UserDefaults.standard.dictionary(forKey: Self.activeSkillsDefaultsKey) as? [String: [String]] else {
            return
        }
        var map: [UUID: Set<String>] = [:]
        for (k, v) in raw {
            if let uuid = UUID(uuidString: k) {
                map[uuid] = Set(v)
            }
        }
        activeSkillSlugsByConversation = map
    }

    private func persistActiveSkillsMap() {
        var encoded: [String: [String]] = [:]
        for (id, slugs) in activeSkillSlugsByConversation where !slugs.isEmpty {
            encoded[id.uuidString] = Array(slugs).sorted()
        }
        UserDefaults.standard.set(encoded, forKey: Self.activeSkillsDefaultsKey)
    }

    func toggleSkill(_ slug: String) {
        if let id = selectedConversationID {
            var set = activeSkillSlugsByConversation[id] ?? []
            if set.contains(slug) { set.remove(slug) } else { set.insert(slug) }
            activeSkillSlugsByConversation[id] = set
            persistActiveSkillsMap()
        } else {
            if draftSkillSlugs.contains(slug) { draftSkillSlugs.remove(slug) } else { draftSkillSlugs.insert(slug) }
        }
    }

    @discardableResult
    func importSkill(from url: URL, activateInCurrentChat: Bool = true) -> String? {
        do {
            let manifest = try ForgedSkillStore().importSkill(from: url)
            refreshInstalledSkills()
            if activateInCurrentChat {
                if let id = selectedConversationID {
                    var set = activeSkillSlugsByConversation[id] ?? []
                    set.insert(manifest.slug)
                    activeSkillSlugsByConversation[id] = set
                    persistActiveSkillsMap()
                } else {
                    draftSkillSlugs.insert(manifest.slug)
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @discardableResult
    func createQuickSkill(
        name: String,
        description: String,
        instructions: String,
        activateInCurrentChat: Bool = true
    ) -> String? {
        do {
            let desc = description.isEmpty ? "Reglas y checklist de \(name)" : description
            let manifest = try ForgedSkillStore().forgeSkill(
                rawSlug: name,
                name: name,
                icon: "book.closed.fill",
                description: desc,
                instructions: instructions
            )
            refreshInstalledSkills()
            if activateInCurrentChat {
                if let id = selectedConversationID {
                    var set = activeSkillSlugsByConversation[id] ?? []
                    set.insert(manifest.slug)
                    activeSkillSlugsByConversation[id] = set
                    persistActiveSkillsMap()
                } else {
                    draftSkillSlugs.insert(manifest.slug)
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteSkill(slug: String) {
        try? ForgedSkillStore().deleteSkill(slug: slug)
        for key in activeSkillSlugsByConversation.keys {
            activeSkillSlugsByConversation[key]?.remove(slug)
        }
        draftSkillSlugs.remove(slug)
        persistActiveSkillsMap()
        refreshInstalledSkills()
    }

    func compactCurrentConversationNow() async {
        guard let conversationID = selectedConversationID,
              !isGenerating,
              !isCompactingConversation,
              messages.count >= 4 else { return }
        isCompactingConversation = true
        defer { isCompactingConversation = false }

        let keepTail = min(4, messages.count)
        let splitIndex = max(1, messages.count - keepTail)
        let older = Array(messages[..<splitIndex])
        let recent = Array(messages[splitIndex...])

        let transcript = older.map { msg -> String in
            let tag = msg.role == .user ? "Usuario" : "Asistente"
            return "[\(tag)]: \(String(msg.content.prefix(700)))"
        }.joined(separator: "\n\n")

        var summaryText = ""
        if let engine, engineStatus == .ready {
            let prompt: [ChatMessage] = [
                ChatMessage(
                    role: .system,
                    content: """
                    Resume esta conversación previa en un **Acta de Contexto Compactado** en español (máx. 260 palabras, viñetas claras):
                    1. Objetivo actual del usuario.
                    2. Decisiones, archivos, rutas, datos y acuerdos exactos que NO se pueden perder.
                    3. Qué quedó completado y qué queda pendiente.
                    No inventes nada; sé denso y exacto.
                    """
                ),
                ChatMessage(role: .user, content: String(transcript.prefix(14_000)))
            ]
            do {
                let params = ChatCompletionParameters(
                    temperature: 0.15,
                    maxTokens: 520,
                    tools: [],
                    enableThinking: false,
                    cachePrompt: false
                )
                for try await event in engine.chat(messages: prompt, parameters: params) {
                    if case .contentDelta(let delta) = event {
                        summaryText += delta
                    }
                }
            } catch {
                summaryText = ""
            }
        }

        let cleanedSummary = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSummary: String
        if cleanedSummary.isEmpty {
            let bullets = older.suffix(8).map { msg in
                let who = msg.role == .user ? "Usuario" : "Asistente"
                let snippet = msg.content.replacingOccurrences(of: "\n", with: " ").prefix(180)
                return "• **\(who):** \(snippet)"
            }.joined(separator: "\n")
            finalSummary = "**Acta de Compactación (\(older.count) mensajes resumidos)**\n\n\(bullets)"
        } else {
            finalSummary = "**Acta de Compactación (\(older.count) mensajes resumidos)**\n\n\(cleanedSummary)"
        }

        let summaryMessage = ChatMessage(
            role: .assistant,
            content: finalSummary,
            status: .completed,
            modelLabel: "Compactador"
        )
        let compacted = [summaryMessage] + recent
        try? await chatRepo?.replaceMessages(in: conversationID, with: compacted)
        messages = compacted
    }

    func retryAssistantMessage(_ message: ChatMessage) {
        guard engineStatus == .ready,
              !isGenerating,
              let conversationID = selectedConversationID,
              let targetIdx = messages.firstIndex(where: { $0.id == message.id }) else { return }

        let removed = Array(messages[targetIdx...])
        messages.removeSubrange(targetIdx...)
        guard let lastUser = messages.last(where: { $0.role == .user }) else { return }

        isGenerating = true
        tokensPerSecond = nil
        lastTurnTTFTMs = nil

        generationTask = Task {
            try? await chatRepo?.deleteMessages(ids: removed.map(\.id))
            await runGenerationTurn(conversationID: conversationID, userMessage: lastUser, autoInitialTitle: nil)
        }
    }

    func editAndResendUserMessage(_ message: ChatMessage, newContent: String) {
        let trimmed = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              engineStatus == .ready,
              !isGenerating,
              let conversationID = selectedConversationID,
              let targetIdx = messages.firstIndex(where: { $0.id == message.id }) else { return }

        var updatedUser = messages[targetIdx]
        updatedUser.content = trimmed
        messages[targetIdx] = updatedUser

        let trailingStart = targetIdx + 1
        let removed: [ChatMessage] = trailingStart < messages.count ? Array(messages[trailingStart...]) : []
        if trailingStart < messages.count {
            messages.removeSubrange(trailingStart...)
        }

        isGenerating = true
        tokensPerSecond = nil
        lastTurnTTFTMs = nil

        generationTask = Task {
            try? await chatRepo?.update(message: updatedUser)
            if !removed.isEmpty {
                try? await chatRepo?.deleteMessages(ids: removed.map(\.id))
            }
            await runGenerationTurn(conversationID: conversationID, userMessage: updatedUser, autoInitialTitle: nil)
        }
    }

    // MARK: - Generation

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let outgoingAttachments = pendingAttachments
        let directResponseIntent = outgoingAttachments.isEmpty && preferences.livingResponsesEnabled
            ? LiveResponsePlanner.directIntent(forUserText: trimmed)
            : nil
        let canAnswerLocally = directResponseIntent != nil
        guard (!trimmed.isEmpty || !outgoingAttachments.isEmpty),
              engineStatus == .ready || canAnswerLocally,
              !isGenerating else { return }
        pendingAttachments.removeAll()
        isGenerating = true
        tokensPerSecond = nil
        lastTurnTTFTMs = nil

        let effectivePrompt: String
        if !trimmed.isEmpty {
            effectivePrompt = trimmed
        } else if outgoingAttachments.contains(where: { $0.kind == .image }) {
            effectivePrompt = "Analiza esta imagen en detalle."
        } else {
            effectivePrompt = "¿Qué opinas de este documento? Dame un resumen claro de sus puntos clave."
        }

        generationTask = Task {
            if selectedConversationID == nil {
                await newConversation(stayInCurrentSection: sidebarSection == .code)
                if let newID = selectedConversationID, !draftSkillSlugs.isEmpty {
                    activeSkillSlugsByConversation[newID] = draftSkillSlugs
                    draftSkillSlugs.removeAll()
                    persistActiveSkillsMap()
                }
            }
            guard let conversationID = selectedConversationID else { isGenerating = false; return }

            let userMessage = ChatMessage(
                role: .user,
                content: effectivePrompt,
                attachments: outgoingAttachments
            )
            try? await chatRepo?.insert(message: userMessage, conversationID: conversationID)
            messages.append(userMessage)

            // Instant clean topic title on the first user message, followed by lightweight AI title refinement.
            let isFirstUserTurn = messages.filter({ $0.role == .user }).count == 1
            var autoInitialTitle: String?
            if isFirstUserTurn,
               var conversation = conversations.first(where: { $0.id == conversationID }) {
                let smartTitle = ConversationTitler.instantSmartTitle(
                    from: effectivePrompt,
                    attachmentNames: outgoingAttachments.map(\.displayName)
                )
                autoInitialTitle = smartTitle
                conversation.title = smartTitle
                conversation.updatedAt = .init()
                try? await chatRepo?.updateConversation(conversation)
                if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
                    conversations[index] = conversation
                }
            }

            if canAnswerLocally, let directResponseIntent {
                switch directResponseIntent {
                case .clock:
                    await completeLocalClockTurn(conversationID: conversationID, prompt: effectivePrompt)
                case .newsDigest:
                    await completeLocalNewsTurn(conversationID: conversationID, prompt: effectivePrompt)
                }
                isGenerating = false
                return
            }

            await runGenerationTurn(
                conversationID: conversationID,
                userMessage: userMessage,
                autoInitialTitle: autoInitialTitle
            )
        }
    }

    private func completeLocalClockTurn(conversationID: UUID, prompt: String) async {
        let components = LiveResponsePlanner.components(
            forUserText: prompt,
            enabled: true
        )
        var timeStyle = Date.FormatStyle.dateTime.hour().minute().second()
        if let zoneID = components.first?.props["timezone"],
           let zone = TimeZone(identifier: zoneID) {
            timeStyle.timeZone = zone
        }
        let answer = String(
            format: String(localized: "liveclock.answer"),
            Date().formatted(timeStyle)
        )
        let assistant = ChatMessage(
            role: .assistant,
            content: answer,
            status: .completed,
            responseComponents: components,
            modelLabel: "Local"
        )
        try? await chatRepo?.insert(message: assistant, conversationID: conversationID)
        messages.append(assistant)
        await markConversationUpdated(conversationID)
    }

    private func completeLocalNewsTurn(conversationID: UUID, prompt: String) async {
        var assistant = ChatMessage(
            role: .assistant,
            content: String(localized: "livenews.loading"),
            status: .streaming,
            modelLabel: "Local"
        )
        try? await chatRepo?.insert(message: assistant, conversationID: conversationID)
        messages.append(assistant)

        let topics = LiveResponsePlanner.newsTopics(forUserText: prompt)
        let country = Locale.current.region?.identifier ?? "CO"
        let payload = await NewsDigestService().fetchDigest(topics: topics, country: country)

        if payload.sections.isEmpty {
            assistant.content = String(localized: "livenews.empty")
        } else {
            assistant.content = payload.markdownFallback()
            if let component = LiveResponseComponent.newsDigest(payload: payload) {
                assistant.responseComponents = [component]
            }
        }
        assistant.status = .completed
        try? await chatRepo?.update(message: assistant)
        if let index = messages.firstIndex(where: { $0.id == assistant.id }) {
            messages[index] = assistant
        }
        await markConversationUpdated(conversationID)
    }

    private func markConversationUpdated(_ conversationID: UUID) async {
        guard var conversation = conversations.first(where: { $0.id == conversationID }) else { return }
        conversation.updatedAt = .init()
        try? await chatRepo?.updateConversation(conversation)
        if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
            conversations[index] = conversation
        }
    }

    private func runGenerationTurn(
        conversationID: UUID,
        userMessage: ChatMessage,
        autoInitialTitle: String?
    ) async {
        var assistant = ChatMessage(role: .assistant, content: "", status: .streaming)
        assistant.responseComponents = LiveResponsePlanner.components(
            forUserText: userMessage.content,
            enabled: preferences.livingResponsesEnabled
        )
        try? await chatRepo?.insert(message: assistant, conversationID: conversationID)
        messages.append(assistant)

        var content = ""
        var thinking = ""
        var steps: [AgentToolStep] = []
        var turnUsage: GenerationUsage?
        let turnModel = activeModel
        let turnModelLabel = turnModel.map { shortName(for: $0) }
        let turnStart = ContinuousClock.now
        var firstTokenClock: ContinuousClock.Instant? = nil
        var ttftMs: Int? = nil

        do {
            guard let agentLoop else { throw EngineError.notRunning }
            let history = messages
                .dropLast()
                .filter { $0.status == .completed }

            let defaultWorkspace = activePersona.workingFolderPath ?? codeWorkspacePath
            let activeAutopilotWorkspace: String? = codeAutopilotEnabled
                ? defaultWorkspace
                : nil
            let activeSkills = Array(activeSkillSlugsForCurrentChat).sorted()

            for try await event in agentLoop.runTurn(
                history: Array(history),
                conversationID: conversationID,
                toolsEnabled: agentModeEnabled,
                persona: activePersona,
                availableBots: personas,
                preferences: preferences,
                activeModelContextLength: turnModel?.contextLength ?? 128_000,
                isCloudModel: turnModel?.isCloud ?? false,
                autoApproveWorkspacePath: activeAutopilotWorkspace,
                defaultWorkspacePath: defaultWorkspace,
                activeSkillSlugs: activeSkills
            ) {
                switch event {
                case .contentDelta(let delta):
                    if firstTokenClock == nil && !delta.isEmpty {
                        let now = ContinuousClock.now
                        firstTokenClock = now
                        let elapsed = turnStart.duration(to: now)
                        ttftMs = max(1, Int(Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15))
                        lastTurnTTFTMs = ttftMs
                    }
                    content += delta
                case .replaceContent(let replacement):
                    content = replacement
                case .thinkingDelta(let delta):
                    if firstTokenClock == nil && !delta.isEmpty {
                        let now = ContinuousClock.now
                        firstTokenClock = now
                        let elapsed = turnStart.duration(to: now)
                        ttftMs = max(1, Int(Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15))
                        lastTurnTTFTMs = ttftMs
                    }
                    thinking += delta
                case .stepAdded(let step):
                    steps.append(step)
                case .stepUpdated(let step):
                    if let idx = steps.firstIndex(where: { $0.id == step.id }) {
                        steps[idx] = step
                    }
                case .assistantToolCallsRecorded(let calls):
                    assistant.toolCalls = calls
                case .toolMessageAppended:
                    break
                case .memoryUpdated:
                    await refreshMemories()
                case .finished(let usage):
                    tokensPerSecond = usage?.tokensPerSecond
                    turnUsage = usage
                }
                if let index = messages.firstIndex(where: { $0.id == assistant.id }) {
                    messages[index].content = content
                    messages[index].thinking = thinking.isEmpty ? nil : thinking
                    messages[index].agentSteps = steps
                }
            }

            let finishClock = ContinuousClock.now
            let genAnchor = firstTokenClock ?? turnStart
            let genDur = genAnchor.duration(to: finishClock)
            let genSeconds = max(0.05, Double(genDur.components.seconds) + Double(genDur.components.attoseconds) / 1e18)
            let approxOutTokens = max(1, (content.count + thinking.count) / 4)

            if var u = turnUsage {
                if u.ttftMs == nil { u.ttftMs = ttftMs }
                if u.tokensPerSecond == nil, (u.completionTokens > 0 || approxOutTokens > 2) {
                    let count = u.completionTokens > 0 ? u.completionTokens : approxOutTokens
                    u.tokensPerSecond = Double(count) / genSeconds
                }
                turnUsage = u
            } else if !content.isEmpty || !thinking.isEmpty {
                turnUsage = GenerationUsage(
                    promptTokens: estimatedUsedContextTokens,
                    completionTokens: approxOutTokens,
                    totalTokens: estimatedUsedContextTokens + approxOutTokens,
                    tokensPerSecond: Double(approxOutTokens) / genSeconds,
                    ttftMs: ttftMs
                )
            }
            tokensPerSecond = turnUsage?.tokensPerSecond

            assistant.content = content
            assistant.thinking = thinking.isEmpty ? nil : thinking
            assistant.agentSteps = steps
            assistant.usage = turnUsage
            assistant.modelLabel = turnModelLabel
            assistant.status = .completed
        } catch is CancellationError {
            assistant.status = .completed
            assistant.agentSteps = steps
            assistant.usage = turnUsage
            assistant.modelLabel = turnModelLabel
        } catch {
            assistant.status = .failed
            assistant.agentSteps = steps
            assistant.usage = turnUsage
            assistant.modelLabel = turnModelLabel
            assistant.content = content.isEmpty
                ? "Error: \(error.localizedDescription)"
                : content + "\n\n[Error: \(error.localizedDescription)]"
        }
        if let usedModel = turnModel, usedModel.isCloud, let usage = turnUsage {
            let resolvedCost = usage.costUSD ?? usedModel.estimatedCostUSD(
                promptTokens: usage.promptTokens,
                completionTokens: usage.completionTokens
            )
            if assistant.usage?.costUSD == nil {
                assistant.usage?.costUSD = resolvedCost
            }
            let record = CloudCostRecord(
                modelID: usedModel.cloudModelID ?? usedModel.displayName,
                modelDisplayName: turnModelLabel ?? usedModel.displayName,
                conversationID: conversationID,
                promptTokens: usage.promptTokens,
                completionTokens: usage.completionTokens,
                costUSD: resolvedCost
            )
            try? await cloudUsageRepo?.record(record)
            sessionCloudCostUSD += resolvedCost
            lastTurnCostUSD = resolvedCost
            await refreshCloudUsage()
        }
        try? await chatRepo?.update(message: assistant)
        if let index = messages.firstIndex(where: { $0.id == assistant.id }) {
            messages[index] = assistant
        }
        // Release ephemeral base64 image buffers from RAM once the turn completes; lightweight file paths remain for UI thumbnails.
        if let uIdx = messages.firstIndex(where: { $0.id == userMessage.id }),
           messages[uIdx].attachments.contains(where: { $0.ephemeralImageDataURI != nil }) {
            messages[uIdx].attachments = messages[uIdx].attachments.map(\.strippedForPersistence)
        }
        if var conversation = conversations.first(where: { $0.id == conversationID }) {
            conversation.updatedAt = .init()
            try? await chatRepo?.updateConversation(conversation)
        }
        isGenerating = false

        if let expectedTitle = autoInitialTitle, !content.isEmpty {
            Task { [weak self] in
                await self?.refineConversationTitleInBackground(
                    conversationID: conversationID,
                    userPrompt: userMessage.content,
                    assistantReply: content,
                    expectedCurrentTitle: expectedTitle
                )
            }
        }
    }

    private func refineConversationTitleInBackground(
        conversationID: UUID,
        userPrompt: String,
        assistantReply: String,
        expectedCurrentTitle: String
    ) async {
        guard let engine, engineStatus == .ready, activeModel?.isCloud != true else { return }
        let promptSnippet = String(userPrompt.prefix(220))
        let replySnippet = String(assistantReply.prefix(260))
        let titleMessages: [ChatMessage] = [
            ChatMessage(
                role: .system,
                content: "Genera un título muy breve y descriptivo (3 a 5 palabras máximo, sin comillas ni punto final, en el idioma del usuario) que resuma el tema central de esta charla. Responde SOLO con el título."
            ),
            ChatMessage(
                role: .user,
                content: "Usuario: \(promptSnippet)\nAsistente: \(replySnippet)"
            )
        ]
        let fastParams = ChatCompletionParameters(
            temperature: 0.2,
            maxTokens: 20,
            tools: [],
            enableThinking: false,
            cachePrompt: false
        )
        var raw = ""
        do {
            for try await ev in engine.chat(messages: titleMessages, parameters: fastParams) {
                if case .contentDelta(let d) = ev { raw += d }
            }
        } catch {
            return
        }
        guard let refined = ConversationTitler.sanitizeGeneratedTitle(raw),
              let idx = conversations.firstIndex(where: { $0.id == conversationID }),
              conversations[idx].title == expectedCurrentTitle else { return }
        conversations[idx].title = refined
        try? await chatRepo?.updateConversation(conversations[idx])
    }

    func approveToolStep(id: UUID, approved: Bool) {
        Task { await interactionBroker.resolveApproval(stepID: id, approved: approved) }
    }

    func answerToolStep(id: UUID, answer: String) {
        Task { await interactionBroker.resolveUserAnswer(stepID: id, answer: answer) }
    }

    func stopGeneration() {
        generationTask?.cancel()
        generationTask = nil
        Task { await interactionBroker.cancelAll() }
        isGenerating = false
        if let index = messages.lastIndex(where: { $0.status == .streaming }) {
            messages[index].status = .completed
        }
    }

    // MARK: - Living Memory Bank

    func refreshMemories() async {
        memories = (try? await memoryRepo?.allActive()) ?? []
    }

    func searchMemories(query: String, category: MemoryCategory?) async -> [MemoryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return (try? await memoryRepo?.allActive(category: category)) ?? []
        }
        let hits = (try? await memoryRepo?.search(query: trimmed, limit: 30)) ?? []
        let items = hits.map(\.item)
        if let category {
            return items.filter { $0.category == category }
        }
        return items
    }

    func saveManualMemory(
        path: String,
        category: MemoryCategory,
        title: String,
        content: String,
        importance: Int,
        isPinned: Bool
    ) async {
        let item = MemoryItem(
            path: path,
            category: category,
            title: title,
            content: content,
            importance: importance,
            isPinned: isPinned
        )
        _ = try? await memoryRepo?.save(item, supersedeSimilar: true)
        await refreshMemories()
    }

    func toggleMemoryPin(_ id: UUID) async {
        try? await memoryRepo?.togglePin(id: id)
        await refreshMemories()
    }

    func deleteMemory(_ id: UUID) async {
        try? await memoryRepo?.delete(id: id)
        await refreshMemories()
    }

    // MARK: - Second Brain (RAG) & Specialized Personas

    func refreshKnowledge() async {
        knowledgeCollections = (try? await knowledgeRepo?.listCollections()) ?? []
    }

    func refreshPersonas() async {
        personas = (try? await knowledgeRepo?.listPersonas()) ?? AgentPersona.starterTeam
        if let updated = personas.first(where: { $0.id == activePersona.id }) {
            activePersona = updated
        } else {
            activePersona = personas.first(where: { $0.isOrchestrator }) ?? .director
        }
    }

    func selectBotForChat(_ bot: AgentPersona) async {
        activePersona = bot
        sidebarSection = .chats
        if !messages.isEmpty {
            await newConversation()
        }
    }

    func savePersona(_ persona: AgentPersona) async {
        try? await knowledgeRepo?.savePersona(persona)
        await refreshPersonas()
        if let saved = personas.first(where: { $0.id == persona.id }) {
            activePersona = saved
        }
    }

    func deletePersona(_ id: UUID) async {
        try? await knowledgeRepo?.deletePersona(id: id)
        await refreshPersonas()
    }

    func createKnowledgeCollection(name: String, folderPath: String) async {
        guard let repo = knowledgeRepo else { return }
        do {
            let collection = try await repo.createCollection(name: name, folderPath: folderPath)
            _ = try await repo.ingestDirectory(URL(fileURLWithPath: folderPath), into: collection.id) { [weak self] prog in
                Task { @MainActor in self?.indexingProgress = prog }
            }
            indexingProgress = nil
            await refreshKnowledge()
        } catch {
            indexingProgress = nil
            engineError = error.localizedDescription
        }
    }

    func syncKnowledgeCollection(_ id: UUID) async {
        guard let repo = knowledgeRepo else { return }
        _ = try? await repo.syncCollectionFolder(collectionID: id) { [weak self] prog in
            Task { @MainActor in self?.indexingProgress = prog }
        }
        indexingProgress = nil
        await refreshKnowledge()
    }

    func exportKnowledgeCartridge(collectionID: UUID, to url: URL) async {
        do {
            try await knowledgeRepo?.exportCartridge(collectionID: collectionID, to: url)
        } catch {
            engineError = error.localizedDescription
        }
    }

    func importKnowledgeCartridge(from url: URL) async {
        do {
            _ = try await knowledgeRepo?.importCartridge(from: url)
            await refreshKnowledge()
        } catch {
            engineError = error.localizedDescription
        }
    }

    func deleteKnowledgeCollection(_ id: UUID) async {
        try? await knowledgeRepo?.deleteCollection(id: id)
        await refreshKnowledge()
    }

    func searchKnowledge(query: String) async -> [KnowledgeChunkHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let repo = knowledgeRepo else { return [] }
        let scope = activePersona.scopedCollectionIDs.isEmpty ? nil : activePersona.scopedCollectionIDs
        return (try? await repo.search(query: trimmed, collectionIDs: scope, limit: 8)) ?? []
    }

    // MARK: - Workflows & Automations (Sprint 3)

    func refreshWorkflows() async {
        guard let workflowRepo else { return }
        workflows = (try? await workflowRepo.listWorkflows()) ?? []
    }

    func saveWorkflow(_ wf: WorkflowDefinition) async {
        guard let workflowRepo else { return }
        var copy = wf
        copy.updatedAt = Date()
        try? await workflowRepo.save(copy)
        await refreshWorkflows()
    }

    func deleteWorkflow(id: UUID) async {
        guard let workflowRepo else { return }
        try? await workflowRepo.delete(id: id)
        await refreshWorkflows()
    }

    func architectWorkflow(goal: String) async {
        guard let engine, let workflowRepo else { return }
        if let draft = try? await WorkflowArchitect.draftWorkflow(fromGoal: goal, engine: engine) {
            try? await workflowRepo.save(draft)
        }
        await refreshWorkflows()
    }

    func runWorkflow(_ wf: WorkflowDefinition, input: String? = nil) async {
        guard let engine, let workflowRepo, !runningWorkflowIDs.contains(wf.id) else { return }
        runningWorkflowIDs.insert(wf.id)
        workflowLiveStatus[wf.id] = "Iniciando…"
        let runner = WorkflowRunner(engine: engine, workflowRepository: workflowRepo)
        do {
            for try await event in runner.run(workflow: wf, input: input) {
                switch event {
                case .stepStarted(let idx, let total, let step):
                    workflowLiveStatus[wf.id] = "\(step.name) (\(idx + 1)/\(total))"
                case .stepCompleted:
                    break
                case .finished(let record):
                    workflowLiveStatus[wf.id] = record.status == .completed ? "Completado" : "Falló"
                }
            }
        } catch {
            workflowLiveStatus[wf.id] = "Falló"
        }
        runningWorkflowIDs.remove(wf.id)
        try? await Task.sleep(for: .seconds(2))
        workflowLiveStatus.removeValue(forKey: wf.id)
        await refreshWorkflows()
    }

    /// Checks every minute whether any enabled automation is due and runs it in the background.
    func startAutomationScheduler() {
        automationSchedulerTask?.cancel()
        automationSchedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                await self.checkDueAutomations()
            }
        }
    }

    private func checkDueAutomations() async {
        guard engineStatus == .ready, !isGenerating else { return }
        let now = Date()
        let cal = Calendar.current
        for wf in workflows where wf.isAutomationEnabled && !runningWorkflowIDs.contains(wf.id) {
            var due = false
            switch wf.schedule.kind {
            case .manual:
                continue
            case .daily:
                let comps = cal.dateComponents([.hour, .minute], from: now)
                if comps.hour == wf.schedule.hour && comps.minute == wf.schedule.minute {
                    if let last = wf.lastRunAt, cal.isDate(last, inSameDayAs: now) {
                        due = false
                    } else {
                        due = true
                    }
                }
            case .interval:
                let interval = TimeInterval(max(wf.schedule.intervalMinutes, 5) * 60)
                if let last = wf.lastRunAt {
                    due = now.timeIntervalSince(last) >= interval
                } else {
                    due = true
                }
            }
            if due {
                await runWorkflow(wf)
            }
        }
    }

    // MARK: - Code Workshop (Sprint 4)

    func setCodeWorkspace(path: String) {
        codeWorkspacePath = path
        UserDefaults.standard.set(path, forKey: "localmind.codeWorkspacePath")
    }

    func sendToConstructorInWorkshop(_ prompt: String, projectPath: String) {
        var constructor = personas.first(where: { $0.id == AgentPersona.constructorBotID })
            ?? AgentPersona.starterSpecialists.first(where: { $0.id == AgentPersona.constructorBotID })
            ?? activePersona
        constructor.workingFolderPath = projectPath
        activePersona = constructor
        send(prompt)
    }
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case chats
    case memory
    case knowledge
    case workflows
    case code
    case models
    var id: String { rawValue }
}

struct DownloadTask: Identifiable, Equatable {
    let id: UUID
    let label: String
    var fraction: Double
    var bytesWritten: Int64
    var totalBytes: Int64
    var bytesPerSecond: Double
    var phase: String
    var errorMessage: String? = nil
}
