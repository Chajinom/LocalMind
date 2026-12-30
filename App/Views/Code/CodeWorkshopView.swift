import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import CoreDomain
import AgentHarness

// MARK: - Code Workshop (Sprint 4B + 4C: VS Code-lite + Git + Snapshots + Constructor AI)

struct CodeWorkshopView: View {
    @Environment(AppState.self) private var appState

    enum CenterTab: String, CaseIterable, Identifiable {
        case code = "Código"
        case gitDiff = "Diff Git"
        case history = "Historial"
        var id: String { rawValue }
    }

    @State private var fileTree: [CodeFileNode] = []
    @State private var fileFilter = ""
    @State private var selectedFileURL: URL? = nil
    @State private var fileLines: [String] = []
    @State private var centerTab: CenterTab = .code

    // Toolchain & Verification (Judge)
    @State private var toolchain: DetectedProjectToolchain? = nil
    @State private var isVerifying = false
    @State private var verifySuccess: Bool? = nil
    @State private var verifyOutput: String = ""
    @State private var showVerifyConsole = false

    // Git & Snapshot Rollback (Sprint 4C)
    @State private var gitStatus: GitRepoStatus? = nil
    @State private var gitDiffText: String = ""
    @State private var snapshots: [CodeFileSnapshot] = []
    @State private var expandedSnapshotID: UUID? = nil
    @State private var showRepoMapSheet = false
    @State private var repoMapPreview = ""
    @State private var statusBanner: String? = nil

    // Inline Code Editor & Hide/Unhide Live Web Preview
    @State private var isEditingCode = false
    @State private var editedCodeText = ""
    @State private var showExplorer = true
    @State private var showWebPreview = false
    @State private var previewURLInput = ""
    @State private var previewReloadToken = UUID()
    @State private var previewConsoleErrors: [String] = []
    @State private var showPreviewErrorsPanel = false

    // Constructor Side Chat
    @State private var chatDraft = ""
    @State private var isChatDropTargeted = false

