import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CoreDomain

private let chatColumnMaxWidth: CGFloat = 780

struct ChatView: View {
    @Environment(AppState.self) private var appState
    @State private var draft = ""
    @State private var isDropTargeted = false
    private static let bottomAnchorID = "CHAT_BOTTOM_ANCHOR"

    private var assistantHeaderTitle: String {
        let modelLabel = appState.activeModel.map { appState.shortName(for: $0) } ?? "LocalMind"
        if appState.activePersona.id != AgentPersona.superExpertID {
            return "\(appState.activePersona.name) · \(modelLabel)"
        }
        return modelLabel
    }

    private var assistantHeaderIcon: String {
        if appState.activePersona.id != AgentPersona.superExpertID {
            return appState.activePersona.icon
        }
        return appState.activeModel.map { appState.iconName(for: $0) } ?? "sparkles"
    }

    var body: some View {
        Group {
            if appState.messages.isEmpty {
                EmptyChatView { prompt in
                    appState.send(prompt)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 24) {
                            ForEach(appState.messages) { message in
                                MessageRow(
                                    message: message,
                                    modelName: assistantHeaderTitle,
                                    modelIcon: assistantHeaderIcon,
                                    technicalModelName: appState.activeModel?.displayName
                                )
                                .id(message.id)
                            }

                            Color.clear
                                .frame(height: 22)
                                .id(Self.bottomAnchorID)
                        }
                        .frame(maxWidth: chatColumnMaxWidth)
                        .padding(.horizontal, 28)
                        .padding(.top, 38)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.automatic)
                    .onAppear {
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                    .onChange(of: appState.selectedConversationID) { _, _ in
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                    .onChange(of: appState.messages.count) { _, _ in
                        scrollToBottom(proxy: proxy, animated: true)
                    }
                    .onChange(of: appState.messages.last?.content) { _, _ in
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                    .onChange(of: appState.messages.last?.thinking) { _, _ in
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                    .onChange(of: appState.messages.last?.agentSteps) { _, _ in
                        scrollToBottom(proxy: proxy, animated: true)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color(nsColor: .textBackgroundColor).opacity(0),
                        Color(nsColor: .textBackgroundColor).opacity(0.92),
                        Color(nsColor: .textBackgroundColor)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 18)
                .allowsHitTesting(false)

                ComposerView(draft: $draft)
                    .frame(maxWidth: chatColumnMaxWidth)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        )
                        .padding(14)

                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("Suelta imágenes, documentos o carpetas")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("Visión directa en RAM (sin llenar disco) · Documentos Zero-Copy")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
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
                    } else {
                        resolvedURL = nil
                    }
                    if let resolvedURL {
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

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        guard !appState.messages.isEmpty else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
    }
}

// MARK: - Empty State (Interactive Team Greeting or Selected Bot Welcome)

struct EmptyChatView: View {
    @Environment(AppState.self) private var appState
    let onSelectPrompt: (String) -> Void

    var body: some View {
        if appState.activePersona.isOrchestrator {
            TeamGreetingCard(onSelectPrompt: onSelectPrompt)
        } else {
            SelectedBotWelcomeCard(bot: appState.activePersona, onSelectPrompt: onSelectPrompt)
        }
    }
}

// MARK: - Message Row (True Right/Left Alignment)

struct MessageRow: View {
    let message: ChatMessage
    let modelName: String
    var modelIcon: String = "sparkles"
    var technicalModelName: String? = nil

    var body: some View {
        switch message.role {
        case .user:
            UserMessageBubble(message: message)
        case .assistant, .system, .tool:
            AssistantMessageView(
                message: message,
                modelName: modelName,
                modelIcon: modelIcon,
                technicalModelName: technicalModelName
            )
        }
    }
}

private struct UserMessageBubble: View {
    @Environment(AppState.self) private var appState
    let message: ChatMessage

    @State private var isHovering = false
    @State private var isEditing = false
    @State private var editDraft = ""
    @State private var copied = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 100)

            VStack(alignment: .trailing, spacing: 7) {
                if !message.attachments.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(message.attachments) { att in
                            SentAttachmentBadge(attachment: att)
                        }
                    }
                }

                if isEditing {
                    VStack(alignment: .trailing, spacing: 8) {
                        TextEditor(text: $editDraft)
                            .font(.system(size: 14))
                            .frame(minWidth: 320, maxWidth: 520, minHeight: 68, maxHeight: 160)
                            .padding(8)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1.2)
                            )

                        HStack(spacing: 8) {
                            Button("Cancelar") {
                                isEditing = false
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)

                            Button("Guardar y reenviar") {
                                let updated = editDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !updated.isEmpty else { return }
                                isEditing = false
                                appState.editAndResendUserMessage(message, newContent: updated)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(editDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isGenerating)
                        }
                    }
                } else {
                    Text(message.content)
                        .font(.system(size: 14.5))
                        .lineSpacing(3.5)
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.85)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: UnevenRoundedRectangle(
                                topLeadingRadius: 18,
                                bottomLeadingRadius: 18,
                                bottomTrailingRadius: 5,
                                topTrailingRadius: 18,
                                style: .continuous
                            )
                        )
                        .shadow(color: Color.accentColor.opacity(0.16), radius: 6, y: 2)
                        .contextMenu {
                            Button("Copiar mensaje") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.content, forType: .string)
                            }
                            if !appState.isGenerating {
                                Button("Editar y reenviar") {
                                    editDraft = message.content
                                    isEditing = true
                                }
                            }
                        }

                    HStack(spacing: 6) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.content, forType: .string)
                            copied = true
                            Task {
                                try? await Task.sleep(nanoseconds: 1_400_000_000)
                                copied = false
                            }
                        } label: {
                            Label(copied ? "Copiado" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(copied ? .green : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        if !appState.isGenerating {
                            Button {
                                editDraft = message.content
                                isEditing = true
                            } label: {
                                Label("Editar", systemImage: "pencil")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .opacity(isHovering || copied ? 1 : 0)
                    .animation(.easeInOut(duration: 0.14), value: isHovering)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onHover { isHovering = $0 }
    }
}

private struct SentAttachmentBadge: View {
    let attachment: ChatAttachment

    var body: some View {
        if attachment.kind == .image,
           let path = attachment.filePath,
           let nsImage = NSImage(contentsOfFile: path) {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            } label: {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 150, height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .help(attachment.displayName)
        } else {
            Button {
                if let path = attachment.filePath {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: attachment.kind == .directory ? "folder.fill" : "doc.text.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(attachment.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 210)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.1), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .help(attachment.filePath ?? attachment.displayName)
        }
    }
}

private struct AssistantMessageView: View {
    @Environment(AppState.self) private var appState
    let message: ChatMessage
    let modelName: String
    var modelIcon: String = "sparkles"
    var technicalModelName: String? = nil
    @State private var thinkingExpanded = false
    @State private var copied = false
    @State private var isHovering = false

    private var isActivelyThinking: Bool {
        message.status == .streaming
            && !(message.thinking ?? "").isEmpty
            && message.content.isEmpty
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 28, height: 28)
                Image(systemName: modelIcon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(message.modelLabel ?? modelName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help(technicalModelName ?? modelName)
                }

                if let thinking = message.thinking, !thinking.isEmpty {
                    ThinkingDisclosureView(
                        thinking: thinking,
                        isLive: isActivelyThinking,
                        isExpanded: $thinkingExpanded
                    )
                }

                let traceSteps = message.agentSteps.filter { !$0.isAwaitingUserAction }
                let interactiveSteps = message.agentSteps.filter { $0.isAwaitingUserAction }

                if !traceSteps.isEmpty {
                    AgentStepsTraceView(steps: traceSteps)
                }

                if !message.responseComponents.isEmpty {
                    ForEach(message.responseComponents) { component in
                        LiveResponseComponentView(component: component)
                    }
                }

                let hasRenderedNewsDigest = message.responseComponents.contains {
                    $0.kind == .newsDigest && $0.decodedNewsDigestPayload != nil
                }
                if !message.content.isEmpty && !hasRenderedNewsDigest {
                    MarkdownMessageContent(rawText: message.content)
                } else if message.content.isEmpty && message.status == .streaming
                            && (message.thinking ?? "").isEmpty
                            && message.agentSteps.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(String(localized: "chat.thinking.live"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                if !interactiveSteps.isEmpty {
                    AgentInteractiveCardsView(steps: interactiveSteps)
                }

                if message.status == .failed {
                    Label(String(localized: "chat.failed"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if (message.status == .completed || message.status == .failed) && !message.content.isEmpty {
                    HStack(spacing: 8) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.content, forType: .string)
                            copied = true
                            Task {
                                try? await Task.sleep(nanoseconds: 1_600_000_000)
                                copied = false
                            }
                        } label: {
                            Label(
                                copied ? String(localized: "chat.copied") : String(localized: "chat.copy"),
                                systemImage: copied ? "checkmark" : "doc.on.doc"
                            )
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(copied ? .green : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        if !appState.isGenerating && appState.engineStatus == .ready && message.modelLabel != "Local" {
                            Button {
                                appState.retryAssistantMessage(message)
                            } label: {
                                Label("Reintentar", systemImage: "arrow.clockwise")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Regenerar esta respuesta con el modelo activo")
                        }

                        if let usage = message.usage {
                            if let tps = usage.tokensPerSecond, tps > 0.1 {
                                let ttftPart = usage.ttftMs.map { " · TTFT \(ContextRingPill.formatTTFT($0))" } ?? ""
                                HStack(spacing: 4) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 9))
                                    Text(String(format: "%.1f tok/s%@", tps, ttftPart))
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                }
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.09), in: Capsule())
                                .help("Velocidad de generación y tiempo al primer token (TTFT)")
                            }

                            if let cost = usage.costUSD {
                                HStack(spacing: 5) {
                                    Image(systemName: "cloud.fill")
                                        .font(.system(size: 9.5))
                                    Text("\(CloudCostFormatter.formatUSD(cost)) · \(CloudCostFormatter.formatTokens(usage.totalTokens)) tok")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                }
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.09), in: Capsule())
                                .help("Entrada: \(usage.promptTokens) tok · Salida: \(usage.completionTokens) tok")
                            }
                        }
                    }
                    .opacity(isHovering || copied || message.usage?.costUSD != nil || message.usage?.tokensPerSecond != nil ? 1 : 0.45)
                    .animation(.easeInOut(duration: 0.15), value: isHovering)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Compact Thinking Pill & Expandable Card

private struct ThinkingDisclosureView: View {
    let thinking: String
    let isLive: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    if isLive {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "brain")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
                    }

                    Text(isLive ? String(localized: "chat.thinking.live") : String(localized: "chat.thinking"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color.orange.opacity(0.09))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.orange.opacity(0.2), lineWidth: 0.8)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if isExpanded {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.orange.opacity(0.55))
                        .frame(width: 3)

                    Text(thinking.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 12.5, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

// MARK: - Rich Markdown & Fenced Code Blocks

struct MarkdownMessageContent: View {
    let rawText: String

    private enum Segment {
        case prose(String)
        case code(language: String, code: String)
    }

    private var segments: [Segment] {
        var result: [Segment] = []
        let lines = rawText.components(separatedBy: "\n")
        var proseBuffer: [String] = []
        var codeBuffer: [String] = []
        var inCode = false
        var codeLang = ""

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    result.append(.code(language: codeLang, code: codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    codeLang = ""
                    inCode = false
                } else {
                    let prose = proseBuffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !prose.isEmpty { result.append(.prose(prose)) }
                    proseBuffer.removeAll()
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else if inCode {
                codeBuffer.append(line)
            } else {
                proseBuffer.append(line)
            }
        }

        if inCode {
            result.append(.code(language: codeLang, code: codeBuffer.joined(separator: "\n")))
        } else {
            let prose = proseBuffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !prose.isEmpty { result.append(.prose(prose)) }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let text):
                    ProseBlocksView(text: text)
                case .code(let language, let code):
                    CodeBlockCard(language: language, code: code)
                }
            }
        }
    }
}

private struct ProseBlocksView: View {
    let text: String
    @Environment(AppState.self) private var appState

    private var normalizedBlocks: [String] {
        let base = appState.preferences.plainCleanText
            ? GenerationPreferences.cleanMarkdownEmphasis(text)
            : text

        var out: [String] = []
        var current: [String] = []
        for line in base.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !current.isEmpty {
                    out.append(current.joined(separator: "\n"))
                    current.removeAll()
                }
            } else if !appState.preferences.plainCleanText && trimmed.hasPrefix("#") {
                if !current.isEmpty {
                    out.append(current.joined(separator: "\n"))
                    current.removeAll()
                }
                out.append(trimmed)
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            out.append(current.joined(separator: "\n"))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(normalizedBlocks.enumerated()), id: \.offset) { _, block in
                formattedParagraph(block)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func formattedParagraph(_ block: String) -> some View {
        if !appState.preferences.plainCleanText, block.hasPrefix("### ") {
            Text(inlineAttributed(String(block.dropFirst(4))))
                .font(.system(size: 15.5, weight: .semibold))
                .padding(.top, 3)
        } else if !appState.preferences.plainCleanText, block.hasPrefix("## ") {
            Text(inlineAttributed(String(block.dropFirst(3))))
                .font(.system(size: 17, weight: .semibold))
                .padding(.top, 5)
        } else if !appState.preferences.plainCleanText, block.hasPrefix("# ") {
            Text(inlineAttributed(String(block.dropFirst(2))))
                .font(.system(size: 18.5, weight: .bold))
                .padding(.top, 5)
        } else if appState.preferences.plainCleanText {
            Text(block)
                .font(.system(size: 14.5, weight: .regular))
                .lineSpacing(4.5)
                .foregroundStyle(.primary.opacity(0.92))
        } else {
            Text(inlineAttributed(block))
                .font(.system(size: 14.5, weight: .regular))
                .lineSpacing(4.5)
                .foregroundStyle(.primary.opacity(0.92))
        }
    }

    private func inlineAttributed(_ raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: raw, options: options)) ?? AttributedString(raw)
    }
}

private struct CodeBlockCard: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? String(localized: "chat.copied") : String(localized: "chat.copy"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06))

            Divider().opacity(0.5)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(14)
            }
        }
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8)
        )
    }
}

