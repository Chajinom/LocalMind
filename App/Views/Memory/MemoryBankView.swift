import SwiftUI
import CoreDomain

struct MemoryBankView: View {
    @Environment(AppState.self) private var appState
    @State private var searchQuery = ""
    @State private var selectedCategory: MemoryCategory? = nil
    @State private var displayedMemories: [MemoryItem] = []
    @State private var showNewMemoryForm = false

    private var coreTier1Count: Int {
        appState.memories.filter(\.isCoreTier1).count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                MemoryHeaderBanner(
                    totalCount: appState.memories.count,
                    coreCount: coreTier1Count,
                    showCreateForm: $showNewMemoryForm
                )

                if showNewMemoryForm {
                    NewMemoryFormCard(isPresented: $showNewMemoryForm) { path, category, title, content, importance, pinned in
                        Task {
                            await appState.saveManualMemory(
                                path: path,
                                category: category,
                                title: title,
                                content: content,
                                importance: importance,
                                isPinned: pinned
                            )
                            await reloadFiltered()
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Hybrid Search + Category Filters
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)

                        TextField("Buscar por significado o palabra clave (FTS5 + Vector)…", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5))
                            .onChange(of: searchQuery) { _, _ in
                                Task { await reloadFiltered() }
                            }

                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            CategoryFilterPill(
                                label: "Todos (\(appState.memories.count))",
                                icon: "square.grid.2x2",
                                isSelected: selectedCategory == nil
                            ) {
                                selectedCategory = nil
                                Task { await reloadFiltered() }
                            }

                            ForEach(MemoryCategory.allCases) { category in
                                CategoryFilterPill(
                                    label: Self.categoryTitle(category),
                                    icon: Self.categoryIcon(category),
                                    isSelected: selectedCategory == category
                                ) {
                                    selectedCategory = category
                                    Task { await reloadFiltered() }
                                }
                            }
                        }
                    }
                }

                if displayedMemories.isEmpty {
                    EmptyMemoryStateView(hasQuery: !searchQuery.isEmpty || selectedCategory != nil) {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            showNewMemoryForm = true
                        }
                    }
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(displayedMemories) { item in
                            MemoryItemCard(
                                item: item,
                                onTogglePin: {
                                    Task {
                                        await appState.toggleMemoryPin(item.id)
                                        await reloadFiltered()
                                    }
                                },
                                onDelete: {
                                    Task {
                                        await appState.deleteMemory(item.id)
                                        await reloadFiltered()
                                    }
                                }
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: 780)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task {
            await appState.refreshMemories()
            await reloadFiltered()
        }
        .onChange(of: appState.memories) { _, _ in
            Task { await reloadFiltered() }
        }
    }

    private func reloadFiltered() async {
        displayedMemories = await appState.searchMemories(query: searchQuery, category: selectedCategory)
    }

    static func categoryTitle(_ category: MemoryCategory) -> String {
        switch category {
        case .identity: "Identidad"
        case .preferences: "Preferencias"
        case .project: "Proyectos"
        case .decision: "Decisiones"
        case .episode: "Episodios"
        }
    }

    static func categoryIcon(_ category: MemoryCategory) -> String {
        switch category {
        case .identity: "person.text.rectangle"
        case .preferences: "slider.horizontal.3"
        case .project: "hammer.fill"
        case .decision: "checkmark.seal.fill"
        case .episode: "clock.arrow.circlepath"
        }
    }

    static func categoryColor(_ category: MemoryCategory) -> Color {
        switch category {
        case .identity: .purple
        case .preferences: .blue
        case .project: .teal
        case .decision: .orange
        case .episode: .indigo
        }
    }
}

// MARK: - Header Banner

private struct MemoryHeaderBanner: View {
    let totalCount: Int
    let coreCount: Int
    @Binding var showCreateForm: Bool

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.purple.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.purple)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Lo que sé de ti · Memoria Viva de 3 Niveles")
                    .font(.system(size: 15.5, weight: .semibold))
                Text("\(coreCount) recuerdos nucleares (Nivel 1 siempre activos) · \(totalCount) recuerdos totales indexados con FTS5 + Vectores")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    showCreateForm.toggle()
                }
            } label: {
                Label(showCreateForm ? "Cerrar" : "Nuevo recuerdo", systemImage: showCreateForm ? "xmark" : "plus")
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.purple))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.purple.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.purple.opacity(0.18), lineWidth: 1)
        )
    }
}

