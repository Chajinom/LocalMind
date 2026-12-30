import SwiftUI
import AppKit
import CoreDomain

extension BotAccentColor {
    var swiftUIColor: Color {
        switch self {
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .teal: .teal
        case .red: .red
        case .blue: .blue
        case .indigo: .indigo
        case .pink: .pink
        }
    }
}

// MARK: - Reusable Bot Avatar

struct BotAvatarBadge: View {
    let bot: AgentPersona
    var size: CGFloat = 34

    var body: some View {
        let color = bot.accentColor.swiftUIColor
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.15))
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(color.opacity(0.32), lineWidth: 1)
                )
            Image(systemName: bot.icon)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(color)
        }
    }
}

// MARK: - Interactive "Meet Your Team" Card (Empty Chat · Director)

struct TeamGreetingCard: View {
    @Environment(AppState.self) private var appState
    let onSelectPrompt: (String) -> Void

    private var specialists: [AgentPersona] {
        appState.personas.filter { !$0.isOrchestrator }
    }

    private var director: AgentPersona {
        appState.personas.first(where: { $0.isOrchestrator }) ?? .director
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        BotAvatarBadge(bot: director, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hola, soy \(director.name)")
                                .font(.system(size: 19, weight: .semibold, design: .rounded))
                            Text("Pregúntame lo que necesites o elige un Bot de tu equipo para trabajar directo con él.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Conoce a tu equipo")
                                .font(.system(size: 14.5, weight: .semibold))
                            Text("Cada Bot tiene su propia personalidad, carpeta y herramientas. Puedes cambiar o crear más cuando quieras.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            appState.showCreateBotSheet = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .bold))
                                Text("Nuevo Bot")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    Divider().opacity(0.5)

                    ForEach(Array(specialists.enumerated()), id: \.element.id) { idx, bot in
                        TeamMemberCardRow(
                            bot: bot,
                            onSelect: {
                                appState.activePersona = bot
                            },
                            onEdit: {
                                appState.botBeingEdited = bot
                            }
                        )
                        if idx < specialists.count - 1 {
                            Divider()
                                .opacity(0.4)
                                .padding(.leading, 62)
                        }
                    }

                    Divider().opacity(0.5)

                    TeamMemberCardRow(
                        bot: director,
                        onSelect: {
                            appState.activePersona = director
                        },
                        onEdit: {
                            appState.botBeingEdited = director
                        }
                    )
                }
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )

                if !director.starterPrompts.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("PRUEBA DELEGARLE AL DIRECTOR")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 4)

