import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreDomain

struct ModelHubView: View {
    @Environment(AppState.self) private var appState
    @State private var downloadTag = ""
    @State private var modelPendingDeletion: LocalModel?

    private var effectiveProfile: HardwareProfile {
        appState.effectiveHardwareProfile
    }

    var body: some View {
        @Bindable var state = appState

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HardwareSummaryCard(
                    profile: effectiveProfile,
                    simulation: $state.hardwareSimulation,
                    activeModel: appState.activeModel
                )

                if !appState.downloadTasks.isEmpty {
                    ActiveDownloadsCard(
                        tasks: appState.downloadTasks,
                        onCancel: { appState.cancelDownload(id: $0) },
                        onRetry: { appState.downloadFromOllama(tag: $0) },
                        onDismiss: { appState.dismissDownload(id: $0) }
                    )
                }

                RecommendedModelsSection(
                    profile: effectiveProfile,
                    sourceCatalog: appState.liveDirectoryModels,
                    isFetchingLive: appState.isFetchingLiveDirectory,
                    installedModels: appState.models,
                    downloadTasks: appState.downloadTasks,
                    activeModelID: appState.activeModel?.id,
                    onSearchLive: { query in
                        Task { await appState.refreshLiveDirectory(query: query) }
                    },
                    onActivate: { model in
                        Task { await appState.selectModel(model) }
                    },
                    onDownload: { tag in
                        appState.downloadFromOllama(tag: tag)
                    },
                    onCancelDownload: { id in
                        appState.cancelDownload(id: id)
                    }
                )

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text(String(localized: "models.local"))
                            .font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Button {
                            pickAndImportGGUF()
                        } label: {
                            Label("Importar .gguf…", systemImage: "externaldrive.badge.plus")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .help("Importar un modelo .gguf directamente desde disco o USB sin internet")

                        Button {
                            Task { await appState.refreshModels() }
                        } label: {
                            Label(String(localized: "models.refresh"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    if appState.models.isEmpty {
                        Text(String(localized: "models.empty"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.primary.opacity(0.03))
                            )
                    } else {
                        VStack(spacing: 10) {
                            ForEach(appState.models) { model in
                                var evaluated = model
                                let _ = { evaluated.hardwareFit = effectiveProfile.fit(for: model.fileSizeBytes) }()
                                ModelRow(
                                    model: evaluated,
                                    isActive: appState.activeModel?.id == model.id,
                                    isLoading: appState.engineStatus == .starting && appState.activeModel?.id != model.id,
                                    onSelect: {
                                        Task { await appState.selectModel(model) }
                                    },
                                    onReveal: {
                                        appState.revealModelInFinder(model)
                                    },
                                    onDelete: {
                                        modelPendingDeletion = model
                                    }
                                )
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "models.download"))
                            .font(.system(size: 15, weight: .semibold))
                        Text("Escribe cualquier etiqueta de Ollama (ej. qwen3:4b, gemma3:4b, llama3.2:3b)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle")
                                .foregroundStyle(.secondary)

                            TextField(
                                String(localized: "models.download.placeholder"),
                                text: $downloadTag
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5))
                            .onSubmit { startDownload() }

                            Button(action: startDownload) {
                                Text(String(localized: "models.download.button"))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule()
                                            .fill(canDownload ? Color.accentColor : Color.primary.opacity(0.08))
                                    )
                                    .foregroundStyle(canDownload ? .white : .secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canDownload)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8)
                        )

                        ForEach(appState.downloadTasks) { task in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(task.label)
                                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    Spacer()
                                    Text("\(Int(task.fraction * 100))%")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                ProgressView(value: task.fraction)
                                    .tint(Color.accentColor)
                            }
                            .padding(12)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.primary.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                    )
                }
            }
            .frame(maxWidth: 780)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .confirmationDialog(
            "¿Eliminar modelo?",
            isPresented: Binding(
                get: { modelPendingDeletion != nil },
                set: { if !$0 { modelPendingDeletion = nil } }
            ),
            presenting: modelPendingDeletion
        ) { model in
            Button("Eliminar \(model.displayName) (\(ModelRow.formatBytes(model.fileSizeBytes)))", role: .destructive) {
                modelPendingDeletion = nil
                Task { await appState.deleteModel(model) }
            }
            Button("Cancelar", role: .cancel) {
                modelPendingDeletion = nil
            }
        } message: { model in
            if model.source == .importedFile {
                Text("Se desvinculará '\(model.displayName)' de LocalMind sin borrar tu archivo original en disco/USB.")
            } else {
                Text("Se borrarán del disco los pesos de '\(model.displayName)' (\(ModelRow.formatBytes(model.fileSizeBytes))) para liberar almacenamiento.")
            }
        }
    }

    private func pickAndImportGGUF() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let ggufType = UTType(filenameExtension: "gguf") {
            panel.allowedContentTypes = [ggufType]
        }
        panel.prompt = "Importar modelo"
        panel.message = "Selecciona un archivo .gguf desde tu Mac o unidad USB"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await appState.importLocalGGUF(from: url) }
    }

    private var canDownload: Bool {
        !downloadTag.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func startDownload() {
        guard canDownload else { return }
        appState.downloadFromOllama(tag: downloadTag)
        downloadTag = ""
    }
}

