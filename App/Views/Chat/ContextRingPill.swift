import SwiftUI
import CoreDomain

struct ContextRingPill: View {
    @Environment(AppState.self) private var appState
    var compact: Bool = false

    @State private var showPopover = false
    @State private var statusBanner: String?

    private var fraction: Double {
        appState.contextUsageFraction
    }

    private var ringColor: Color {
        if fraction >= 0.80 { return .red }
        if fraction >= 0.55 { return .orange }
        return .green
    }

    private var percentText: String {
        "\(Int((fraction * 100).rounded()))%"
    }

    var body: some View {
        Button {
            statusBanner = nil
            showPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 2.2)
                    Circle()
                        .trim(from: 0, to: max(0.03, fraction))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)

                if !compact {
                    Text(percentText)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .foregroundStyle(fraction >= 0.80 ? ringColor : .secondary)
                }
            }
            .padding(.horizontal, compact ? 7 : 8)
            .padding(.vertical, compact ? 6 : 6)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help("Contexto usado: \(CloudCostFormatter.formatTokens(appState.estimatedUsedContextTokens)) / \(CloudCostFormatter.formatTokens(appState.activeContextWindowTokens)) tokens (\(percentText))")
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.12), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: max(0.03, fraction))
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(percentText)
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ventana de contexto")
                            .font(.system(size: 13, weight: .semibold))
                        Text("\(CloudCostFormatter.formatTokens(appState.estimatedUsedContextTokens)) de \(CloudCostFormatter.formatTokens(appState.activeContextWindowTokens)) tokens")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if let tps = appState.tokensPerSecond {
                    HStack(spacing: 8) {
                        Label(String(format: "%.1f tok/s", tps), systemImage: "bolt.fill")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.orange)
                        if let ttft = appState.lastTurnTTFTMs {
                            Text("· TTFT \(Self.formatTTFT(ttft))")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                }

                Divider()

                let canCompact = appState.messages.count >= 4 && !appState.isGenerating && !appState.isCompactingConversation
                Button {
                    Task {
                        let before = appState.estimatedUsedContextTokens
                        await appState.compactCurrentConversationNow()
                        let after = appState.estimatedUsedContextTokens
                        statusBanner = "Compactado: \(CloudCostFormatter.formatTokens(before)) → \(CloudCostFormatter.formatTokens(after)) tok"
                    }
                } label: {
                    HStack {
                        if appState.isCompactingConversation {
                            ProgressView()
                                .controlSize(.small)
                            Text("Compactando conversación…")
                        } else {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                            Text("Compactar chat ahora")
                        }
                        Spacer()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(canCompact ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                    )
                    .foregroundStyle(canCompact ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canCompact)

                Text("Resume los turnos antiguos en un acta limpia manteniendo los últimos mensajes intactos para que el modelo responda más rápido y preciso.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 270)
            .padding(14)
        }
    }

    static func formatTTFT(_ ms: Int) -> String {
        if ms >= 1_000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        }
        return "\(ms)ms"
    }
}
