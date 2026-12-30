import SwiftUI
import CoreDomain
import AgentHarness

struct CommandPaletteOverlay: View {
    @Environment(AppState.self) private var appState
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    private enum PaletteCategory: String {
        case actions = "Acciones rápidas"
        case chats = "Conversaciones"
        case models = "Modelos"
        case skills = "Skills (SKILL.md)"
        case memories = "Memoria Viva"
    }

    private struct PaletteItem: Identifiable {
        let id: String
        let category: PaletteCategory
        let title: String
        let subtitle: String
        let icon: String
        let tint: Color
        let badge: String?
        let run: () -> Void
    }

    private var filteredItems: [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var items: [PaletteItem] = []

        // 1. Quick actions
        let actions: [PaletteItem] = [
            PaletteItem(
                id: "act.new_chat",
                category: .actions,
                title: "Nueva conversación",
                subtitle: "Crear un chat limpio (⌘N)",
                icon: "square.and.pencil",
                tint: .accentColor,
                badge: "⌘N",
                run: {
                    Task {
                        appState.sidebarSection = .chats
                        await appState.newConversation()
                    }
                }
            ),
            PaletteItem(
                id: "act.compact",
                category: .actions,
                title: "Compactar chat actual",
                subtitle: "Comprime turnos antiguos y libera ventana de contexto",
                icon: "arrow.down.right.and.arrow.up.left",
                tint: .orange,
                badge: "\(Int((appState.contextUsageFraction * 100).rounded()))%",
                run: {
                    Task { await appState.compactCurrentConversationNow() }
                }
            ),
            PaletteItem(
                id: "act.code",
                category: .actions,
                title: "Abrir Taller de Código",
                subtitle: "Constructor autónomo, Vista Previa Web y Snapshots",
                icon: "chevron.left.forwardslash.chevron.right",
                tint: .blue,
                badge: nil,
                run: { appState.sidebarSection = .code }
            ),
            PaletteItem(
                id: "act.knowledge",
                category: .actions,
                title: "Abrir Segundo Cerebro",
                subtitle: "Biblioteca RAG local y búsqueda documental",
                icon: "books.vertical",
                tint: .purple,
                badge: nil,
                run: { appState.sidebarSection = .knowledge }
            ),
            PaletteItem(
                id: "act.memory",
                category: .actions,
                title: "Abrir Memoria Viva",
                subtitle: "Identidad, hechos aprendidos y recuerdos persistentes",
                icon: "brain.head.profile",
                tint: .pink,
                badge: "\(appState.memories.count)",
                run: { appState.sidebarSection = .memory }
            ),
            PaletteItem(
                id: "act.models",
                category: .actions,
                title: "Abrir Hub de Modelos",
                subtitle: "Modelos locales GGUF y nube OpenRouter",
                icon: "cpu",
                tint: .teal,
                badge: nil,
                run: { appState.sidebarSection = .models }
            ),
            PaletteItem(
                id: "act.toggle_agent",
                category: .actions,
                title: appState.agentModeEnabled ? "Desactivar Modo Agente" : "Activar Modo Agente",
                subtitle: "Alternar herramientas del Harness agéntico",
                icon: "wrench.and.screwdriver.fill",
                tint: .indigo,
                badge: appState.agentModeEnabled ? "ON" : "OFF",
                run: { appState.agentModeEnabled.toggle() }
            ),
        ]
        items.append(contentsOf: actions)

        // 2. Conversations
        for conv in appState.conversations.prefix(30) {
            items.append(
                PaletteItem(
                    id: "conv.\(conv.id.uuidString)",
                    category: .chats,
                    title: conv.title.isEmpty ? "Conversación sin título" : conv.title,
                    subtitle: conv.updatedAt.formatted(date: .abbreviated, time: .shortened),
                    icon: "bubble.left.and.bubble.right",
                    tint: .accentColor,
                    badge: conv.id == appState.selectedConversationID ? "Actual" : nil,
                    run: {
                        appState.sidebarSection = .chats
                        Task { await appState.selectConversation(conv.id) }
                    }
                )
            )
        }

        // 3. Models (local + cloud)
        for model in (appState.models + appState.availableCloudModels) {
            let isActive = appState.activeModel?.id == model.id
            let sizeStr = ByteCountFormatter.string(fromByteCount: model.fileSizeBytes, countStyle: .file)
            items.append(
                PaletteItem(
                    id: "model.\(model.id.uuidString)",
                    category: .models,
                    title: appState.shortName(for: model),
                    subtitle: model.isCloud ? "Nube OpenRouter · \(model.registryTag ?? "")" : "Local · \(sizeStr)",
                    icon: model.isCloud ? "cloud.fill" : "cpu",
                    tint: model.isCloud ? .blue : .green,
                    badge: isActive ? "Activo" : nil,
                    run: {
                        Task { await appState.selectModel(model) }
                    }
                )
            )
        }

        // 4. Skills
        for skill in appState.installedSkills {
            let isOn = appState.activeSkillSlugsForCurrentChat.contains(skill.slug)
            items.append(
                PaletteItem(
                    id: "skill.\(skill.slug)",
                    category: .skills,
                    title: skill.name,
                    subtitle: skill.description,
                    icon: "book.closed.fill",
                    tint: .indigo,
                    badge: isOn ? "Activa" : "Apagada",
                    run: {
                        appState.toggleSkill(skill.slug)
                    }
                )
            )
        }

        // 5. Memories (only when user types a query so default list stays crisp)
        if !q.isEmpty {
            for mem in appState.memories.prefix(60) {
                items.append(
                    PaletteItem(
                        id: "mem.\(mem.id.uuidString)",
                        category: .memories,
                        title: mem.title,
                        subtitle: "[\(mem.path)] \(String(mem.content.prefix(90)))",
                        icon: "sparkles",
                        tint: .pink,
                        badge: nil,
                        run: {
                            appState.sidebarSection = .memory
                        }
                    )
                )
            }
        }

        if q.isEmpty {
            return Array(items.prefix(14))
        }
        return items.filter {
            $0.title.lowercased().contains(q)
            || $0.subtitle.lowercased().contains(q)
            || $0.category.rawValue.lowercased().contains(q)
        }
        .prefix(20)
        .map { $0 }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture {
                    dismiss()
                }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)

