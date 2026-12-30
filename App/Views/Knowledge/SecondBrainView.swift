import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreDomain

struct SecondBrainView: View {
    @Environment(AppState.self) private var appState
    @State private var searchText = ""
    @State private var hits: [KnowledgeChunkHit] = []
    @State private var isSearching = false
    @State private var isIndexing = false
    @State private var showNewPersonaSheet = false
    @State private var editingPersona: AgentPersona?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if let progress = appState.indexingProgress {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Indexando biblioteca: \(progress.currentFile)")
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text("\(progress.processedFiles) archivos revisados · \(progress.indexedFiles) nuevos")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.08))
            }

            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResults
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        personasSection
                        collectionsSection
                    }
                    .padding(18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            await appState.refreshKnowledge()
            await appState.refreshPersonas()
        }
        .sheet(isPresented: $showNewPersonaSheet) {
            CreatePersonaSheet(collections: appState.knowledgeCollections) { newPersona in
                Task { await appState.savePersona(newPersona) }
            }
        }
        .sheet(item: $editingPersona) { existing in
            CreatePersonaSheet(collections: appState.knowledgeCollections, existingPersona: existing) { updated in
                Task { await appState.savePersona(updated) }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Segundo Cerebro & Especialistas")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Indexa gigabytes de libros (PDF, Markdown, código) y crea expertos enfocados o multipropósito")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    importCartridge()
                } label: {
                    Label("Importar Cartucho…", systemImage: "tray.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                }
                .help("Importar una base .sqlite pre-indexada desde USB sin volver a procesar PDFs")

                Button {
                    pickAndIndexFolder()
                } label: {
                    Label("Indexar carpeta…", systemImage: "folder.badge.plus")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isIndexing)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Buscar en libros y documentos indexados (\(appState.activePersona.name))…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onChange(of: searchText) { _, newValue in
                        searchTask?.cancel()
                        let query = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !query.isEmpty else {
                            hits = []
                            isSearching = false
                            return
                        }
                        isSearching = true
                        searchTask = Task {
                            try? await Task.sleep(for: .milliseconds(220))
                            guard !Task.isCancelled else { return }
                            let results = await appState.searchKnowledge(query: query)
                            guard !Task.isCancelled else { return }
                            hits = results
                            isSearching = false
                        }
                    }
                if isSearching {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Specialized RAG Personas Section

    private var personasSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Especialistas IA (Personalidades con alcance RAG)")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("El Súper Experto consulta todo; un especialista se enfoca exclusivamente en las carpetas que le asignes (ej. Swift, Medicina)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showNewPersonaSheet = true
                } label: {
                    Label("Nuevo Especialista", systemImage: "person.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(appState.personas) { persona in
                    let isSelected = appState.activePersona.id == persona.id
                    let scopeLabel = persona.isAllCollections
                        ? "Acceso Total · Todas las colecciones"
                        : scopedCollectionNames(for: persona)

                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill((isSelected ? Color.indigo : Color.primary).opacity(isSelected ? 0.16 : 0.06))
                                .frame(width: 36, height: 36)
                            Image(systemName: persona.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(isSelected ? .indigo : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(persona.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                if isSelected {
                                    Text("Activo")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.indigo.opacity(0.16), in: Capsule())
                                        .foregroundStyle(.indigo)
                                }
                            }
                            Text(scopeLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        if persona.id != AgentPersona.superExpertID {
                            Button {
                                editingPersona = persona
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Editar personalidad e instrucciones")

                            Button {
                                Task { await appState.deletePersona(persona.id) }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Eliminar especialista")
                        }

                        Button {
                            appState.activePersona = persona
                            appState.sidebarSection = .chats
                        } label: {
                            Text(isSelected ? "Chatear" : "Elegir")
                                .font(.system(size: 11.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.indigo.opacity(0.14)))
                                .foregroundStyle(.indigo)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected ? Color.indigo.opacity(0.05) : Color.primary.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? Color.indigo.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
    }

    private func scopedCollectionNames(for persona: AgentPersona) -> String {
        let names = appState.knowledgeCollections
            .filter { persona.scopedCollectionIDs.contains($0.id) }
            .map(\.name)
        return names.isEmpty ? "Sin carpetas asignadas" : "Carpetas: " + names.joined(separator: ", ")
    }

    // MARK: - Collections Section

    private var collectionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bibliotecas y Carpetas Indexadas")
                .font(.system(size: 14.5, weight: .semibold))

            if appState.knowledgeCollections.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 32))
                        .foregroundStyle(.quaternary)
                    Text("Aún no hay bibliotecas indexadas")
                        .font(.system(size: 14, weight: .medium))
                    Text("Indexa carpetas con libros PDF (sin límite de páginas), guías médicas, manuales de Swift/Python o importa un cartucho `.sqlite` desde un USB.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(appState.knowledgeCollections) { collection in
                        CollectionRow(
                            collection: collection,
                            isIndexing: isIndexing,
                            onSync: {
                                isIndexing = true
                                Task {
                                    await appState.syncKnowledgeCollection(collection.id)
                                    isIndexing = false
                                }
                            },
                            onExport: {
                                exportCartridge(collection: collection)
                            },
                            onDelete: {
                                Task { await appState.deleteKnowledgeCollection(collection.id) }
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Search results

    private var searchResults: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(hits) { hit in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 11))
                                .foregroundStyle(.indigo)
                            Text(hit.fileName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                            Text("· \(hit.heading)")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Text(hit.content)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(6)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11)
                    .background(Color.primary.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if hits.isEmpty && !isSearching {
                    Text("Sin resultados en las colecciones activas.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 30)
                }
            }
            .padding(18)
        }
    }

    // MARK: - File Panels

    private func pickAndIndexFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Indexar Biblioteca"
        panel.message = "Elige una carpeta con libros PDF, Markdown, texto, código o imágenes"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isIndexing = true
        let name = url.lastPathComponent
        Task {
            await appState.createKnowledgeCollection(name: name, folderPath: url.path)
            isIndexing = false
        }
    }

    private func exportCartridge(collection: KnowledgeCollection) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(collection.name).brain.sqlite"
        panel.prompt = "Exportar Cartucho"
        panel.message = "Guarda esta biblioteca ya indexada para llevarla en un USB a otra Mac"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await appState.exportKnowledgeCartridge(collectionID: collection.id, to: url) }
    }

    private func importCartridge() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let sqliteType = UTType(filenameExtension: "sqlite") {
            panel.allowedContentTypes = [sqliteType]
        }
        panel.prompt = "Importar Cartucho"
        panel.message = "Selecciona un archivo .brain.sqlite exportado previamente"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await appState.importKnowledgeCartridge(from: url) }
    }
}

private struct CollectionRow: View {
    let collection: KnowledgeCollection
    let isIndexing: Bool
    let onSync: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 16))
                .foregroundStyle(.indigo.opacity(0.8))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(collection.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(collection.documentCount) documentos · \(collection.chunkCount) fragmentos indexados")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: onExport) {
                Label("Exportar .sqlite", systemImage: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Exportar cartucho portable para USB / otra Mac")

            Button(action: onSync) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .background(Color.primary.opacity(0.05), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(isIndexing)
            .help("Re-indexar carpeta (solo archivos nuevos o modificados)")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.red.opacity(0.8))
                    .padding(6)
                    .background(Color.red.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Eliminar colección del índice")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct CreatePersonaSheet: View {
    let collections: [KnowledgeCollection]
    let existingPersona: AgentPersona?
    let onSave: (AgentPersona) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var icon: String
    @State private var instructions: String
    @State private var accessAllCollections: Bool
    @State private var selectedIDs: Set<UUID>

    private let availableIcons = [
        "swift", "envelope.fill", "newspaper.fill", "person.3.sequence.fill",
        "cross.case.fill", "terminal.fill", "book.closed.fill", "cpu.fill", "sparkles"
    ]

    init(
        collections: [KnowledgeCollection],
        existingPersona: AgentPersona? = nil,
        onSave: @escaping (AgentPersona) -> Void
    ) {
        self.collections = collections
        self.existingPersona = existingPersona
        self.onSave = onSave
        _name = State(initialValue: existingPersona?.name ?? "")
        _icon = State(initialValue: existingPersona?.icon ?? "swift")
        _instructions = State(initialValue: existingPersona?.systemInstructions ?? "Responde con máximo rigor técnico, priorizando siempre los libros y documentos de tus colecciones asignadas y citando archivo y página.")
        _accessAllCollections = State(initialValue: existingPersona?.isAllCollections ?? false)
        _selectedIDs = State(initialValue: Set(existingPersona?.scopedCollectionIDs ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existingPersona == nil ? "Crear Especialista IA" : "Editar Especialista · \(existingPersona!.name)")
                .font(.system(size: 17, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("Nombre del especialista (ej. Experto en Swift, Médico de Guardia)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Experto en Swift", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Ícono")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(availableIcons, id: \.self) { sym in
                        Button {
                            icon = sym
                        } label: {
                            Image(systemName: sym)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 32, height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(icon == sym ? Color.indigo.opacity(0.2) : Color.primary.opacity(0.05))
                                )
                                .foregroundStyle(icon == sym ? .indigo : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Instrucciones y enfoque del especialista")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextEditor(text: $instructions)
                    .font(.system(size: 12.5))
                    .frame(height: 75)
                    .padding(4)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Acceso multipropósito a TODAS las colecciones del Segundo Cerebro", isOn: $accessAllCollections)
                    .font(.system(size: 12.5, weight: .medium))

                if !accessAllCollections {
                    Text("O selecciona las carpetas exclusivas de este especialista:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if collections.isEmpty {
                        Text("Primero indexa al menos una carpeta en el Segundo Cerebro (o activa acceso a todas).")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(collections) { col in
                                    Toggle(
                                        "\(col.name) (\(col.documentCount) docs · \(col.chunkCount) fragmentos)",
                                        isOn: Binding(
                                            get: { selectedIDs.contains(col.id) },
                                            set: { checked in
                                                if checked { selectedIDs.insert(col.id) } else { selectedIDs.remove(col.id) }
                                            }
                                        )
                                    )
                                    .font(.system(size: 12.5))
                                }
                            }
                        }
                        .frame(maxHeight: 120)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }
                Button("Guardar Especialista") {
                    let persona = AgentPersona(
                        id: existingPersona?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        icon: icon,
                        tagline: existingPersona?.tagline ?? "",
                        badgeLabel: existingPersona?.badgeLabel ?? "",
                        accentColor: existingPersona?.accentColor ?? .indigo,
                        isOrchestrator: existingPersona?.isOrchestrator ?? false,
                        isBuiltInTeam: existingPersona?.isBuiltInTeam ?? false,
                        systemInstructions: instructions,
                        workingFolderPath: existingPersona?.workingFolderPath,
                        allowedToolGroups: existingPersona?.allowedToolGroups ?? [],
                        scopedCollectionIDs: accessAllCollections ? [] : Array(selectedIDs),
                        starterPrompts: existingPersona?.starterPrompts ?? []
                    )
                    onSave(persona)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (!accessAllCollections && selectedIDs.isEmpty && !collections.isEmpty))
            }
        }
        .padding(22)
        .frame(width: 490)
    }
}
