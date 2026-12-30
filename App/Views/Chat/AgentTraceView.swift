import SwiftUI
import AppKit
import CoreDomain

struct AgentStepsTraceView: View {
    let steps: [AgentToolStep]
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(steps) { step in
                switch step.status {
                case .awaitingApproval:
                    ApprovalGateCard(step: step) { approved in
                        appState.approveToolStep(id: step.id, approved: approved)
                    }
                case .awaitingUserInput:
                    AskUserQuestionCard(step: step) { answer in
                        appState.answerToolStep(id: step.id, answer: answer)
                    }
                default:
                    ToolStepTraceRow(step: step)
                }
            }
        }
    }
}

struct AgentInteractiveCardsView: View {
    let steps: [AgentToolStep]
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(steps) { step in
                switch step.status {
                case .awaitingApproval:
                    ApprovalGateCard(step: step) { approved in
                        appState.approveToolStep(id: step.id, approved: approved)
                    }
                case .awaitingUserInput:
                    AskUserQuestionCard(step: step) { answer in
                        appState.answerToolStep(id: step.id, answer: answer)
                    }
                default:
                    EmptyView()
                }
            }
        }
    }
}

extension AgentToolStep {
    var isAwaitingUserAction: Bool {
        status == .awaitingApproval || status == .awaitingUserInput
    }
}

// MARK: - Compact Tool Trace Row (Green / Yellow / Completed / Denied)

private struct ToolStepTraceRow: View {
    let step: AgentToolStep
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    guard step.output != nil else { return }
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        if step.status == .running {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: iconName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(statusColor)
                        }

