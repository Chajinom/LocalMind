import SwiftUI
import CoreDomain

// MARK: - Workflows & Automations (Sprint 3)

struct WorkflowsView: View {
    @Environment(AppState.self) private var appState
    @State private var showArchitect = false
    @State private var architectGoal = ""
    @State private var isArchitecting = false
    @State private var expandedRunWorkflowID: UUID? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if appState.workflows.isEmpty {
                    emptyState
                } else {
                    ForEach(appState.workflows) { wf in
                        workflowCard(wf)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showArchitect) {
            architectSheet
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Flujos y Automatizaciones")
                    .font(.title2.weight(.bold))
                Text("Rutinas deterministas que corren igual cada vez — incluso con modelos pequeños. Prográmalas o ejecútalas con 1 clic.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showArchitect = true
            } label: {
                Label("Crear con IA", systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .help("Describe la rutina en español y el Arquitecto diseña el Workflow por ti")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("Aún no hay flujos")
                .font(.headline)
            Text("Pídele al Director en el chat que automatice una rutina, o usa «Crear con IA».")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private func workflowCard(_ wf: WorkflowDefinition) -> some View {
        let isRunning = appState.runningWorkflowIDs.contains(wf.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: wf.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(wf.accentColor.swiftUIColor)
                    .frame(width: 40, height: 40)
                    .background(wf.accentColor.swiftUIColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(wf.name)
                            .font(.headline)
                        Text(wf.schedule.badgeText)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(wf.isAutomationEnabled ? Color.green.opacity(0.15) : Color.primary.opacity(0.08), in: Capsule())
                            .foregroundStyle(wf.isAutomationEnabled ? .green : .secondary)
                        if wf.isBuiltIn {
                            Text("de fábrica")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text(wf.description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack(spacing: 10) {
                        Label("\(wf.steps.count) pasos", systemImage: "list.number")
                        if let lastRun = wf.lastRunAt {
                            Label {
                                Text(lastRun, format: .relative(presentation: .named))
                            } icon: {
                                Image(systemName: wf.lastRunStatus == .completed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(wf.lastRunStatus == .completed ? .green : .red)
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }

                Spacer()

                VStack(spacing: 6) {
                    Button {
                        Task { await appState.runWorkflow(wf) }
                    } label: {
                        if isRunning {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(appState.workflowLiveStatus[wf.id] ?? "Corriendo…")
                                    .lineLimit(1)
                            }
                            .frame(minWidth: 130)
                        } else {
                            Label("Ejecutar", systemImage: "play.fill")
                                .frame(minWidth: 100)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(wf.accentColor.swiftUIColor)
                    .disabled(isRunning || appState.engineStatus != .ready)

                    Toggle("Automático", isOn: Binding(
                        get: { wf.isAutomationEnabled },
                        set: { newVal in
                            var copy = wf
                            copy.isAutomationEnabled = newVal
                            Task { await appState.saveWorkflow(copy) }
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(wf.schedule.kind == .manual)
                    .help(wf.schedule.kind == .manual ? "Este flujo es manual: cambia su horario al editarlo" : "Correr automáticamente según su horario")
                }
            }

            // Steps mini-map
            HStack(spacing: 6) {
                ForEach(Array(wf.steps.enumerated()), id: \.element.id) { idx, step in
                    HStack(spacing: 4) {
                        Image(systemName: step.kind.icon)
                            .font(.caption2)
                        Text(step.name)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
                    if idx < wf.steps.count - 1 {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8))
                            .foregroundStyle(.quaternary)
                    }
                }
            }

            // Last run output (expandable)
            if let summary = wf.lastRunSummary, !summary.isEmpty {
                DisclosureGroup(isExpanded: Binding(
                    get: { expandedRunWorkflowID == wf.id },
                    set: { expandedRunWorkflowID = $0 ? wf.id : nil }
                )) {
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } label: {
                    Text("Último resultado")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            if !wf.isBuiltIn {
                HStack {
                    Spacer()
                    Button(role: .destructive) {
                        Task { await appState.deleteWorkflow(id: wf.id) }
                    } label: {
                        Label("Eliminar", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red.opacity(0.8))
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var architectSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Arquitecto de Flujos")
                .font(.title3.weight(.bold))
            Text("Describe la rutina en español. Ejemplos: «Cada mañana busca ofertas de empleo de diseñador remoto y resúmeme las 3 mejores» o «Vigila si hay estrenos nuevos de películas de ciencia ficción».")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextEditor(text: $architectGoal)
                .font(.body)
                .frame(minHeight: 110)
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack {
                Spacer()
                Button("Cancelar") { showArchitect = false }
                    .keyboardShortcut(.cancelAction)
                Button {
                    isArchitecting = true
                    Task {
                        await appState.architectWorkflow(goal: architectGoal)
                        isArchitecting = false
                        showArchitect = false
                        architectGoal = ""
                    }
                } label: {
                    if isArchitecting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Diseñando…")
                        }
                    } else {
                        Label("Diseñar Flujo", systemImage: "sparkles")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(architectGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isArchitecting || appState.engineStatus != .ready)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
