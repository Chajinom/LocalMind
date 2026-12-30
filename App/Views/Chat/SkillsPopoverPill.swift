import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AgentHarness

struct SkillsPopoverPill: View {
    @Environment(AppState.self) private var appState
    var compact: Bool = false

    @State private var isPresented = false
    @State private var isDropTargeted = false
    @State private var showQuickCreator = false
    @State private var newName = ""
    @State private var newDescription = ""
    @State private var newInstructions = ""
    @State private var feedbackMessage: String?

    private var activeCount: Int {
        appState.activeSkillSlugsForCurrentChat.count
    }

    var body: some View {
        Button {
            appState.refreshInstalledSkills()
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: activeCount > 0 ? "book.fill" : "book.closed")
                    .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                if !compact {
                    Text(activeCount > 0 ? "Skills (\(activeCount))" : "Skills")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                } else if activeCount > 0 {
                    Text("\(activeCount)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 6 : 6)
            .background(
                Capsule()
                    .fill(activeCount > 0 ? Color.indigo.opacity(0.16) : Color.primary.opacity(0.06))
            )
            .foregroundStyle(activeCount > 0 ? Color.indigo : .secondary)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help("Skills estándar (`SKILL.md` de Claude / OpenClaw / Devin): enciende o apaga reglas por chat")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            popoverContent
                .frame(width: 360)
                .padding(14)
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Skills (`SKILL.md`)")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Activas solo en este chat · compatible con Claude, OpenClaw y Devin")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showQuickCreator.toggle()
                } label: {
                    Image(systemName: showQuickCreator ? "xmark" : "plus")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Crear nueva skill rápida")

                Button {
                    importSkillViaPanel()
                } label: {
                    Label("Importar", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.indigo.opacity(0.14), in: Capsule())
                        .foregroundStyle(.indigo)
                }
                .buttonStyle(.plain)
                .help("Importar archivo SKILL.md, .md o carpeta de skill")
            }

            if let feedbackMessage {
                Text(feedbackMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if showQuickCreator {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Nombre (ej. Diseño Editorial, Swift 6 Senior)", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                    TextField("Resumen corto (opcional)", text: $newDescription)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                    TextEditor(text: $newInstructions)
                        .font(.system(size: 12))
                        .frame(height: 82)
                        .padding(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                        )
                    HStack {
                        Spacer()
                        Button("Cancelar") {
                            showQuickCreator = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                        Button("Guardar y activar") {
                            let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let trimmedBody = newInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmedName.isEmpty, !trimmedBody.isEmpty else { return }
                            if let err = appState.createQuickSkill(
                                name: trimmedName,
                                description: newDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                                instructions: trimmedBody,
                                activateInCurrentChat: true
                            ) {
                                feedbackMessage = err
                            } else {
                                newName = ""
                                newDescription = ""
                                newInstructions = ""
                                showQuickCreator = false
                                feedbackMessage = "Skill creada y activada en este chat."
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if appState.installedSkills.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 24))
                        .foregroundStyle(.indigo.opacity(0.75))
                    Text("Arrastra aquí cualquier `SKILL.md` o haz clic en Importar")
                        .font(.system(size: 12, weight: .medium))
                        .multilineTextAlignment(.center)
                    Text("Las skills activadas moldean las reglas, estilo y checklist de cualquier modelo (local o nube) solo en este chat.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.indigo : Color.primary.opacity(0.14),
                            style: StrokeStyle(lineWidth: 1.3, dash: [5, 4])
                        )
                        .background(
                            (isDropTargeted ? Color.indigo.opacity(0.08) : Color.primary.opacity(0.02))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        )
                )
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(appState.installedSkills) { skill in
                            skillRow(skill)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }

            HStack {
                Text("Suelta un `.md` encima para importar")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    let store = ForgedSkillStore()
                    try? FileManager.default.createDirectory(at: store.rootDirectory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(store.rootDirectory)
                } label: {
                    Label("Abrir carpeta", systemImage: "folder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            var imported = 0
            for url in urls {
                if appState.importSkill(from: url, activateInCurrentChat: true) == nil {
                    imported += 1
                }
            }
            if imported > 0 {
                feedbackMessage = imported == 1 ? "Skill importada y activada." : "\(imported) skills importadas y activadas."
                return true
            }
            return false
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }

    private func skillRow(_ skill: ForgedSkillManifest) -> some View {
        let isOn = appState.activeSkillSlugsForCurrentChat.contains(skill.slug)
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: skill.scriptFilename != nil ? "bolt.fill" : "book.closed.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn ? Color.indigo : .secondary)
                .frame(width: 24, height: 24)
                .background((isOn ? Color.indigo.opacity(0.14) : Color.primary.opacity(0.06)), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(skill.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    if skill.scriptFilename != nil {
                        Text("Script")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(skill.description)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(
                get: { appState.activeSkillSlugsForCurrentChat.contains(skill.slug) },
                set: { _ in appState.toggleSkill(skill.slug) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isOn ? Color.indigo.opacity(0.07) : Color.primary.opacity(0.03))
        )
        .contextMenu {
            Button("Mostrar en Finder") {
                let dir = ForgedSkillStore().skillDirectory(slug: skill.slug)
                NSWorkspace.shared.activateFileViewerSelecting([dir])
            }
            Divider()
            Button("Eliminar skill", role: .destructive) {
                appState.deleteSkill(slug: skill.slug)
                feedbackMessage = "Skill eliminada."
            }
        }
    }

    private func importSkillViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "Importar Skill (SKILL.md o carpeta)"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: "md") ?? .plainText,
            .plainText,
            .folder
        ]
        if panel.runModal() == .OK {
            var count = 0
            var lastError: String?
            for url in panel.urls {
                if let err = appState.importSkill(from: url, activateInCurrentChat: true) {
                    lastError = err
                } else {
                    count += 1
                }
            }
            if count > 0 {
                feedbackMessage = count == 1 ? "Skill importada y activada en este chat." : "\(count) skills importadas y activadas."
            } else if let lastError {
                feedbackMessage = lastError
            }
        }
    }
}