    private var projectURL: URL? {
        guard let p = appState.codeWorkspacePath, !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p)
    }

    var body: some View {
        VStack(spacing: 0) {
            workshopTopBar
            Divider().opacity(0.5)

            if let root = projectURL {
                HSplitView {
                    if showExplorer {
                        explorerPane(root: root)
                            .frame(minWidth: 190, idealWidth: 230, maxWidth: 320)
                    }

                    centerPane(root: root)
                        .frame(minWidth: 340, maxWidth: .infinity)

                    constructorSideChat(root: root)
                        .frame(minWidth: 300, idealWidth: 350, maxWidth: 460)
                }
            } else {
                emptyProjectState
            }
        }
        .onAppear {
            if let root = projectURL {
                refreshProject(root)
            }
        }
        .onChange(of: appState.codeWorkspacePath) { _, newPath in
            if let p = newPath, !p.isEmpty {
                selectedFileURL = nil
                fileLines = []
                isEditingCode = false
                editedCodeText = ""
                previewURLInput = ""
                refreshProject(URL(fileURLWithPath: p))
            }
        }
        .onChange(of: appState.isGenerating) { wasGenerating, nowGenerating in
            if wasGenerating && !nowGenerating, let root = projectURL {
                refreshProject(root, keepSelection: true)
                if showWebPreview {
                    previewReloadToken = UUID()
                }
            }
        }
        .sheet(isPresented: $showRepoMapSheet) {
            repoMapSheet
        }
    }

    // MARK: - Top Bar

    private var workshopTopBar: some View {
        HStack(spacing: 10) {
            if projectURL != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showExplorer.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(showExplorer ? nil : .blue)
                .controlSize(.small)
                .help(showExplorer ? "Ocultar explorador para ganar ancho" : "Mostrar explorador de archivos")
            }

            Button {
                pickProjectFolder()
            } label: {
                Label(projectURL?.lastPathComponent ?? "Abrir proyecto…", systemImage: "folder.badge.gearshape")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let tc = toolchain {
                Text(tc.kind)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }

            if let git = gitStatus, git.isGitRepo {
                Button {
                    centerTab = .gitDiff
                    if let root = projectURL { Task { await reloadGitDiff(root) } }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                            .font(.caption2)
                        Text(git.branch.isEmpty ? "HEAD" : git.branch)
                            .font(.caption.monospaced())
                        if git.totalChangedCount > 0 {
                            Text("· \(git.totalChangedCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Ver cambios Git del repositorio")
            }

            if let banner = statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.green)
                    .transition(.opacity)
            }

            Spacer()

            if let codingModel = appState.models.first(where: { $0.architecture == .minicpm }) {
                let isActive = appState.activeModel?.id == codingModel.id || appState.activeModel?.fileURL == codingModel.fileURL
                Button {
                    Task { await appState.selectModel(codingModel) }
                } label: {
                    Label(isActive ? "MiniCPM Coder" : "Usar MiniCPM", systemImage: "terminal.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isActive ? .white : .primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(isActive ? Color.purple : Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isActive || appState.engineStatus == .starting)
                .help("Cargar MiniCPM como modelo especializado para este taller de código")
            }

            if let root = projectURL {
                Button {
                    appState.codeAutopilotEnabled.toggle()
                    flashBanner(appState.codeAutopilotEnabled
                        ? "Autopiloto activo en \(root.lastPathComponent)"
                        : "Autopiloto desactivado")
                } label: {
                    Label(
                        appState.codeAutopilotEnabled ? "Autopiloto ON" : "Autopiloto",
                        systemImage: appState.codeAutopilotEnabled ? "bolt.shield.fill" : "bolt.shield"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appState.codeAutopilotEnabled ? .white : .primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        appState.codeAutopilotEnabled ? Color.green : Color.primary.opacity(0.07),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help("Auto-aprueba ediciones dentro de esta carpeta y comandos seguros (sin sudo ni borrados peligrosos)")

                Button {
                    showWebPreview.toggle()
                    if showWebPreview {
                        previewReloadToken = UUID()
                    }
                } label: {
                    Label(
                        showWebPreview ? "Ocultar web" : "Vista previa",
                        systemImage: showWebPreview ? "eye.slash" : "globe"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(showWebPreview ? .blue : nil)
                .controlSize(.small)
                .help("Mostrar u ocultar vista previa web en vivo (HTML o localhost)")

                Button {
                    repoMapPreview = RepoMapGenerator.generate(at: root)
                    showRepoMapSheet = true
                } label: {
                    Label("Mapa", systemImage: "map")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Ver el Repo Map compacto estilo Aider que usa la IA")

                if !(toolchain?.buildCommand.isEmpty ?? true) {
                    Button {
                        Task { await runVerify(at: root, mode: "build") }
                    } label: {
                        Label("Compilar", systemImage: "hammer")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isVerifying)
                }

                if !(toolchain?.testCommand.isEmpty ?? true) {
                    Button {
                        Task { await runVerify(at: root, mode: "test") }
                    } label: {
                        if isVerifying {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Verificando…").font(.caption)
                            }
                        } else {
                            Label("Probar", systemImage: "checkmark.seal")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isVerifying)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Empty State

    private var emptyProjectState: some View {
        VStack(spacing: 14) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.blue.opacity(0.8))
            Text("Taller de Código Local")
                .font(.title2.weight(.bold))
            Text("Abre cualquier proyecto (Swift, Python, JS/TS, Rust, Go) para explorar archivos, revisar diffs con aprobación, deshacer cambios por snapshot y programar con Constructor al lado.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button {
                pickProjectFolder()
            } label: {
                Label("Abrir carpeta de proyecto…", systemImage: "folder.badge.plus")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left Pane: File Explorer

    private func explorerPane(root: URL) -> some View {
        let modifiedSet = Set((gitStatus?.modifiedFiles ?? []) + (gitStatus?.untrackedFiles ?? []))
        let filteredNodes = filterNodes(fileTree, query: fileFilter)

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                TextField("Filtrar archivos…", text: $fileFilter)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !fileFilter.isEmpty {
                    Button { fileFilter = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    refreshProject(root, keepSelection: true)
                } label: {
                    Image(systemName: "arrow.clockwise").font(.caption2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Refrescar proyecto")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.04))

            Divider().opacity(0.4)

            List(selection: $selectedFileURL) {
                OutlineGroup(filteredNodes, children: \.children) { node in
                    HStack(spacing: 6) {
                        Image(systemName: node.icon)
                            .font(.caption)
                            .foregroundStyle(node.isDirectory ? .blue : .secondary)
                            .frame(width: 14)
                        Text(node.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if !node.isDirectory && modifiedSet.contains(node.relativePath) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                                .help("Modificado en Git")
                        }
                    }
                    .tag(node.isDirectory ? Optional<URL>.none : Optional(node.url))
                    .contentShape(Rectangle())
                    .draggable(node.url)
                    .onTapGesture {
                        if !node.isDirectory {
                            openFile(node.url)
                        }
                    }
                    .contextMenu {
                        Button {
                            appState.attachFile(url: node.url)
                            flashBanner("Adjuntado al chat: \(node.name)")
                        } label: {
                            Label("Adjuntar al chat de Constructor", systemImage: "paperclip")
                        }
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(node.url.path, forType: .string)
                            flashBanner("Ruta copiada")
                        } label: {
                            Label("Copiar ruta", systemImage: "doc.on.doc")
                        }
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([node.url])
                        } label: {
                            Label("Mostrar en Finder", systemImage: "folder")
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    // MARK: - Center Pane: Code Viewer / Git Diff / Snapshots + Verify Console

    private func centerPane(root: URL) -> some View {
        VStack(spacing: 0) {
            if showWebPreview {
                webPreviewPane(root: root)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    Picker("", selection: $centerTab) {
                        ForEach(CenterTab.allCases) { tab in
                            if tab == .history && !snapshots.isEmpty {
                                Text("\(tab.rawValue) (\(snapshots.count))").tag(tab)
                            } else if tab == .gitDiff, let c = gitStatus?.totalChangedCount, c > 0 {
                                Text("\(tab.rawValue) (\(c))").tag(tab)
                            } else {
                                Text(tab.rawValue).tag(tab)
                            }
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)

                    Spacer()

                    if centerTab == .code, let url = selectedFileURL {
                        Text("\(fileLines.count) líneas")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                        if isEditingCode {
                            Button("Cancelar") {
                                isEditingCode = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            Button {
                                saveEditedFile(url, root: root)
                            } label: {
                                Label("Guardar", systemImage: "checkmark")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .keyboardShortcut("s", modifiers: .command)
                        } else {
                            Button {
                                editedCodeText = fileLines.joined(separator: "\n")
                                isEditingCode = true
                            } label: {
                                Label("Editar", systemImage: "pencil")
                                    .font(.caption2.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            Button {
                                askAboutOpenFile(url, root: root)
                            } label: {
                                Label("Preguntar", systemImage: "sparkles")
                                    .font(.caption2.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.025))

                Divider().opacity(0.4)

                Group {
                    switch centerTab {
                    case .code:
                        codeViewerPane(root: root)
                    case .gitDiff:
                        gitDiffPane(root: root)
                    case .history:
                        snapshotHistoryPane(root: root)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if showVerifyConsole {
                Divider()
                verifyConsolePane(root: root)
            }
        }
    }

    private func codeViewerPane(root: URL) -> some View {
        Group {
            if let url = selectedFileURL {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(relativePath(of: url, root: root))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if isEditingCode {
                            Text("Editando · ⌘S para guardar")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.03))

                    Divider().opacity(0.3)

                    if isEditingCode {
                        TextEditor(text: $editedCodeText)
                            .font(.system(size: 12, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(8)
                    } else {
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                let ext = url.pathExtension.lowercased()
                                ForEach(Array(fileLines.enumerated()), id: \.offset) { idx, line in
                                    HStack(alignment: .top, spacing: 10) {
                                        Text("\(idx + 1)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 38, alignment: .trailing)
                                        Text(SyntaxHighlighter.highlight(line: line, ext: ext))
                                            .font(.system(size: 12, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                    .padding(.horizontal, 10)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("Selecciona un archivo en el explorador")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("O pídele directamente al Constructor a la derecha que inspeccione el proyecto con `repo_map`.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func webPreviewPane(root: URL) -> some View {
        let resolved = resolvedPreviewTarget(root: root)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .font(.caption)
                    .foregroundStyle(.blue)
                TextField(
                    resolved?.label ?? "index.html o http://localhost:3000",
                    text: $previewURLInput
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
                .onSubmit {
                    previewReloadToken = UUID()
                }

                if !previewConsoleErrors.isEmpty {
                    Button {
                        showPreviewErrorsPanel.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                            Text("\(previewConsoleErrors.count) JS")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.red, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Ver errores de consola JS capturados en la Vista Previa")
                }

                Button {
                    previewReloadToken = UUID()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Recargar vista previa")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showExplorer.toggle()
                    }
                } label: {
                    Image(systemName: showExplorer ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(showExplorer ? "Plegar explorador para vista ancha" : "Mostrar explorador de archivos")

                if let target = resolved {
                    Button {
                        NSWorkspace.shared.open(target.url)
                    } label: {
                        Image(systemName: "safari")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Abrir en el navegador")
                }

                Button {
                    showWebPreview = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Ocultar vista previa")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.03))

            Divider().opacity(0.4)

            if let target = resolved {
                WorkshopWebPreviewView(
                    targetURL: target.url,
                    readAccessRoot: root,
                    reloadToken: previewReloadToken,
                    onDidStartLoad: {
                        previewConsoleErrors = []
                    },
                    onJSError: { err in
                        if !previewConsoleErrors.contains(err) && previewConsoleErrors.count < 25 {
                            previewConsoleErrors.append(err)
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !previewConsoleErrors.isEmpty {
                    Divider().opacity(0.5)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            Text("\(previewConsoleErrors.count) \(previewConsoleErrors.count == 1 ? "error en consola JS" : "errores en consola JS")")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Button(showPreviewErrorsPanel ? "Ocultar" : "Ver") {
                                showPreviewErrorsPanel.toggle()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                            Button {
                                let list = previewConsoleErrors.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                                let prompt = "La Vista Previa web de `\(target.label)` reportó estos errores en la consola JS:\n\(list)\nInspecciona el código, corrige la causa raíz y deja el archivo sin errores."
                                showPreviewErrorsPanel = false
                                sendToWorkshopConstructor(prompt, root: root)
                            } label: {
                                Label("Arreglar con Constructor", systemImage: "wand.and.stars")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.mini)
                            .disabled(appState.isGenerating || appState.engineStatus != .ready)
                        }
                        if showPreviewErrorsPanel {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(previewConsoleErrors.enumerated()), id: \.offset) { _, err in
                                        Text(err)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.red)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .frame(maxHeight: 120)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.07))
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "safari")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("No se encontró un archivo HTML en \(root.lastPathComponent)")
                        .font(.callout.weight(.medium))
                    Text("Crea un `index.html` con Constructor o escribe una URL local arriba (ej. `http://localhost:3000`).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func gitDiffPane(root: URL) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let git = gitStatus, git.isGitRepo {
                if git.modifiedFiles.isEmpty && git.untrackedFiles.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 28))
                            .foregroundStyle(.green)
                        Text("Árbol de trabajo limpio en rama `\(git.branch)`")
                            .font(.callout.weight(.medium))
                        if !git.recentCommits.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Últimos commits")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(git.recentCommits, id: \.self) { c in
                                    Text(c).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                            .padding(12)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            .padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 10) {
                            // Modified file pills with 1-click git checkout revert
                            FlowWrapFiles(files: git.modifiedFiles) { rel in
                                HStack(spacing: 6) {
                                    Text(rel).font(.caption.monospaced())
                                    Button {
                                        Task {
                                            let ok = await GitService.restoreFile(at: root, relativePath: rel)
                                            if ok {
                                                flashBanner("Revertido \(rel)")
                                                refreshProject(root, keepSelection: true)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.orange)
                                    .help("Revertir cambios sin confirmar en \(rel)")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.12), in: Capsule())
                            }

                            if !gitDiffText.isEmpty {
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(Array(gitDiffText.components(separatedBy: "\n").prefix(400).enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundStyle(diffColor(line))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 6)
                                            .background(diffBg(line))
                                    }
                                }
                                .padding(8)
                                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(12)
                    }
                }
            } else {
                Text("Esta carpeta no es un repositorio Git. Puedes usar la pestaña «Historial» para deshacer cualquier cambio hecho por la IA.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            Task { await reloadGitDiff(root) }
        }
    }

    private func snapshotHistoryPane(root: URL) -> some View {
        Group {
            if snapshots.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("Aún no hay cambios registrados en este proyecto")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Cada vez que Constructor aplique un `code_patch`, se guarda un snapshot aquí para deshacer en 1 clic.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(snapshots) { snap in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(snap.fileName).font(.callout.weight(.semibold))
                                            Text("+\(snap.addedLines)").font(.caption2.monospaced()).foregroundStyle(.green)
                                            Text("-\(snap.removedLines)").font(.caption2.monospaced()).foregroundStyle(.red)
                                        }
                                        Text(snap.summary).font(.caption).foregroundStyle(.secondary)
                                        Text(snap.timestamp, format: .relative(presentation: .named))
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    Button {
                                        do {
                                            try CodeSnapshotStore.shared.restore(snap)
                                            flashBanner("Restaurado \(snap.fileName)")
                                            refreshProject(root, keepSelection: true)
                                        } catch {
                                            flashBanner("Error restaurando: \(error.localizedDescription)")
                                        }
                                    } label: {
                                        Label("Deshacer", systemImage: "arrow.uturn.backward.circle")
                                            .font(.caption.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }

                                DisclosureGroup(isExpanded: Binding(
                                    get: { expandedSnapshotID == snap.id },
                                    set: { expandedSnapshotID = $0 ? snap.id : nil }
                                )) {
                                    let diffStr = CodePatchEngine.formatUnifiedDiff(
                                        old: snap.beforeContent,
                                        new: snap.afterContent,
                                        fileName: snap.fileName
                                    )
                                    VStack(alignment: .leading, spacing: 1) {
                                        ForEach(Array(diffStr.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                                            Text(line)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(diffColor(line))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .background(diffBg(line))
                                        }
                                    }
                                    .padding(6)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                                } label: {
                                    Text("Ver diff guardado").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func verifyConsolePane(root: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let ok = verifySuccess {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(ok ? .green : .red)
                    Text(ok ? "Compilación / Tests en verde" : "Verificación fallida")
                        .font(.caption.weight(.semibold))
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Ejecutando verificación…").font(.caption.weight(.semibold))
                }
                Spacer()
                if verifySuccess == false {
                    Button {
                        let prompt = """
                        La verificación del proyecto en `\(root.path)` falló con esta salida real. \
                        Diagnostica la causa raíz, aplica el parche mínimo con `code_patch` y vuelve a comprobar con `code_verify`:

                        ```
                        \(String(verifyOutput.prefix(3_000)))
                        ```
                        """
                        sendToWorkshopConstructor(prompt, root: root)
                    } label: {
                        Label("Enviar errores al Constructor", systemImage: "wrench.and.screwdriver.fill")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.mini)
                    .disabled(appState.isGenerating || appState.engineStatus != .ready)
                }
                Button { showVerifyConsole = false } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
            }

            ScrollView {
                Text(verifyOutput.isEmpty ? "…" : verifyOutput)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 130)
        }
        .padding(10)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: - Right Pane: Embedded Constructor AI Chat

    private func constructorSideChat(root: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "hammer.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 24, height: 24)
                    .background(Color.blue.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("Constructor · IA")
                            .font(.subheadline.weight(.semibold))
                        if appState.codeAutopilotEnabled {
                            Text("Autopiloto")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(root.lastPathComponent)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await appState.newConversation(stayInCurrentSection: true) }
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Nueva sesión de código")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.025))

            Divider().opacity(0.4)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if appState.messages.isEmpty {
                            constructorQuickStarters(root: root)
                        } else {
                            ForEach(appState.messages) { msg in
                                compactMessageBubble(msg)
                                    .id(msg.id)
                            }
                        }
                    }
                    .padding(12)
                }
                .onChange(of: appState.messages.count) { _, _ in
                    if let lastID = appState.messages.last?.id {
                        withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                    }
                }
            }

            Divider().opacity(0.4)

            if !appState.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(appState.pendingAttachments) { att in
                            HStack(spacing: 5) {
                                if att.kind == .image, let path = att.filePath, let img = NSImage(contentsOfFile: path) {
                                    Image(nsImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 22, height: 22)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                } else {
                                    Image(systemName: att.kind == .image ? "photo" : "doc")
                                        .font(.caption2)
                                        .foregroundStyle(.blue)
                                }
                                Text(att.displayName)
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 110)
                                Button {
                                    appState.removePendingAttachment(att.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                Divider().opacity(0.3)
            }

            // Compact two-row composer (full-width input + icon toolbar underneath)
            let canSubmitWorkshop = !chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !appState.pendingAttachments.isEmpty
            VStack(alignment: .leading, spacing: 6) {
                TextField("Pídele cambios o arrastra archivos/imágenes aquí…", text: $chatDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .lineLimit(1...5)
                    .onChange(of: chatDraft) { _, newValue in
                        let converted = appState.extractDroppedFilePathsIfPresent(in: newValue)
                        if converted != newValue {
                            chatDraft = converted
                        }
                    }
                    .onSubmit {
                        submitWorkshopChat(root: root)
                    }
                    .onKeyPress(characters: CharacterSet(charactersIn: "vV"), phases: .down) { press in
                        guard press.modifiers == .command else { return .ignored }
                        return appState.attachClipboardFilesOrImageIfNonTextPaste() ? .handled : .ignored
                    }

                HStack(spacing: 6) {
                    Button {
                        openWorkshopAttachmentPicker()
                    } label: {
                        Image(systemName: "paperclip")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Adjuntar imagen de referencia o archivo")

                    Button {
                        if !appState.attachImageFromClipboard() {
                            flashBanner("No hay archivos ni imágenes copiadas en el portapapeles")
                        }
                    } label: {
                        Image(systemName: "photo.badge.plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Pegar imagen o archivo copiado del portapapeles")

                    SkillsPopoverPill(compact: true)

                    ContextRingPill(compact: true)

                    Spacer(minLength: 4)

                    if appState.isGenerating {
                        Button {
                            appState.stopGeneration()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            submitWorkshopChat(root: root)
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title3)
                                .foregroundStyle(canSubmitWorkshop ? Color.blue : Color.secondary.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSubmitWorkshop || appState.engineStatus != .ready)
                    }
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.03))
        }
        .overlay {
            if isChatDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.blue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.blue.opacity(0.06))
                    .overlay(
                        Label("Suelta aquí archivos, carpetas o imágenes", systemImage: "paperclip")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                    )
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .url, .image], isTargeted: $isChatDropTargeted) { providers in
            handleWorkshopDrop(providers: providers)
        }
    }

    private func constructorQuickStarters(root: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Acciones rápidas en \(root.lastPathComponent)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            let prompts = [
                ("Analizar arquitectura", "Usa `repo_map` en `\(root.path)` y explícame la arquitectura y puntos clave del proyecto."),
                ("Buscar posibles bugs", "Revisa el proyecto en `\(root.path)` con `repo_map` y `git_inspect`, y señálame posibles bugs o mejoras concretas."),
                ("Compilar y verificar", "Ejecuta `code_verify` en `\(root.path)` y dime el estado real del build y tests."),
            ]
            ForEach(prompts, id: \.0) { title, prompt in
                Button {
                    sendToWorkshopConstructor(prompt, root: root)
                } label: {
                    HStack {
                        Text(title).font(.caption.weight(.medium))
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .disabled(appState.engineStatus != .ready)
            }
        }
        .padding(.top, 8)
    }

    private func compactMessageBubble(_ msg: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if msg.role == .user {
                VStack(alignment: .trailing, spacing: 5) {
                    if !msg.attachments.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(msg.attachments) { att in
                                HStack(spacing: 4) {
                                    if att.kind == .image, let path = att.filePath, let img = NSImage(contentsOfFile: path) {
                                        Image(nsImage: img)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 28, height: 28)
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                    } else {
                                        Image(systemName: att.kind == .image ? "photo" : "doc")
                                            .font(.caption2)
                                    }
                                    Text(att.displayName)
                                        .font(.caption2)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                    Text(msg.content)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                        .contextMenu {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(msg.content, forType: .string)
                            } label: {
                                Label("Copiar mensaje", systemImage: "doc.on.doc")
                            }
                        }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                if let thinking = msg.thinking, !thinking.isEmpty {
                    DisclosureGroup {
                        Text(thinking)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "brain")
                                .font(.caption2)
                            Text(msg.status == .streaming && msg.content.isEmpty ? "Razonando…" : "Razonamiento")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                }
                let traceSteps = msg.agentSteps.filter { !$0.isAwaitingUserAction }
                let interactiveSteps = msg.agentSteps.filter { $0.isAwaitingUserAction }
                if !traceSteps.isEmpty {
                    WorkshopStepsDisclosureView(
                        steps: traceSteps,
                        isStreaming: msg.status == .streaming
                    )
                }
                if !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    MarkdownMessageContent(rawText: msg.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                } else if msg.status == .streaming && msg.agentSteps.isEmpty && (msg.thinking ?? "").isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Pensando…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                if !interactiveSteps.isEmpty {
                    AgentInteractiveCardsView(steps: interactiveSteps)
                }
                if msg.status == .completed, let usage = msg.usage, let cost = usage.costUSD {
                    HStack(spacing: 5) {
                        Image(systemName: "cloud.fill")
                            .font(.system(size: 9))
                        Text("\(CloudCostFormatter.formatUSD(cost)) · \(CloudCostFormatter.formatTokens(usage.totalTokens)) tok")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.blue.opacity(0.09), in: Capsule())
                }
            }
        }
    }

    private var repoMapSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Repo Map estilo Aider")
                    .font(.headline)
                Spacer()
                Button("Cerrar") { showRepoMapSheet = false }
                    .keyboardShortcut(.cancelAction)
            }
            Text("Este resumen comprimido de firmas permite que incluso un modelo 4B entienda proyectos grandes sin llenar su contexto.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView {
                Text(repoMapPreview)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(16)
        .frame(width: 640, height: 480)
    }

    // MARK: - Actions

    private func pickProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Abrir Proyecto"
        if panel.runModal() == .OK, let url = panel.url {
            appState.setCodeWorkspace(path: url.path)
        }
    }

    private func refreshProject(_ root: URL, keepSelection: Bool = false) {
        toolchain = RepoMapGenerator.detectToolchain(at: root)
        fileTree = CodeFileNode.buildTree(at: root, rootPath: root.standardizedFileURL.path, depth: 0, maxDepth: 4)
        snapshots = CodeSnapshotStore.shared.listSnapshots(forProjectRoot: root.path, limit: 30)
        if keepSelection, let sel = selectedFileURL {
            openFile(sel)
        }
        Task {
            gitStatus = await GitService.status(at: root)
            if centerTab == .gitDiff {
                await reloadGitDiff(root)
            }
        }
    }

    private func reloadGitDiff(_ root: URL) async {
        gitDiffText = await GitService.diff(at: root)
    }

    private func openFile(_ url: URL) {
        selectedFileURL = url
        isEditingCode = false
        centerTab = .code
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            fileLines = text.components(separatedBy: "\n")
        } else if let extracted = OfficeDocumentReader.extractText(from: url) {
            fileLines = extracted.components(separatedBy: "\n")
        } else {
            fileLines = ["[Archivo binario o no legible como UTF-8]"]
        }
    }

    private func saveEditedFile(_ url: URL, root: URL) {
        let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        do {
            CodeSnapshotStore.shared.record(
                filePath: url.path,
                summary: "Edición manual en Taller",
                before: before,
                after: editedCodeText
            )
            try editedCodeText.write(to: url, atomically: true, encoding: .utf8)
            fileLines = editedCodeText.components(separatedBy: "\n")
            isEditingCode = false
            flashBanner("Guardado \(url.lastPathComponent)")
            refreshProject(root, keepSelection: true)
            if showWebPreview {
                previewReloadToken = UUID()
            }
        } catch {
            flashBanner("Error guardando: \(error.localizedDescription)")
        }
    }

    private func resolvedPreviewTarget(root: URL) -> (url: URL, label: String)? {
        let custom = previewURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            if custom.hasPrefix("http://") || custom.hasPrefix("https://"), let u = URL(string: custom) {
                return (u, custom)
            }
            let fileCandidate = custom.hasPrefix("/")
                ? URL(fileURLWithPath: custom)
                : root.appendingPathComponent(custom)
            if FileManager.default.fileExists(atPath: fileCandidate.path) {
                return (fileCandidate, relativePath(of: fileCandidate, root: root))
            }
        }
        if let sel = selectedFileURL, ["html", "htm"].contains(sel.pathExtension.lowercased()) {
            return (sel, relativePath(of: sel, root: root))
        }
        let indexCandidate = root.appendingPathComponent("index.html")
        if FileManager.default.fileExists(atPath: indexCandidate.path) {
            return (indexCandidate, "index.html")
        }
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            if let firstHTML = entries
                .filter({ ["html", "htm"].contains($0.pathExtension.lowercased()) })
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                .first {
                return (firstHTML, firstHTML.lastPathComponent)
            }
        }
        return nil
    }

    private func runVerify(at root: URL, mode: String) async {
        isVerifying = true
        verifySuccess = nil
        verifyOutput = ""
        showVerifyConsole = true
        let tool = CodeVerifyTool()
        do {
            let out = try await tool.execute(arguments: ["path": root.path, "mode": mode])
            verifyOutput = out
            verifySuccess = out.hasPrefix("VERIFICACIÓN EXITOSA")
        } catch {
            verifyOutput = error.localizedDescription
            verifySuccess = false
        }
        isVerifying = false
    }

    private func openWorkshopAttachmentPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Adjuntar"
        panel.message = "Selecciona archivos (Excel, Word, PDF, código), imágenes o carpetas para Constructor"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            appState.attachFile(url: url)
        }
    }

    private func handleWorkshopDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else if let str = item as? String {
                        resolvedURL = URL(string: str)
                    } else {
                        resolvedURL = nil
                    }
                    if let resolvedURL, resolvedURL.isFileURL {
                        Task { @MainActor in
                            appState.attachFile(url: resolvedURL)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    if let resolvedURL, resolvedURL.isFileURL {
                        Task { @MainActor in
                            appState.attachFile(url: resolvedURL)
                        }
                    }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                accepted = true
                _ = provider.loadObject(ofClass: NSImage.self) { obj, _ in
                    if let img = obj as? NSImage {
                        Task { @MainActor in
                            appState.attachPastedOrDroppedImage(img)
                        }
                    }
                }
            }
        }
        return accepted
    }

    private func submitWorkshopChat(root: URL) {
        let text = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !appState.pendingAttachments.isEmpty else { return }
        chatDraft = ""
        let prompt = text.isEmpty ? "Usa esta imagen adjunta como referencia visual para el proyecto." : text
        sendToWorkshopConstructor(prompt, root: root)
    }

    private func askAboutOpenFile(_ fileURL: URL, root: URL) {
        let rel = relativePath(of: fileURL, root: root)
        let prompt = "Lee el archivo `\(fileURL.path)` (`\(rel)`) y explícame qué hace y si ves algo mejorable."
        sendToWorkshopConstructor(prompt, root: root)
    }

    private func sendToWorkshopConstructor(_ text: String, root: URL) {
        let contextHint = selectedFileURL.map { " [Proyecto activo: \(root.path) · Archivo abierto: \($0.path)]" }
            ?? " [Proyecto activo: \(root.path)]"
        appState.sendToConstructorInWorkshop(text + contextHint, projectPath: root.path)
    }

    private func flashBanner(_ text: String) {
        statusBanner = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if statusBanner == text { statusBanner = nil }
        }
    }

    private func relativePath(of url: URL, root: URL) -> String {
        let rp = root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        return p.hasPrefix(rp + "/") ? String(p.dropFirst(rp.count + 1)) : url.lastPathComponent
    }

    private func filterNodes(_ nodes: [CodeFileNode], query: String) -> [CodeFileNode] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nodes }
        return nodes.compactMap { node in
            if node.isDirectory {
                let kids = filterNodes(node.children ?? [], query: q)
                return kids.isEmpty ? nil : CodeFileNode(url: node.url, relativePath: node.relativePath, isDirectory: true, children: kids)
            }
            return node.relativePath.lowercased().contains(q) ? node : nil
        }
    }

    private func diffColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red }
        if line.hasPrefix("@@") || line.hasPrefix("diff --git") { return .blue }
        return .secondary
    }

    private func diffBg(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Color.green.opacity(0.12) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Color.red.opacity(0.12) }
        return .clear
    }
}

// MARK: - File Tree Node

struct CodeFileNode: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let relativePath: String
    let isDirectory: Bool
    let children: [CodeFileNode]?

    var name: String { url.lastPathComponent }

    var icon: String {
        if isDirectory { return "folder.fill" }
        switch url.pathExtension.lowercased() {
        case "swift": return "swift"
        case "py", "js", "ts", "tsx", "jsx", "rs", "go": return "chevron.left.forwardslash.chevron.right"
        case "json", "yml", "yaml": return "curlybraces"
        case "md", "txt": return "doc.text"
        default: return "doc"
        }
    }

    static let skipped: Set<String> = [
        ".git", ".build", ".swiftpm", "DerivedData", "node_modules", ".venv", "venv",
        "__pycache__", "dist", "build", "target", ".next", "Pods", ".DS_Store"
    ]

    static func buildTree(at dir: URL, rootPath: String, depth: Int, maxDepth: Int) -> [CodeFileNode] {
        guard depth <= maxDepth else { return [] }
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var dirs: [CodeFileNode] = []
        var files: [CodeFileNode] = []

        for url in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let name = url.lastPathComponent
            if skipped.contains(name) { continue }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let full = url.standardizedFileURL.path
            let rel = full.hasPrefix(rootPath + "/") ? String(full.dropFirst(rootPath.count + 1)) : name
            if isDir {
                let kids = buildTree(at: url, rootPath: rootPath, depth: depth + 1, maxDepth: maxDepth)
                dirs.append(CodeFileNode(url: url, relativePath: rel, isDirectory: true, children: kids))
            } else {
                files.append(CodeFileNode(url: url, relativePath: rel, isDirectory: false, children: nil))
            }
        }
        return dirs + files
    }
}

// MARK: - Lightweight Syntax Highlighter (Zero-Lag per Line)

enum SyntaxHighlighter {
    private static let swiftKeywords: Set<String> = [
        "import", "struct", "class", "actor", "enum", "protocol", "extension", "func", "init",
        "let", "var", "public", "private", "internal", "fileprivate", "static", "final",
        "if", "else", "guard", "switch", "case", "default", "for", "in", "while", "return",
        "try", "catch", "throw", "throws", "async", "await", "true", "false", "nil", "self", "Self", "some", "any"
    ]
    private static let pyKeywords: Set<String> = [
        "import", "from", "def", "async", "await", "class", "if", "elif", "else", "for", "in",
        "while", "return", "try", "except", "finally", "with", "as", "True", "False", "None", "and", "or", "not", "pass"
    ]
    private static let jsKeywords: Set<String> = [
        "import", "export", "from", "function", "async", "await", "const", "let", "var", "class",
        "interface", "type", "if", "else", "for", "of", "in", "while", "return", "try", "catch", "true", "false", "null", "undefined"
    ]

    static func highlight(line: String, ext: String) -> AttributedString {
        var attr = AttributedString(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") || (ext == "py" && trimmed.hasPrefix("#")) || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") {
            attr.foregroundColor = .secondary
            return attr
        }

        let keywords: Set<String>
        switch ext {
        case "swift": keywords = swiftKeywords
        case "py": keywords = pyKeywords
        case "js", "jsx", "ts", "tsx": keywords = jsKeywords
        default: keywords = []
        }

        // Highlight quoted strings
        if let regex = try? NSRegularExpression(pattern: #""([^"\\]|\\.)*""#) {
            let ns = line as NSString
            for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                if let r = Range(match.range, in: line), let ar = Range(r, in: attr) {
                    attr[ar].foregroundColor = .orange
                }
            }
        }

        // Highlight keywords
        if !keywords.isEmpty, let wordRegex = try? NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]*\b"#) {
            let ns = line as NSString
            for match in wordRegex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let word = ns.substring(with: match.range)
                if keywords.contains(word), let r = Range(match.range, in: line), let ar = Range(r, in: attr) {
                    attr[ar].foregroundColor = .purple
                }
            }
        }

        return attr
    }
}

// MARK: - Collapsible Compact Agent Steps for Workshop Side Chat

private struct WorkshopStepsDisclosureView: View {
    let steps: [AgentToolStep]
    let isStreaming: Bool
    @State private var isExpanded = false

    private var hasInteractiveOrRunning: Bool {
        steps.contains { $0.status == .running || $0.status == .awaitingApproval || $0.status == .awaitingUserInput }
    }

    private var failedCount: Int {
        steps.filter { $0.status == .failed || $0.status == .denied }.count
    }

    private var compactToolSummary: String {
        var unique: [String] = []
        for s in steps {
            if !unique.contains(s.toolName) {
                unique.append(s.toolName)
            }
        }
        let preview = unique.prefix(3).joined(separator: ", ")
        return unique.count > 3 ? "\(preview)…" : preview
    }

    var body: some View {
        if steps.count <= 3 || hasInteractiveOrRunning && steps.count <= 5 {
            AgentStepsTraceView(steps: steps)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if hasInteractiveOrRunning || isStreaming {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: failedCount > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(failedCount > 0 ? .orange : .green)
                        }
                        Text("\(steps.count) pasos")
                            .font(.caption2.weight(.semibold))
                        Text("· \(compactToolSummary)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                if isExpanded {
                    AgentStepsTraceView(steps: steps)
                } else if hasInteractiveOrRunning {
                    AgentStepsTraceView(steps: Array(steps.suffix(2)))
                }
            }
        }
    }
}

// MARK: - Live Web Preview (WKWebView)

private struct WorkshopWebPreviewView: NSViewRepresentable {
    let targetURL: URL
    let readAccessRoot: URL
    let reloadToken: UUID
    let onDidStartLoad: () -> Void
    let onJSError: (String) -> Void

    private static let consoleHandlerName = "localmindConsole"
    private static let consoleHookJS = """
    (function() {
      function send(msg) {
        try { window.webkit.messageHandlers.localmindConsole.postMessage(String(msg)); } catch (_) {}
      }
      window.addEventListener('error', function(e) {
        var loc = (e.lineno ? ' (línea ' + e.lineno + (e.colno ? ':' + e.colno : '') + ')' : '');
        send((e.message || 'Error JS') + loc);
      });
      window.addEventListener('unhandledrejection', function(e) {
        var reason = e.reason ? (e.reason.message || String(e.reason)) : 'Promise rechazada';
        send('UnhandledRejection: ' + reason);
      });
      var origErr = console.error;
      console.error = function() {
        try {
          var parts = Array.prototype.slice.call(arguments).map(function(a) {
            return typeof a === 'object' ? JSON.stringify(a) : String(a);
          });
          send('console.error: ' + parts.join(' '));
        } catch (_) {}
        if (origErr) origErr.apply(console, arguments);
      };
    })();
    """

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var lastTarget: URL?
        var lastToken: UUID?
        var onJSError: (String) -> Void

        init(onJSError: @escaping (String) -> Void) {
            self.onJSError = onJSError
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String, !text.isEmpty else { return }
            let clipped = String(text.prefix(400))
            DispatchQueue.main.async { [onJSError] in
                onJSError(clipped)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onJSError: onJSError)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: Self.consoleHandlerName)
        ucc.addUserScript(WKUserScript(
            source: Self.consoleHookJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        config.userContentController = ucc
        let webView = WKWebView(frame: .zero, configuration: config)
        load(in: webView, context: context)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onJSError = onJSError
        if context.coordinator.lastTarget != targetURL || context.coordinator.lastToken != reloadToken {
            load(in: webView, context: context)
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: consoleHandlerName)
    }

    private func load(in webView: WKWebView, context: Context) {
        context.coordinator.lastTarget = targetURL
        context.coordinator.lastToken = reloadToken
        DispatchQueue.main.async {
            onDidStartLoad()
        }
        if targetURL.isFileURL {
            webView.loadFileURL(targetURL, allowingReadAccessTo: readAccessRoot)
        } else {
            webView.load(URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }
}

// MARK: - Simple Wrap Stack for Modified Files

private struct FlowWrapFiles<Content: View>: View {
    let files: [String]
    let itemView: (String) -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(files, id: \.self) { f in
                    itemView(f)
                }
            }
        }
    }
}