// MARK: - New Memory Form Card

private struct NewMemoryFormCard: View {
    @Binding var isPresented: Bool
    let onSave: (String, MemoryCategory, String, String, Int, Bool) -> Void

    @State private var category: MemoryCategory = .identity
    @State private var path = "/user/identity"
    @State private var title = ""
    @State private var content = ""
    @State private var importance = 4
    @State private var isPinned = true

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            && !content.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Añadir recuerdo manualmente")
                .font(.system(size: 13.5, weight: .semibold))

            HStack(spacing: 10) {
                Picker("Categoría", selection: $category) {
                    ForEach(MemoryCategory.allCases) { cat in
                        Text(MemoryBankView.categoryTitle(cat)).tag(cat)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
                .onChange(of: category) { _, newCat in
                    path = newCat.defaultPathPrefix
                }

                TextField("Ruta (ej. /projects/localmind)", text: $path)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))

                Toggle("Fijar en Nivel 1", isOn: $isPinned)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }

            TextField("Título breve (ej. Stack preferido, Rol actual…)", text: $title)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))

            TextField("Contenido detallado del recuerdo…", text: $content, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
                .font(.system(size: 13))

            HStack {
                Stepper("Importancia: \(importance)/5", value: $importance, in: 1...5)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                Spacer()

                Button("Guardar en memoria") {
                    onSave(path, category, title, content, importance, isPinned)
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(!canSave)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

// MARK: - Filter Pill & Memory Item Card

private struct CategoryFilterPill: View {
    let label: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? Color.purple.opacity(0.16) : Color.primary.opacity(0.05))
            )
            .foregroundStyle(isSelected ? .purple : .secondary)
        }
        .buttonStyle(.plain)
    }
}

private struct MemoryItemCard: View {
    let item: MemoryItem
    let onTogglePin: () -> Void
    let onDelete: () -> Void
    @State private var isHovering = false

    private var catColor: Color {
        MemoryBankView.categoryColor(item.category)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(MemoryBankView.categoryTitle(item.category), systemImage: MemoryBankView.categoryIcon(item.category))
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(catColor.opacity(0.13), in: Capsule())
                    .foregroundStyle(catColor)

                Text(item.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.05), in: Capsule())

                if item.isCoreTier1 {
                    Label("Nivel 1 Nuclear", systemImage: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.purple)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.1), in: Capsule())
                }

                Spacer()

                Button(action: onTogglePin) {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 12))
                        .foregroundStyle(item.isPinned ? .purple : .secondary.opacity(0.6))
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help(item.isPinned ? "Quitar de Memoria Nuclear (Nivel 1)" : "Fijar en Memoria Nuclear (Nivel 1)")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary.opacity(isHovering ? 0.9 : 0.4))
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help("Olvidar este recuerdo")
            }

            Text(item.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)

            Text(item.content)
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(.primary.opacity(0.86))
                .textSelection(.enabled)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(isHovering ? 0.045 : 0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    item.isCoreTier1 ? Color.purple.opacity(0.25) : Color.primary.opacity(0.08),
                    lineWidth: 0.9
                )
        )
        .onHover { isHovering = $0 }
    }
}

private struct EmptyMemoryStateView: View {
    let hasQuery: Bool
    let onAdd: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "brain")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text(hasQuery ? "Sin recuerdos que coincidan con tu filtro" : "Tu Banco de Memoria Viva está listo")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Habla con LocalMind en el chat (ej. cuéntale quién eres, en qué trabajas o dile «recuerda que…») y aprenderá autónomamente, o añade un recuerdo aquí.")
                .font(.system(size: 12.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            if !hasQuery {
                Button("Añadir primer recuerdo", action: onAdd)
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}