                    TextField("Buscar chats, modelos, skills, recuerdos o acciones…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($searchFocused)
                        .onSubmit {
                            executeSelected()
                        }

                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                Divider()

                let results = filteredItems
                if results.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("Sin resultados para \"\(query)\"")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(results.enumerated()), id: \.element.id) { idx, item in
                                    let isSelected = idx == min(selectedIndex, results.count - 1)
                                    Button {
                                        item.run()
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: item.icon)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(item.tint)
                                                .frame(width: 26, height: 26)
                                                .background(item.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .lineLimit(1)
                                                Text("\(item.category.rawValue) · \(item.subtitle)")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }

                                            Spacer()

                                            if let badge = item.badge {
                                                Text(badge)
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                    .foregroundStyle(item.tint)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2.5)
                                                    .background(item.tint.opacity(0.12), in: Capsule())
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)
                                    .onHover { hovering in
                                        if hovering { selectedIndex = idx }
                                    }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 380)
                        .onChange(of: selectedIndex) { _, newIdx in
                            if newIdx < results.count {
                                proxy.scrollTo(results[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }

                Divider()

                HStack(spacing: 14) {
                    Label("↑↓ navegar", systemImage: "arrow.up.arrow.down")
                    Label("↵ abrir", systemImage: "return")
                    Spacer()
                    Text("⌘K Paleta LocalMind")
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 28, y: 12)
            .padding(.top, 56)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            appState.refreshInstalledSkills()
            selectedIndex = 0
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onKeyPress(.downArrow) {
            let count = filteredItems.count
            if count > 0 {
                selectedIndex = (selectedIndex + 1) % count
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            let count = filteredItems.count
            if count > 0 {
                selectedIndex = (selectedIndex - 1 + count) % count
            }
            return .handled
        }
    }

    private func executeSelected() {
        let items = filteredItems
        guard !items.isEmpty else { return }
        let idx = min(selectedIndex, items.count - 1)
        items[idx].run()
        dismiss()
    }

    private func dismiss() {
        appState.showCommandPalette = false
    }
}