                        ForEach(director.starterPrompts, id: \.self) { prompt in
                            BotStarterPromptButton(
                                icon: "sparkles",
                                color: director.accentColor.swiftUIColor,
                                text: prompt
                            ) {
                                onSelectPrompt(prompt)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 28)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct TeamMemberCardRow: View {
    let bot: AgentPersona
    let onSelect: () -> Void
    let onEdit: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            BotAvatarBadge(bot: bot, size: 36)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(bot.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if bot.isOrchestrator {
                        Text("Orquestador")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(bot.accentColor.swiftUIColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(bot.accentColor.swiftUIColor)
                    }
                }
                Text(bot.tagline.isEmpty ? String(bot.systemInstructions.prefix(90)) : bot.tagline)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if hovering {
                Button {
                    onEdit()
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Editar Bot")
            }

            Text(bot.effectiveBadgeLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.7)
                )

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(hovering ? Color.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { onSelect() }
    }
}

// MARK: - Focused Specialist Welcome View (Empty Chat · Non-Orchestrator Bot)

struct SelectedBotWelcomeCard: View {
    @Environment(AppState.self) private var appState
    let bot: AgentPersona
    let onSelectPrompt: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 24)

                BotAvatarBadge(bot: bot, size: 58)

                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Text(bot.name)
                            .font(.system(size: 23, weight: .semibold, design: .rounded))
                        Text(bot.effectiveBadgeLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(bot.accentColor.swiftUIColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(bot.accentColor.swiftUIColor)
                    }

                    Text(bot.tagline.isEmpty ? bot.systemInstructions : bot.tagline)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }

                // Capability & folder strip
                HStack(spacing: 6) {
                    if let folder = bot.workingFolderPath, !folder.isEmpty {
                        Label(folder, systemImage: "folder.fill")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                    }

                    if bot.allowedToolGroups.isEmpty {
                        Label("Todas las herramientas", systemImage: "wrench.and.screwdriver")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                    } else {
                        ForEach(bot.allowedToolGroups.prefix(4)) { group in
                            Label(group.shortBadge, systemImage: group.icon)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(bot.accentColor.swiftUIColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(bot.accentColor.swiftUIColor.opacity(0.1), in: Capsule())
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        appState.activePersona = appState.personas.first(where: { $0.isOrchestrator }) ?? .director
                    } label: {
                        Label("Ver todo el equipo", systemImage: "chevron.left")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        appState.botBeingEdited = bot
                    } label: {
                        Label("Configurar Bot", systemImage: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                let prompts = bot.starterPrompts.isEmpty
                    ? ["¿En qué me puedes ayudar hoy como \(bot.name)?"]
                    : bot.starterPrompts

                VStack(spacing: 8) {
                    ForEach(prompts, id: \.self) { prompt in
                        BotStarterPromptButton(
                            icon: bot.icon,
                            color: bot.accentColor.swiftUIColor,
                            text: prompt
                        ) {
                            onSelectPrompt(prompt)
                        }
                    }
                }
                .frame(maxWidth: 500)
                .padding(.top, 4)

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct BotStarterPromptButton: View {
    let icon: String
    let color: Color
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 24, height: 24)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(hovering ? 1 : 0.45)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.065 : 0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(hovering ? 0.13 : 0.07), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Sidebar Team Roster Row

struct SidebarBotRow: View {
    let bot: AgentPersona
    let isActive: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            BotAvatarBadge(bot: bot, size: 22)

            Text(bot.name)
                .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if isHovering {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(3)
                }
                .buttonStyle(.plain)
                .help("Editar \(bot.name)")
            } else {
                Text(bot.effectiveBadgeLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.05), in: Capsule())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isActive
                        ? bot.accentColor.swiftUIColor.opacity(0.14)
                        : (isHovering ? Color.primary.opacity(0.05) : Color.clear)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Complete Bot Creator & Editor Sheet

struct BotEditorSheet: View {
    let existingBot: AgentPersona?
    let collections: [KnowledgeCollection]
    let onSave: (AgentPersona) -> Void
    let onDelete: ((UUID) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var tagline: String
    @State private var badgeLabel: String
    @State private var icon: String
    @State private var accentColor: BotAccentColor
    @State private var instructions: String
    @State private var workingFolderPath: String
    @State private var unrestrictedTools: Bool
    @State private var selectedToolGroups: Set<BotToolGroup>
    @State private var accessAllCollections: Bool
    @State private var selectedCollectionIDs: Set<UUID>
    @State private var starterPrompt1: String
    @State private var starterPrompt2: String

    private let curatedIcons: [String] = [
        "sparkles", "envelope.badge.shield.half.filled", "calendar", "folder.fill",
        "dot.radiowaves.left.and.right", "hammer.fill", "briefcase.fill", "eye.fill",
        "film.fill", "book.closed.fill", "magnifyingglass", "terminal.fill",
        "cart.fill", "cross.case.fill", "music.note", "cpu.fill"
    ]

    init(
        existingBot: AgentPersona? = nil,
        collections: [KnowledgeCollection],
        onSave: @escaping (AgentPersona) -> Void,
        onDelete: ((UUID) -> Void)? = nil
    ) {
        self.existingBot = existingBot
        self.collections = collections
        self.onSave = onSave
        self.onDelete = onDelete

        _name = State(initialValue: existingBot?.name ?? "")
        _tagline = State(initialValue: existingBot?.tagline ?? "")
        _badgeLabel = State(initialValue: existingBot?.badgeLabel ?? "")
        _icon = State(initialValue: existingBot?.icon ?? "sparkles")
        _accentColor = State(initialValue: existingBot?.accentColor ?? .indigo)
        _instructions = State(initialValue: existingBot?.systemInstructions ?? "Eres un Bot especialista de LocalMind. Sigue con precisión los criterios del usuario, verifica siempre con tus herramientas antes de responder y nunca ejecutes acciones destructivas sin aprobación.")
        _workingFolderPath = State(initialValue: existingBot?.workingFolderPath ?? "")
        _unrestrictedTools = State(initialValue: existingBot?.allowedToolGroups.isEmpty ?? false)
        _selectedToolGroups = State(initialValue: Set(existingBot?.allowedToolGroups ?? [.web, .files, .knowledge]))
        _accessAllCollections = State(initialValue: existingBot?.isAllCollections ?? true)
        _selectedCollectionIDs = State(initialValue: Set(existingBot?.scopedCollectionIDs ?? []))
        _starterPrompt1 = State(initialValue: existingBot?.starterPrompts.first ?? "")
        _starterPrompt2 = State(initialValue: existingBot?.starterPrompts.dropFirst().first ?? "")
    }

    private func applyTemplate(_ tpl: AgentPersona.CustomTemplate) {
        name = tpl.title == "Bot en Blanco" ? "" : tpl.title
        tagline = tpl.tagline
        badgeLabel = tpl.badgeLabel
        icon = tpl.icon
        accentColor = tpl.accentColor
        instructions = tpl.instructions
        unrestrictedTools = tpl.allowedToolGroups.isEmpty
        selectedToolGroups = Set(tpl.allowedToolGroups)
        starterPrompt1 = tpl.starterPrompts.first ?? ""
        starterPrompt2 = tpl.starterPrompts.dropFirst().first ?? ""
    }

    private func chooseWorkingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Asignar carpeta al Bot"
        if panel.runModal() == .OK, let url = panel.url {
            workingFolderPath = url.path
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(existingBot == nil ? "Crear nuevo Bot de tu equipo" : "Configurar Bot · \(existingBot!.name)")
                        .font(.system(size: 16.5, weight: .semibold))
                    Text("Dale personalidad, herramientas autorizadas y su propia carpeta de trabajo.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if existingBot == nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("PLANTILLAS RÁPIDAS (OPCIONAL)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(AgentPersona.customTemplates) { tpl in
                                        Button {
                                            applyTemplate(tpl)
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: tpl.icon)
                                                    .font(.system(size: 11.5, weight: .semibold))
                                                    .foregroundStyle(tpl.accentColor.swiftUIColor)
                                                Text(tpl.title)
                                                    .font(.system(size: 12, weight: .medium))
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(tpl.accentColor.swiftUIColor.opacity(0.1), in: Capsule())
                                            .overlay(Capsule().strokeBorder(tpl.accentColor.swiftUIColor.opacity(0.25), lineWidth: 0.8))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // Identity row
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Nombre del Bot")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("Ej. Cazador de Empleo, CineBot", text: $name)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Etiqueta corta")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("Ej. Empleo, Web", text: $badgeLabel)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 130)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Descripción corta (aparece en la tarjeta de tu equipo)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("Ej. Busca vacantes remotas de Swift y me muestra solo las que encajan.", text: $tagline)
                            .textFieldStyle(.roundedBorder)
                    }

                    // Icon + Accent Color
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Ícono y color")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                            ForEach(curatedIcons, id: \.self) { sym in
                                Button {
                                    icon = sym
                                } label: {
                                    Image(systemName: sym)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 30)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(icon == sym ? accentColor.swiftUIColor.opacity(0.2) : Color.primary.opacity(0.05))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(icon == sym ? accentColor.swiftUIColor.opacity(0.5) : Color.clear, lineWidth: 1)
                                        )
                                        .foregroundStyle(icon == sym ? accentColor.swiftUIColor : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 8) {
                            ForEach(BotAccentColor.allCases) { col in
                                Button {
                                    accentColor = col
                                } label: {
                                    Circle()
                                        .fill(col.swiftUIColor)
                                        .frame(width: 20, height: 20)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(.white, lineWidth: accentColor == col ? 2.5 : 0)
                                                .padding(2)
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(col.swiftUIColor, lineWidth: accentColor == col ? 1.5 : 0)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(col.displayName)
                            }
                        }
                    }

                    // Personality & Instructions
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Personalidad, criterios e instrucciones")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $instructions)
                            .font(.system(size: 12.5))
                            .frame(height: 92)
                            .padding(6)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8)
                            )
                    }

                    // Working Folder
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Carpeta de trabajo por defecto (opcional)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("Ej. ~/Downloads o ruta de un proyecto", text: $workingFolderPath)
                                .textFieldStyle(.roundedBorder)
                            Button("Elegir…", action: chooseWorkingFolder)
                            if !workingFolderPath.isEmpty {
                                Button {
                                    workingFolderPath = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Tool Capability Groups (authoritative per-Bot permissions)
                    if existingBot?.isOrchestrator != true {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Permitir acceso a TODAS las herramientas del sistema", isOn: $unrestrictedTools)
                                .font(.system(size: 12.5, weight: .medium))

                            if !unrestrictedTools {
                                Text("Herramientas exclusivas autorizadas para este Bot:")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                                    ForEach(BotToolGroup.allCases) { group in
                                        let enabled = selectedToolGroups.contains(group)
                                        Button {
                                            if enabled {
                                                selectedToolGroups.remove(group)
                                            } else {
                                                selectedToolGroups.insert(group)
                                            }
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(enabled ? accentColor.swiftUIColor : .secondary)
                                                Image(systemName: group.icon)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(enabled ? accentColor.swiftUIColor : .secondary)
                                                Text(group.title)
                                                    .font(.system(size: 11.5, weight: enabled ? .semibold : .regular))
                                                    .foregroundStyle(enabled ? .primary : .secondary)
                                                    .lineLimit(1)
                                                Spacer()
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 7)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(enabled ? accentColor.swiftUIColor.opacity(0.11) : Color.primary.opacity(0.035))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(enabled ? accentColor.swiftUIColor.opacity(0.32) : Color.primary.opacity(0.07), lineWidth: 0.8)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // Second Brain RAG scope
                    if !collections.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Consultar todo el Segundo Cerebro", isOn: $accessAllCollections)
                                .font(.system(size: 12.5, weight: .medium))
                            if !accessAllCollections {
                                ForEach(collections) { col in
                                    Toggle(
                                        "\(col.name) (\(col.documentCount) docs)",
                                        isOn: Binding(
                                            get: { selectedCollectionIDs.contains(col.id) },
                                            set: { checked in
                                                if checked { selectedCollectionIDs.insert(col.id) } else { selectedCollectionIDs.remove(col.id) }
                                            }
                                        )
                                    )
                                    .font(.system(size: 12))
                                }
                            }
                        }
                    }

                    // Starter prompts
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Accesos rápidos al abrir chat con este Bot (opcional)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("Sugerencia 1 (ej. Busca vacantes remotas de Swift de esta semana)", text: $starterPrompt1)
                            .textFieldStyle(.roundedBorder)
                        TextField("Sugerencia 2 (opcional)", text: $starterPrompt2)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }

            Divider()

            // Footer buttons
            HStack {
                if let existingBot, !existingBot.isOrchestrator, let onDelete {
                    Button(role: .destructive) {
                        onDelete(existingBot.id)
                        dismiss()
                    } label: {
                        Label("Eliminar Bot", systemImage: "trash")
                    }
                }
                Spacer()
                Button("Cancelar") { dismiss() }
                Button(existingBot == nil ? "Crear Bot" : "Guardar cambios") {
                    let prompts = [starterPrompt1, starterPrompt2]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanFolder = workingFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bot = AgentPersona(
                        id: existingBot?.id ?? UUID(),
                        name: cleanName,
                        icon: icon,
                        tagline: tagline.trimmingCharacters(in: .whitespacesAndNewlines),
                        badgeLabel: badgeLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                        accentColor: accentColor,
                        isOrchestrator: existingBot?.isOrchestrator ?? false,
                        isBuiltInTeam: existingBot?.isBuiltInTeam ?? false,
                        systemInstructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines),
                        workingFolderPath: cleanFolder.isEmpty ? nil : cleanFolder,
                        allowedToolGroups: unrestrictedTools ? [] : BotToolGroup.allCases.filter { selectedToolGroups.contains($0) },
                        scopedCollectionIDs: accessAllCollections ? [] : Array(selectedCollectionIDs),
                        starterPrompts: prompts
                    )
                    onSave(bot)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: 640)
    }
}