// MARK: - Floating Composer Card

struct ComposerView: View {
    @Binding var draft: String
    @Environment(AppState.self) private var appState
    @FocusState private var focused: Bool

    private var canAnswerLocally: Bool {
        appState.pendingAttachments.isEmpty
            && appState.preferences.livingResponsesEnabled
            && LiveResponsePlanner.directIntent(forUserText: draft) != nil
    }

    private var canSend: Bool {
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !appState.pendingAttachments.isEmpty)
            && (appState.engineStatus == .ready || canAnswerLocally)
            && !appState.isGenerating
    }

    private func openAttachmentPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Adjuntar"
        panel.message = "Selecciona imágenes (Visión), documentos o carpetas"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            appState.attachFile(url: url)
        }
    }

    var body: some View {
        VStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 8) {
                if !appState.pendingAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(appState.pendingAttachments) { att in
                                PendingAttachmentChip(attachment: att) {
                                    appState.removePendingAttachment(att.id)
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.top, 2)
                    }

                    if appState.pendingAttachments.contains(where: { $0.kind == .image }),
                       let model = appState.activeModel,
                       !model.isMultimodal {
                        Label("El modelo activo figura sin Visión; si no la lee, prueba Gemini 3 Flash, GPT Luna o Gemma 4 31B (:free).", systemImage: "eye.slash")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                TextField(
                    appState.pendingAttachments.isEmpty
                        ? String(localized: "chat.composer.placeholder")
                        : "Pregunta lo que quieras sobre el adjunto…",
                    text: $draft,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 14.5))
                .lineLimit(1...10)
                .focused($focused)
                .onChange(of: draft) { _, newValue in
                    let converted = appState.extractDroppedFilePathsIfPresent(in: newValue)
                    if converted != newValue {
                        draft = converted
                    }
                }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    if press.modifiers.contains(.shift) {
                        return .ignored
                    }
                    if canSend {
                        send()
                    }
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "vV"), phases: .down) { press in
                    guard press.modifiers == .command else { return .ignored }
                    return appState.attachClipboardFilesOrImageIfNonTextPaste() ? .handled : .ignored
                }
                .padding(.top, 2)
                .padding(.horizontal, 4)

                HStack(alignment: .center, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        composerControlsRow(compact: false)
                        composerControlsRow(compact: true)
                    }

                    Spacer(minLength: 4)

                    if appState.isGenerating {
                        Button {
                            appState.stopGeneration()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color.red.opacity(0.14))
                                    .frame(width: 30, height: 30)
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.red)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button(action: send) {
                            ZStack {
                                Circle()
                                    .fill(canSend ? Color.accentColor : Color.primary.opacity(0.08))
                                    .frame(width: 30, height: 30)
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(canSend ? .white : .secondary.opacity(0.5))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        focused ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.1),
                        lineWidth: focused ? 1.2 : 0.8
                    )
            )
            .animation(.easeInOut(duration: 0.15), value: focused)

            if let context = appState.latestMacContext {
                HStack(spacing: 5) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 9.5))
                    Text("Viendo: \(context.displayChip)")
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05))
                .clipShape(Capsule())
                .padding(.horizontal, 6)
            }

            if appState.isActiveModelCloud {
                HStack(spacing: 6) {
                    Image(systemName: appState.isOverMonthlyCloudBudget ? "exclamationmark.triangle.fill" : "cloud.fill")
                        .font(.system(size: 10))
                    Text("Modo Nube · OpenRouter · Sesión \(CloudCostFormatter.formatUSD(appState.sessionCloudCostUSD)) · Hoy \(CloudCostFormatter.formatUSD(appState.cloudUsageSummary.todayUSD))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                    if appState.isOverMonthlyCloudBudget {
                        Text("(alerta mensual superada)")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .foregroundStyle(appState.isOverMonthlyCloudBudget ? .orange : .blue)
            } else {
                Text(String(localized: "chat.composer.hint"))
                    .font(.system(size: 11))
                    .foregroundStyle(.quaternary)
            }
        }
        .task { focused = true }
    }

    @ViewBuilder
    private func composerControlsRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 5 : 6) {
            Button(action: openAttachmentPicker) {
                Image(systemName: "paperclip")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Adjuntar imagen (Visión), documento o carpeta sin copiar datos pesados")

            Button {
                _ = appState.attachImageFromClipboard()
            } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Pegar captura o imagen copiada en el portapapeles")

            Button {
                appState.agentModeEnabled.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appState.agentModeEnabled ? "wrench.and.screwdriver.fill" : "bubble.left")
                        .font(.system(size: 11, weight: .semibold))
                    if !compact {
                        Text(appState.agentModeEnabled ? "Agente" : "Chat")
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, compact ? 7 : 9)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(appState.agentModeEnabled ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                )
                .foregroundStyle(appState.agentModeEnabled ? Color.accentColor : .secondary)
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .help(appState.agentModeEnabled ? "Modo Agente activo (clic para desactivar herramientas)" : "Modo Chat simple (clic para activar herramientas del Agente)")

            ThinkingTogglePill(compact: compact)

            SkillsPopoverPill(compact: compact)

            ContextRingPill(compact: compact)

            PersonaPickerPill(compact: compact)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func send() {
        let text = draft
        draft = ""
        appState.send(text)
    }
}

private struct PendingAttachmentChip: View {
    let attachment: ChatAttachment
    let onRemove: () -> Void

    private var sizeLabel: String {
        guard attachment.fileSizeBytes > 0 else { return "Carpeta" }
        if attachment.fileSizeBytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(attachment.fileSizeBytes) / 1_048_576)
        }
        return String(format: "%.0f KB", max(1, Double(attachment.fileSizeBytes) / 1024))
    }

    var body: some View {
        HStack(spacing: 8) {
            if attachment.kind == .image,
               let path = attachment.filePath,
               let nsImg = NSImage(contentsOfFile: path) {
                Image(nsImage: nsImg)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 28, height: 28)
                    Image(systemName: attachment.kind == .directory ? "folder.fill" : "doc.text.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 180, alignment: .leading)
                Text(attachment.kind == .image ? "Visión RAM · \(sizeLabel)" : "Zero-Copy · \(sizeLabel)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8)
        )
    }
}

private struct PersonaPickerPill: View {
    @Environment(AppState.self) private var appState
    var compact: Bool = false

    private var botColor: Color {
        appState.activePersona.accentColor.swiftUIColor
    }

    var body: some View {
        Menu {
            ForEach(appState.personas) { persona in
                Button {
                    appState.activePersona = persona
                } label: {
                    Label("\(persona.name) · \(persona.effectiveBadgeLabel)", systemImage: persona.icon)
                }
            }
            Divider()
            Button {
                appState.showCreateBotSheet = true
            } label: {
                Label("Crear nuevo Bot…", systemImage: "plus.circle")
            }
            Button {
                appState.botBeingEdited = appState.activePersona
            } label: {
                Label("Configurar \(appState.activePersona.name)…", systemImage: "slider.horizontal.3")
            }
            Button {
                appState.sidebarSection = .knowledge
            } label: {
                Label("Segundo Cerebro y Libros…", systemImage: "books.vertical")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.activePersona.icon)
                    .font(.system(size: 10.5, weight: .semibold))
                if !compact {
                    Text(appState.activePersona.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(botColor.opacity(0.14))
            )
            .foregroundStyle(botColor)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Bot activo: \(appState.activePersona.name) (clic para cambiar o crear uno nuevo)")
    }
}

private struct ThinkingTogglePill: View {
    @Environment(AppState.self) private var appState
    var compact: Bool = false

    private var isThinking: Bool {
        appState.preferences.thinkingEnabled
    }

    var body: some View {
        Button {
            appState.preferences.thinkingEnabled.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isThinking ? "brain" : "bolt.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                if !compact {
                    Text(isThinking ? "Razonar" : "Rápido")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isThinking ? Color.orange.opacity(0.16) : Color.green.opacity(0.14))
            )
            .foregroundStyle(isThinking ? Color.orange : Color.green)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help(isThinking ? "Razonamiento profundo activo (clic para pasar a ⚡ Rápido)" : "Modo ⚡ Rápido activo (<1s de respuesta · clic para encender 🧠 Razonamiento profundo)")
    }
}