// MARK: - Smart Hardware Advisor & 8 GB Simulator Section

private struct ActiveDownloadsCard: View {
    let tasks: [DownloadTask]
    let onCancel: (UUID) -> Void
    let onRetry: (String) -> Void
    let onDismiss: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Descargas de modelos", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            ForEach(tasks) { task in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(task.label)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))

                        Text("· \(task.phase)")
                            .font(.caption)
                            .foregroundStyle(task.errorMessage != nil ? .red : .secondary)

                        Spacer()

                        if task.errorMessage == nil {
                            if task.bytesPerSecond > 0 {
                                Text(String(format: "%.1f MB/s", task.bytesPerSecond / 1_048_576))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(Int(task.fraction * 100))%")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.accentColor)

                            Button {
                                onCancel(task.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Cancelar descarga")
                        } else {
                            Button("Reintentar") { onRetry(task.label) }
                                .font(.caption.weight(.semibold))
                            Button {
                                onDismiss(task.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let err = task.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        if task.totalBytes > 1 {
                            ProgressView(value: task.fraction)
                                .tint(Color.accentColor)
                            Text("\(ModelRow.formatBytes(task.bytesWritten)) de \(ModelRow.formatBytes(task.totalBytes))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }
}

private struct RecommendedModelsSection: View {
    let profile: HardwareProfile
    let sourceCatalog: [RecommendedModelSpec]
    let isFetchingLive: Bool
    let installedModels: [LocalModel]
    let downloadTasks: [DownloadTask]
    let activeModelID: UUID?
    let onSearchLive: (String?) -> Void
    let onActivate: (LocalModel) -> Void
    let onDownload: (String) -> Void
    let onCancelDownload: (UUID) -> Void

    @State private var liveSearchQuery = ""
    @State private var hideIncompatibleModels = true
    @State private var searchDebounceTask: Task<Void, Never>?

    private var recommendations: [(spec: RecommendedModelSpec, fit: HardwareFit)] {
        let all = HardwareAdvisor.recommendations(for: profile, from: sourceCatalog)
        if hideIncompatibleModels {
            return all.filter { $0.fit != .risky }
        }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text("Directorio en vivo de modelos para esta Mac")
                            .font(.system(size: 15, weight: .semibold))
                        if isFetchingLive {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Text("LIVE · registry.ollama.ai")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text("Pesos GGUF reales verificados al byte en línea y filtrados según la RAM de la máquina")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("Solo aptos para esta Mac", isOn: $hideIncompatibleModels)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5, weight: .medium))
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Buscar en vivo en Ollama (ej. gemma4, qwen3, deepseek-r1, phi4, mistral)…", text: $liveSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onChange(of: liveSearchQuery) { _, newValue in
                        searchDebounceTask?.cancel()
                        searchDebounceTask = Task {
                            try? await Task.sleep(for: .milliseconds(450))
                            guard !Task.isCancelled else { return }
                            onSearchLive(newValue)
                        }
                    }
                if !liveSearchQuery.isEmpty {
                    Button {
                        liveSearchQuery = ""
                        onSearchLive(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    onSearchLive(liveSearchQuery.isEmpty ? nil : liveSearchQuery)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Consultar registry.ollama.ai en tiempo real")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if recommendations.isEmpty && !isFetchingLive {
                Text("Ningún modelo de esta búsqueda cabe de forma segura en esta Mac. Desactiva \"Solo aptos para esta Mac\" si quieres ver también los modelos pesados.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(spacing: 8) {
                ForEach(recommendations, id: \.spec.id) { entry in
                    let dashForm = entry.spec.ollamaTag.replacingOccurrences(of: ":", with: "-").lowercased()
                    let installed = installedModels.first {
                        $0.displayName.lowercased() == entry.spec.ollamaTag.lowercased()
                            || $0.displayName.lowercased() == dashForm
                            || $0.registryTag?.lowercased() == entry.spec.ollamaTag.lowercased()
                    }
                    let activeDownload = downloadTasks.first {
                        $0.label.caseInsensitiveCompare(entry.spec.ollamaTag) == .orderedSame && $0.errorMessage == nil
                    }
                    let isActive = installed != nil && installed?.id == activeModelID

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                Text(entry.spec.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text(entry.spec.ollamaTag)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.06), in: Capsule())

                                Text(entry.spec.badge)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    .foregroundStyle(Color.accentColor)

                                if entry.spec.isMultimodal {
                                    Image(systemName: "eye.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.blue)
                                }
                            }

                            Text(entry.spec.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 10)

                        Text("~\(ModelRow.formatBytes(entry.spec.approximateBytes))")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)

                        FitBadge(fit: entry.fit)

                        if let installed {
                            Button {
                                onActivate(installed)
                            } label: {
                                Text(isActive ? "Activo" : "Usar")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(isActive ? Color.green.opacity(0.15) : Color.accentColor.opacity(0.14))
                                    )
                                    .foregroundStyle(isActive ? .green : Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(isActive)
                        } else if let dl = activeDownload {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(dl.totalBytes > 1 ? "\(Int(dl.fraction * 100))%" : "Conectando…")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Color.accentColor)
                                Button {
                                    onCancelDownload(dl.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Cancelar descarga")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        } else {
                            Button {
                                onDownload(entry.spec.ollamaTag)
                            } label: {
                                Label("Descargar", systemImage: "arrow.down.circle.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(
                                            entry.fit == .risky
                                                ? Color.primary.opacity(0.06)
                                                : Color.accentColor.opacity(0.14)
                                        )
                                    )
                                    .foregroundStyle(entry.fit == .risky ? Color.secondary : Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(entry.fit == .comfortable ? Color.green.opacity(0.035) : Color.primary.opacity(0.025))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                entry.fit == .comfortable ? Color.green.opacity(0.22) : Color.primary.opacity(0.07),
                                lineWidth: 0.8
                            )
                    )
                }
            }
        }
    }
}

struct ModelRow: View {
    let model: LocalModel
    let isActive: Bool
    var isLoading: Bool = false
    var onSelect: (() -> Void)? = nil
    var onReveal: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    @Environment(AppState.self) private var appState
    @State private var isHovering = false
    @State private var showCustomize = false
    @State private var aliasDraft = ""
    @State private var iconDraft = "sparkles"

    var body: some View {
        let shortTitle = appState.shortName(for: model)
        let chosenIcon = appState.iconName(for: model)

        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isActive ? Color.green.opacity(0.14) : Color.primary.opacity(0.06))
                    .frame(width: 40, height: 40)
                Image(systemName: chosenIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isActive ? .green : Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(shortTitle)
                        .font(.system(size: 14.5, weight: .semibold))

                    if model.isMultimodal {
                        Label("Vision", systemImage: "eye.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                    }

                    if model.draftModelURL != nil {
                        Label("Turbo MTP", systemImage: "bolt.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }

                if shortTitle != model.displayName {
                    Text(model.displayName)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 8) {
                    Text(Self.formatBytes(model.fileSizeBytes))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    Text("·").foregroundStyle(.quaternary)

                    Text(model.architecture.rawValue)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(.secondary)

                    if let quant = model.quantization {
                        Text(quant)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    Text("·").foregroundStyle(.quaternary)

                    Text(sourceLabel)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            FitBadge(fit: model.hardwareFit)

            Button {
                aliasDraft = shortTitle
                iconDraft = chosenIcon
                showCustomize.toggle()
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(Color.primary.opacity(0.05), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Cambiar apodo o ícono del modelo")
            .popover(isPresented: $showCustomize, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Apodo e ícono del modelo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    TextField("Ej. Jarvis, Velocista, Ingeniero…", text: $aliasDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .onSubmit {
                            appState.setModelAppearance(for: model, alias: aliasDraft, icon: iconDraft)
                            showCustomize = false
                        }

                    HStack(spacing: 5) {
                        ForEach(GenerationPreferences.curatedModelIcons, id: \.self) { sym in
                            Button {
                                iconDraft = sym
                            } label: {
                                Image(systemName: sym)
                                    .font(.system(size: 12, weight: .semibold))
                                    .frame(width: 25, height: 25)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(iconDraft == sym ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05))
                                    )
                                    .foregroundStyle(iconDraft == sym ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack {
                        Button("Restaurar") {
                            appState.setModelAppearance(for: model, alias: "", icon: "")
                            showCustomize = false
                        }
                        .font(.caption)
                        Spacer()
                        Button("Guardar") {
                            appState.setModelAppearance(for: model, alias: aliasDraft, icon: iconDraft)
                            showCustomize = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(12)
            }

            if let onReveal {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .background(Color.primary.opacity(0.05), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Mostrar archivo .gguf en Finder")
            }

            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(6)
                        .background(Color.red.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Eliminar modelo y liberar espacio")
            }

            if let onSelect {
                Button(action: onSelect) {
                    Text(isActive ? String(localized: "models.active") : String(localized: "models.activate"))
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(isActive ? Color.green.opacity(0.15) : Color.accentColor.opacity(0.14))
                        )
                        .foregroundStyle(isActive ? .green : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(isActive || isLoading)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isActive ? Color.accentColor.opacity(0.05) : Color.primary.opacity(isHovering ? 0.045 : 0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isActive ? Color.green.opacity(0.35) : Color.primary.opacity(0.08),
                    lineWidth: isActive ? 1.2 : 0.8
                )
        )
        .onHover { isHovering = $0 }
    }

    private var sourceLabel: String {
        switch model.source {
        case .localOllama: "Ollama (Zero-Copy)"
        case .localLMStudio: "LM Studio"
        case .downloadedOllamaRegistry: "Ollama Registry"
        case .downloadedHuggingFace: "HuggingFace"
        case .importedFile: "Local"
        case .cloudOpenRouter: "OpenRouter (Nube)"
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_048_576)
    }
}

struct FitBadge: View {
    let fit: HardwareFit

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.13), in: Capsule())
            .foregroundStyle(color)
    }

    private var label: String {
        switch fit {
        case .comfortable: String(localized: "models.fit.comfortable")
        case .tight: String(localized: "models.fit.tight")
        case .risky: String(localized: "models.fit.risky")
        case .unknown: "—"
        }
    }

    private var color: Color {
        switch fit {
        case .comfortable: .green
        case .tight: .orange
        case .risky: .red
        case .unknown: .secondary
        }
    }
}

private struct HardwareSummaryCard: View {
    let profile: HardwareProfile
    @Binding var simulation: HardwareSimulationPreset
    let activeModel: LocalModel?

    private var usedFraction: Double {
        guard let activeModel, profile.safeModelBudgetBytes > 0 else { return 0 }
        return min(1.0, Double(activeModel.estimatedVRAMBytes) / Double(profile.safeModelBudgetBytes))
    }

    private var diagnostic: (title: String, detail: String, recommendedContext: Int) {
        HardwareAdvisor.diagnosticHeadline(for: profile)
    }

    private var activeOverBudget: Bool {
        guard let activeModel else { return false }
        return profile.fit(for: activeModel.fileSizeBytes) == .risky
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill((simulation == .actualMac ? Color.accentColor : Color.orange).opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: simulation == .actualMac ? "memorychip" : "desktopcomputer.trianglebadge.exclamationmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(simulation == .actualMac ? Color.accentColor : .orange)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.cpuBrand)
                            .font(.system(size: 14, weight: .semibold))
                        Text(
                            String(format: "%.0f GB RAM total  ·  %.1f GB Metal VRAM  ·  Contexto auto: %d tokens",
                                   Double(profile.totalMemoryBytes) / 1_073_741_824,
                                   Double(profile.usableVRAMBytes) / 1_073_741_824,
                                   diagnostic.recommendedContext)
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Picker("Evaluar en", selection: $simulation) {
                    ForEach(HardwareSimulationPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 175)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(diagnostic.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(simulation == .mac8GB ? .orange : .primary)
                Text(diagnostic.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let activeModel {
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: activeOverBudget
                                            ? [.orange, .red]
                                            : [Color.accentColor, .green],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(12, geo.size.width * usedFraction))
                        }
                    }
                    .frame(height: 7)

                    HStack {
                        Text("\(activeModel.displayName) · \(ModelRow.formatBytes(activeModel.estimatedVRAMBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(
                            activeOverBudget
                                ? "Excede el presupuesto seguro de esta Mac (causaría swap)"
                                : "\(Int(usedFraction * 100))% del presupuesto seguro"
                        )
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(activeOverBudget ? .red : .secondary)
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    simulation == .actualMac ? Color.primary.opacity(0.08) : Color.orange.opacity(0.35),
                    lineWidth: 1
                )
        )
    }
}
