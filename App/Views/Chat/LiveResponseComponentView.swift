import SwiftUI
import AppKit
import CoreDomain

struct LiveResponseComponentView: View {
    let component: LiveResponseComponent

    var body: some View {
        switch component.kind {
        case .clockCard:
            LiveClockCard(component: component)
        case .newsDigest:
            LiveNewsDigestCard(component: component)
        }
    }
}

private struct LiveClockCard: View {
    let component: LiveResponseComponent

    private var timeZone: TimeZone {
        component.props["timezone"].flatMap(TimeZone.init(identifier:)) ?? .current
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.teal)
                    Text(String(localized: "liveclock.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 5) {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                        Text(String(localized: "liveclock.live"))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.green)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.09), in: Capsule())
                }

                Text(timeString(for: context.date, in: timeZone))
                    .font(.system(size: 39, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .contentTransition(.numericText())
                    .animation(.linear(duration: 0.12), value: context.date)

                VStack(alignment: .leading, spacing: 3) {
                    Text(dateString(for: context.date, in: timeZone))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.84))
                    Label(timeZone.identifier.replacingOccurrences(of: "_", with: " "), systemImage: "globe.americas.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: 430, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color.teal.opacity(0.13),
                        Color.accentColor.opacity(0.08),
                        Color.primary.opacity(0.035),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.teal.opacity(0.22), lineWidth: 1)
            )
            .shadow(color: Color.teal.opacity(0.08), radius: 10, y: 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "liveclock.title"))
    }

    private func timeString(for date: Date, in zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute().second()
        style.timeZone = zone
        return date.formatted(style)
    }

    private func dateString(for date: Date, in zone: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).year()
        style.timeZone = zone
        return date.formatted(style)
    }
}


private struct LiveNewsDigestCard: View {
    let component: LiveResponseComponent

    private var payload: LiveNewsDigestPayload? {
        component.decodedNewsDigestPayload
    }

    var body: some View {
        if let payload {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "newspaper.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.blue)
                    Text(String(localized: "livenews.title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(payload.generatedAt.formatted(.relative(presentation: .named)))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                        Text(String(localized: "liveclock.live"))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.green)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.09), in: Capsule())
                }

                ForEach(payload.sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 7) {
                            Text(section.title.uppercased())
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.blue)
                            Rectangle()
                                .fill(Color.blue.opacity(0.18))
                                .frame(height: 1)
                        }

                        ForEach(section.items) { item in
                            LiveNewsItemRow(item: item)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 560, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color.blue.opacity(0.13),
                        Color.purple.opacity(0.07),
                        Color.primary.opacity(0.035),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.blue.opacity(0.2), lineWidth: 1)
            )
            .shadow(color: Color.blue.opacity(0.08), radius: 10, y: 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "livenews.title"))
        }
    }
}

private struct LiveNewsItemRow: View {
    let item: LiveNewsItem
    @State private var isHovering = false

    private var sourceInitial: String {
        String((item.source?.trimmingCharacters(in: .whitespacesAndNewlines).first ?? "N")).uppercased()
    }

    private var usefulSummary: String? {
        guard let summary = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty else { return nil }
        let normalizedTitle = normalizedForComparison(item.title)
        let normalizedSummary = normalizedForComparison(summary)
        let titlePrefix = String(normalizedTitle.prefix(36))
        let summaryPrefix = String(normalizedSummary.prefix(36))
        if !titlePrefix.isEmpty && !summaryPrefix.isEmpty,
           normalizedSummary.hasPrefix(titlePrefix) || normalizedTitle.hasPrefix(summaryPrefix) {
            return nil
        }
        return summary
    }

    private func normalizedForComparison(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var metaText: String {
        var parts: [String] = []
        if let source = item.source, !source.isEmpty {
            parts.append(source)
        }
        if let publishedAt = item.publishedAt {
            parts.append(publishedAt.formatted(.relative(presentation: .named)))
        } else if let label = item.publishedLabel, !label.isEmpty {
            parts.append(label)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button {
            guard let rawURL = item.articleURL,
                  let url = URL(string: rawURL) else { return }
            NSWorkspace.shared.open(url)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(sourceInitial)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 25, height: 25)
                    .background(
                        LinearGradient(
                            colors: [Color.blue, Color.purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: Circle()
                    )
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 13.2, weight: .semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)

                    if let summary = usefulSummary {
                        Text(summary)
                            .font(.system(size: 11.6))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }

                    HStack(spacing: 5) {
                        if !metaText.isEmpty {
                            Text(metaText)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if item.articleURL != nil {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(isHovering ? .blue : .secondary)
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.primary.opacity(isHovering ? 0.065 : 0.035),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.blue.opacity(isHovering ? 0.22 : 0.08), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