                        Text(step.toolName)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.88))

                        if !step.summary.isEmpty {
                            Text(step.summary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        if let ms = step.durationMs {
                            Text("\(ms) ms")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }

                        if step.output != nil {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(statusColor.opacity(0.08))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(statusColor.opacity(0.22), lineWidth: 0.8)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if let artifactURL = extractedArtifactURL {
                    Button {
                        NSWorkspace.shared.open(artifactURL)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.forward.app.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Abrir Artifact")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.indigo.opacity(0.12)))
                        .overlay(Capsule().strokeBorder(Color.indigo.opacity(0.3), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
            }

            if isExpanded, let output = step.output {
                VStack(alignment: .leading, spacing: 6) {
                    Text(output.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                )
            }
        }
    }

    private var extractedArtifactURL: URL? {
        guard step.toolName == "artifact_create", step.status == .completed, let output = step.output else {
            return nil
        }
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("ARTIFACT_PATH:") {
                let rawPath = trimmed.replacingOccurrences(of: "ARTIFACT_PATH:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if !rawPath.isEmpty {
                    return URL(fileURLWithPath: rawPath)
                }
            }
        }
        return nil
    }

    private var iconName: String {
        if step.toolName.hasPrefix("memory_") {
            return "brain.head.profile"
        }
        if step.toolName.hasPrefix("knowledge_") {
            return "books.vertical.fill"
        }
        if step.toolName.hasPrefix("skill_") {
            return "wand.and.stars"
        }
        switch step.status {
        case .completed:
            switch step.toolName {
            case "fs_outline": return "list.bullet.indent"
            case "fs_list": return "folder"
            case "fs_read": return "doc.text"
            case "fs_search": return "magnifyingglass"
            case "fs_edit": return "pencil.line"
            case "fs_write": return "square.and.pencil"
            case "artifact_create": return "macwindow.badge.plus"
            case "swarm_classify_dataset": return "sparkles.rectangle.stack.fill"
            case "agent_plan": return "checklist"
            case "delegate_to_bot": return "person.2.wave.2.fill"
            case "swarm_delegate": return "person.3.sequence.fill"
            case "mission_execute_batch": return "flag.checkered.2.crossed"
            case "shell_exec": return "terminal"
            case "mail_inspect": return "envelope.badge.shield.half.filled"
            case "mail_search_messages", "mail_read_message": return "envelope.open.fill"
            case "mail_create_draft": return "square.and.pencil"
            case "mail_trash_senders": return "trash.circle.fill"
            case "calendar_events", "calendar_create_event", "calendar_delete_event": return "calendar"
            case "reminders_list", "reminders_create", "reminders_complete": return "checklist.checked"
            case "contacts_search": return "person.crop.circle"
            case "notes_list", "notes_read", "notes_create": return "note.text"
            case "shortcuts_list", "shortcuts_run": return "command.square.fill"
            case "workflow_list", "workflow_create", "workflow_run": return "arrow.triangle.branch"
            case "repo_map": return "map.fill"
            case "code_patch": return "doc.badge.gearshape.fill"
            case "code_verify": return "checkmark.seal.fill"
            case "git_inspect": return "point.topleft.down.curvedto.point.bottomright.up"
            case "news_radar": return "dot.radiowaves.left.and.right"
            case "context_relay": return "arrow.trianglehead.2.clockwise.rotate.90"
            case "web_search", "web_fetch": return "globe"
            case "ask_user": return "person.crop.circle.badge.questionmark"
            default: return "checkmark.circle.fill"
            }
        case .denied:
            return "hand.raised.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        default:
            return "gearshape"
        }
    }

    private var statusColor: Color {
        if step.toolName.hasPrefix("memory_") && step.status == .completed {
            return .purple
        }
        if step.toolName == "delegate_to_bot" && step.status == .completed {
            return .indigo
        }
        if step.toolName.hasPrefix("knowledge_") && step.status == .completed {
            return .indigo
        }
        switch step.status {
        case .running: return .blue
        case .completed: return .teal
        case .denied: return .orange
        case .failed: return .red
        case .awaitingApproval, .awaitingUserInput: return .orange
        }
    }
}

// MARK: - Red-Tier Permission Approval Card

private struct ApprovalGateCard: View {
    let step: AgentToolStep
    let onDecide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.orange)

                Text("Permiso requerido · \(step.toolName)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()
            }

            if let preview = step.previewDetail, !preview.isEmpty {
                if step.toolName == "code_patch" || preview.hasPrefix("--- a/") {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(preview.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(diffLineForeground(line))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(diffLineBackground(line))
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                } else {
                    Text(preview)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )
                }
            }

            HStack(spacing: 10) {
                Button {
                    onDecide(true)
                } label: {
                    Label("Aprobar y ejecutar", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    onDecide(false)
                } label: {
                    Label("Denegar", systemImage: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private func diffLineForeground(_ line: String) -> Color {
        if line.hasPrefix("+ ") || line.hasPrefix("+++") { return .green }
        if line.hasPrefix("- ") || line.hasPrefix("---") { return .red }
        if line.hasPrefix("@@") { return .blue }
        return .secondary
    }

    private func diffLineBackground(_ line: String) -> Color {
        if line.hasPrefix("+ ") { return Color.green.opacity(0.14) }
        if line.hasPrefix("- ") { return Color.red.opacity(0.14) }
        return .clear
    }
}

// MARK: - Interactive `ask_user` Card

private struct AskUserQuestionCard: View {
    let step: AgentToolStep
    let onAnswer: (String) -> Void
    @State private var customAnswer = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(step.summary.isEmpty ? "Pregunta del agente" : step.summary)
                    .font(.system(size: 13, weight: .semibold))
            }

            if let options = step.options, !options.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            onAnswer(option)
                        } label: {
                            HStack {
                                Text(option)
                                    .font(.system(size: 12.5, weight: .medium))
                                Spacer()
                                Image(systemName: "arrow.right.circle")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.1))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("O escribe tu respuesta…", text: $customAnswer)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .onSubmit {
                        let trimmed = customAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { onAnswer(trimmed) }
                    }

                Button("Responder") {
                    let trimmed = customAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { onAnswer(trimmed) }
                }
                .font(.system(size: 12, weight: .semibold))
                .disabled(customAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.accentColor.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }
}
