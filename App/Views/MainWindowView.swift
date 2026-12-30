import SwiftUI
import CoreDomain

struct MainWindowView: View {
    @Environment(AppState.self) private var appState

    private var windowTitle: String {
        switch appState.sidebarSection {
        case .chats:
            if let title = appState.selectedConversation?.title, !title.isEmpty {
                return title
            }
            return "LocalMind"
        case .memory:
            return "Memoria Viva"
        case .knowledge:
            return "Segundo Cerebro"
        case .workflows:
            return "Flujos"
        case .code:
            return "Taller de Código"
        case .models:
            return String(localized: "models.title")
        }
    }

    var body: some View {
        NavigationSplitView {
            SidebarView()
        } detail: {
            Group {
                switch appState.sidebarSection {
                case .chats:
                    ChatView()
                case .memory:
                    MemoryBankView()
                case .knowledge:
                    SecondBrainView()
                case .workflows:
                    WorkflowsView()
                case .code:
                    CodeWorkshopView()
                case .models:
                    ModelHubView()
                }
            }
            .navigationTitle(windowTitle)
        }
        .frame(minWidth: 960, minHeight: 640)
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .principal) {
                    EngineStatusPill()
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) {
                    EngineStatusPill()
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appState.showCommandPalette.toggle()
                } label: {
                    Label("Buscar", systemImage: "magnifyingglass")
                }
                .help("Buscar chats, modelos, skills y comandos (⌘K)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await appState.newConversation() }
                } label: {
                    Label(String(localized: "chat.new"), systemImage: "square.and.pencil")
                }
                .help(String(localized: "chat.new") + " (⌘N)")
            }
        }
        .overlay {
            if appState.showCommandPalette {
                CommandPaletteOverlay()
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: Binding(
            get: { appState.showCreateBotSheet },
            set: { appState.showCreateBotSheet = $0 }
        )) {
            BotEditorSheet(
                existingBot: nil,
                collections: appState.knowledgeCollections,
                onSave: { bot in
                    Task { await appState.savePersona(bot) }
                }
            )
        }
        .sheet(item: Binding(
            get: { appState.botBeingEdited },
            set: { appState.botBeingEdited = $0 }
        )) { editingBot in
            BotEditorSheet(
                existingBot: editingBot,
                collections: appState.knowledgeCollections,
                onSave: { updated in
                    Task { await appState.savePersona(updated) }
                },
                onDelete: { id in
                    Task { await appState.deletePersona(id) }
                }
            )
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)],
                    spacing: 4
                ) {
                    SidebarNavTab(
                        title: String(localized: "sidebar.chats"),
                        icon: "bubble.left.and.text.bubble.right",
                        isSelected: appState.sidebarSection == .chats
                    ) {
                        appState.sidebarSection = .chats
                    }

                    SidebarNavTab(
                        title: "Memoria",
                        icon: "brain.head.profile",
                        badge: appState.memories.isEmpty ? nil : "\(appState.memories.count)",
                        isSelected: appState.sidebarSection == .memory
                    ) {
                        appState.sidebarSection = .memory
                    }

                    let totalChunks = appState.knowledgeCollections.reduce(0) { $0 + $1.chunkCount }
                    SidebarNavTab(
                        title: "Cerebro",
                        icon: "books.vertical",
                        badge: totalChunks == 0
                            ? nil
                            : (totalChunks >= 1000 ? String(format: "%.1fk", Double(totalChunks) / 1000.0) : "\(totalChunks)"),
                        isSelected: appState.sidebarSection == .knowledge
                    ) {
                        appState.sidebarSection = .knowledge
                    }

                    SidebarNavTab(
                        title: "Flujos",
                        icon: "arrow.triangle.branch",
                        badge: appState.workflows.isEmpty ? nil : "\(appState.workflows.count)",
                        isSelected: appState.sidebarSection == .workflows
                    ) {
                        appState.sidebarSection = .workflows
                    }

                    SidebarNavTab(
                        title: "Código",
                        icon: "chevron.left.forwardslash.chevron.right",
                        isSelected: appState.sidebarSection == .code
                    ) {
                        appState.sidebarSection = .code
                    }

                    SidebarNavTab(
                        title: String(localized: "sidebar.models"),
                        icon: "cpu",
                        badge: "\(appState.models.count)",
                        isSelected: appState.sidebarSection == .models
                    ) {
                        appState.sidebarSection = .models
                    }
                }
                .padding(5)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                Button {
                    Task { await appState.newConversation() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 15, weight: .semibold))
                        Text(String(localized: "chat.new"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("⌘N")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()
                .opacity(0.5)
                .padding(.horizontal, 12)

            // Team of Bots Roster (1-click contacts like Grok Bot / Osaurus)
            HStack {
                Text("TU EQUIPO")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    appState.showCreateBotSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Crear un nuevo Bot personalizado")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(appState.personas) { bot in
                        SidebarBotRow(
                            bot: bot,
                            isActive: appState.sidebarSection == .chats && appState.activePersona.id == bot.id,
                            onSelect: {
                                Task { await appState.selectBotForChat(bot) }
                            },
                            onEdit: {
                                appState.botBeingEdited = bot
                            }
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 205)

            Divider()
                .opacity(0.5)
                .padding(.horizontal, 12)

            HStack {
                Text(String(localized: "sidebar.conversations").uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)

            if appState.conversations.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left")
                        .font(.title3)
                        .foregroundStyle(.quaternary)
                    Text(String(localized: "sidebar.empty"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(appState.conversations) { conversation in
                            ConversationRow(conversation: conversation)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 235, ideal: 265, max: 330)
    }
}

private struct SidebarNavTab: View {
    let title: String
    let icon: String
    var badge: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(isSelected ? 0.12 : 0.07))
                        .clipShape(Capsule())
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(
                Group {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(.background)
                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                    }
                }
            )
            .foregroundStyle(isSelected ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ConversationRow: View {
    let conversation: Conversation
    @Environment(AppState.self) private var appState
    @State private var isHovering = false
    @State private var isEditing = false
    @State private var draftTitle = ""
    @FocusState private var titleFieldFocused: Bool

    private var isSelected: Bool {
        appState.sidebarSection == .chats && appState.selectedConversationID == conversation.id
    }

    private func beginRename() {
        draftTitle = conversation.title
        isEditing = true
        titleFieldFocused = true
    }

    private func commitRename() {
        let updated = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditing = false
        guard !updated.isEmpty, updated != conversation.title else { return }
        Task { await appState.renameConversation(conversation.id, to: updated) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isSelected ? "bubble.left.fill" : "bubble.left")
                .font(.system(size: 11.5))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.7))

            if isEditing {
                TextField("Nombre del chat…", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .focused($titleFieldFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { isEditing = false }
            } else {
                Text(conversation.title.isEmpty
                     ? String(localized: "chat.untitled")
                     : conversation.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }

            Spacer(minLength: 4)

            if isEditing {
                Button {
                    commitRename()
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            } else if isHovering {
                HStack(spacing: 2) {
                    Button {
                        beginRename()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Renombrar conversación")

                    Button {
                        Task { await appState.deleteConversation(conversation.id) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "chat.delete"))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.14)
                        : (isHovering ? Color.primary.opacity(0.05) : Color.clear)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            guard !isEditing else { return }
            Task { await appState.selectConversation(conversation.id) }
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .onChange(of: titleFieldFocused) { _, focused in
            if !focused && isEditing { commitRename() }
        }
        .contextMenu {
            Button {
                beginRename()
            } label: {
                Label("Renombrar conversación…", systemImage: "pencil")
            }

            Divider()

            Button(role: .destructive) {
                Task { await appState.deleteConversation(conversation.id) }
            } label: {
                Label(String(localized: "chat.delete"), systemImage: "trash")
            }
        }
    }
}

// MARK: - Top Liquid Glass Model Pill & Switcher

struct EngineStatusPill: View {
    @Environment(AppState.self) private var appState
    @State private var showPicker = false

    var body: some View {
        Button {
            showPicker.toggle()
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(statusColor.opacity(0.28))
                        .frame(width: 13, height: 13)
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                }

                if let model = appState.activeModel, appState.engineStatus == .ready {
                    Image(systemName: appState.iconName(for: model))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(model.isCloud ? Color.blue : Color.accentColor)
                }

                Text(statusText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if appState.isActiveModelCloud && appState.engineStatus == .ready {
                    Text("Nube · \(CloudCostFormatter.formatUSD(appState.cloudUsageSummary.todayUSD))")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(appState.isOverMonthlyCloudBudget ? .orange : .blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background((appState.isOverMonthlyCloudBudget ? Color.orange : Color.blue).opacity(0.12))
                        .clipShape(Capsule())
                } else if let tps = appState.tokensPerSecond, appState.engineStatus == .ready {
                    Text("\(tps, specifier: "%.0f") t/s")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07))
                        .clipShape(Capsule())
                }

                if appState.engineStatus == .starting || appState.isGenerating {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .fixedSize(horizontal: true, vertical: false)
            .modifier(LiquidGlassCapsuleModifier())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(appState.activeModel.map { "Modelo activo: \($0.displayName) — haz clic para cambiar o personalizar" } ?? "Seleccionar modelo")
        .popover(isPresented: $showPicker, arrowEdge: .bottom) {
            ModelQuickPopover(isPresented: $showPicker)
                .environment(appState)
        }
    }

    private var statusColor: Color {
        switch appState.engineStatus {
        case .ready: appState.isActiveModelCloud ? .blue : .green
        case .starting: .orange
        case .failed: .red
        case .stopped: .gray
        }
    }

    private var statusText: String {
        switch appState.engineStatus {
        case .ready:
            if let model = appState.activeModel {
                return appState.shortName(for: model)
            }
            return String(localized: "engine.ready")
        case .starting:
            return String(localized: "engine.loading")
        case .failed:
            return String(localized: "engine.failed")
        case .stopped:
            return String(localized: "engine.stopped")
        }
    }
}

private struct ModelQuickPopover: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    @State private var editingModelID: UUID?
    @State private var aliasDraft = ""
    @State private var iconDraft = "sparkles"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(localized: "models.local"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(appState.hardwareProfile.cpuBrand)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)

            if let err = appState.engineError, !err.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 6)
            }

            if appState.models.isEmpty {
                Text(String(localized: "models.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
            } else {
                VStack(spacing: 5) {
                    ForEach(appState.models) { model in
                        let isActive = appState.activeModel?.id == model.id
                        let isCustomizing = editingModelID == model.id
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Button {
                                    isPresented = false
                                    Task { await appState.selectModel(model) }
                                } label: {
                                    HStack(spacing: 10) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(isActive ? Color.green.opacity(0.16) : Color.primary.opacity(0.06))
                                                .frame(width: 26, height: 26)
                                            Image(systemName: appState.iconName(for: model))
                                                .foregroundStyle(isActive ? Color.green : Color.accentColor)
                                                .font(.system(size: 12.5, weight: .semibold))
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 5) {
                                                Text(appState.shortName(for: model))
                                                    .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                                    .lineLimit(1)
                                                if model.isMultimodal {
                                                    Image(systemName: "eye.fill")
                                                        .font(.system(size: 10))
                                                        .foregroundStyle(.blue)
                                                }
                                                ForEach(model.tags, id: \.self) { tag in
                                                    Text(tag.rawValue)
                                                        .font(.system(size: 8.5, weight: .semibold))
                                                        .foregroundStyle(tagColor(tag))
                                                        .padding(.horizontal, 4)
                                                        .padding(.vertical, 1)
                                                        .background(tagColor(tag).opacity(0.14), in: Capsule())
                                                }
                                            }
                                            Text("\(ModelRow.formatBytes(model.fileSizeBytes)) · \(model.displayName)")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }

                                        Spacer(minLength: 6)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                FitBadge(fit: model.hardwareFit)

                                Button {
                                    if isCustomizing {
                                        editingModelID = nil
                                    } else {
                                        aliasDraft = appState.shortName(for: model)
                                        iconDraft = appState.iconName(for: model)
                                        editingModelID = model.id
                                    }
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(isCustomizing ? Color.accentColor : .secondary)
                                        .padding(5)
                                        .background(Color.primary.opacity(0.05), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("Personalizar apodo e ícono")
                            }

                            if isCustomizing {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        TextField("Apodo (ej. Jarvis, Velocista)…", text: $aliasDraft)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(size: 12))
                                            .onSubmit {
                                                appState.setModelAppearance(for: model, alias: aliasDraft, icon: iconDraft)
                                                editingModelID = nil
                                            }
                                        Button("Guardar") {
                                            appState.setModelAppearance(for: model, alias: aliasDraft, icon: iconDraft)
                                            editingModelID = nil
                                        }
                                        .controlSize(.small)
                                    }

                                    HStack(spacing: 5) {
                                        ForEach(GenerationPreferences.curatedModelIcons, id: \.self) { sym in
                                            Button {
                                                iconDraft = sym
                                            } label: {
                                                Image(systemName: sym)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .frame(width: 24, height: 24)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                            .fill(iconDraft == sym ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05))
                                                    )
                                                    .foregroundStyle(iconDraft == sym ? Color.accentColor : .secondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        Spacer()
                                        Button("Reset") {
                                            appState.setModelAppearance(for: model, alias: "", icon: "")
                                            editingModelID = nil
                                        }
                                        .font(.caption2)
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isActive ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
                        )
                    }
                }
            }

            Divider()

            // Cloud section (OpenRouter — optional pay-per-use frontier models)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Nube · OpenRouter", systemImage: "cloud.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                    Spacer()
                    if appState.hasOpenRouterKey {
                        Text("Hoy \(CloudCostFormatter.formatUSD(appState.cloudUsageSummary.todayUSD)) · Mes \(CloudCostFormatter.formatUSD(appState.cloudUsageSummary.monthUSD))")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(appState.isOverMonthlyCloudBudget ? .orange : .secondary)
                    }
                }
                .padding(.horizontal, 10)

                if !appState.preferences.openRouterEnabled {
                    Text("Modo 100% local activo. Activa la nube en Ajustes (⌘,) cuando necesites un modelo grande.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                } else if !appState.hasOpenRouterKey {
                    Text("Agrega tu API Key en Ajustes (⌘,) → Nube & Costos para usar Gemini, DeepSeek o Claude en proyectos grandes.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                } else if appState.availableCloudModels.isEmpty {
                    Text("Activa al menos un modelo en Ajustes (⌘,) → Nube & Costos.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)
                } else {
                    VStack(spacing: 4) {
                        ForEach(appState.availableCloudModels) { cloudModel in
                            let isActive = appState.activeModel?.id == cloudModel.id
                            Button {
                                isPresented = false
                                Task { await appState.selectModel(cloudModel) }
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isActive ? Color.blue.opacity(0.18) : Color.blue.opacity(0.08))
                                            .frame(width: 26, height: 26)
                                        Image(systemName: "cloud.fill")
                                            .foregroundStyle(.blue)
                                            .font(.system(size: 12, weight: .semibold))
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(appState.shortName(for: cloudModel))
                                                .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                                .lineLimit(1)
                                            if cloudModel.isMultimodal {
                                                Image(systemName: "eye.fill")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.blue)
                                            }
                                        }
                                        Text(cloudModel.cloudModelID ?? cloudModel.displayName)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer(minLength: 6)

                                    if let pricing = cloudModel.pricingSummary {
                                        Text(pricing)
                                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(pricing == "Gratis" ? .green : .blue)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background((pricing == "Gratis" ? Color.green : Color.blue).opacity(0.12), in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? Color.blue.opacity(0.12) : Color.primary.opacity(0.03))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider()

            Button {
                isPresented = false
                appState.sidebarSection = .models
            } label: {
                HStack {
                    Label(String(localized: "models.manage"), systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(width: 375)
    }
}

private struct LiquidGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8)
                )
        }
    }
}


/// Badge color per tag kind — caution hues for experimental/heavy, neutral otherwise.
private func tagColor(_ tag: ModelTag) -> Color {
    switch tag {
    case .experimental: .orange
    case .heavy: .red
    case .coder: .purple
    case .medical: .pink
    case .light: .green
    case .cloud: .blue
    }
}
