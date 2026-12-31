import SwiftUI
import CoreDomain

struct LiveResponseComponentView: View {
    let component: LiveResponseComponent

    var body: some View {
        switch component.kind {
        case .clockCard:
            LiveClockCard(component: component)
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
