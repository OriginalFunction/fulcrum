import SwiftUI
import FulcrumKit

/// Separate buttons sit above a full-card button, so resource links and Start
/// remain independent keyboard/VoiceOver actions without nested buttons.
struct DashboardProjectCard: View {
    let row: WelcomeProjectRow
    let onOpen: () -> Void
    let onStart: () -> Void
    let onRelink: () -> Void
    let onRemove: () -> Void
    let onFocusResource: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: row.isRunning ? "server.rack" : "folder")
                        .foregroundStyle(Theme.textSecondary)
                    Text(row.title).interfaceFont(.headline).lineLimit(1)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 0)
                    if row.isBroken {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.broken)
                            .help(row.brokenReason ?? "")
                            .accessibilityLabel("Tiltfile missing")
                    }
                }
                Text(row.tiltfilePath?.abbreviatedPath ?? "Tiltfile path not yet known")
                    .interfaceFont(.caption).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(row.tiltfilePath ?? "")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if row.tiltfilePath != nil { onOpen() }
            }

            if let summary = row.summary {
                ViewThatFits(in: .horizontal) {
                    counts(summary)
                    VStack(alignment: .leading, spacing: 6) {
                        count(summary.ok, "OK", "checkmark.circle.fill", .ok)
                        otherCounts(summary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(summary.accessibilityLabel)
                .accessibilityAddTraits(.isStaticText)
                .allowsHitTesting(false)

                if !summary.visibleFailingNames.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.visibleFailingNames, id: \.self) { name in
                            Button { onFocusResource(name) } label: {
                                Label(name, systemImage: "exclamationmark.circle.fill")
                                    .lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .disabled(row.tiltfilePath == nil)
                            .foregroundStyle(Theme.color(for: ResourceHealth.error))
                            .help("Open \(name) in \(row.title)")
                            .accessibilityLabel("Open failing resource \(name) in \(row.title)")
                        }
                        if summary.moreFailingCount > 0 {
                            Text("+\(summary.moreFailingCount) more")
                                .interfaceFont(.caption).foregroundStyle(Theme.textSecondary)
                                .allowsHitTesting(false)
                        }
                    }
                    .interfaceFont(.callout)
                }
                Group {
                    if row.startedAt != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(uptimeText(at: context.date))
                        }
                    } else {
                        Text(uptimeText(at: .now))
                    }
                }
                .interfaceFont(.caption).foregroundStyle(Theme.textSecondary)
                .allowsHitTesting(false)
            } else {
                HStack {
                    Label("Stopped", systemImage: "stop.circle")
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    if !row.isBroken {
                        Button("Start", action: onStart)
                            .disabled(!row.canRestart)
                            .help(row.restartUnavailableReason ?? "Start this project")
                    }
                }
                if let lastSeen = row.lastSeen {
                    Text("Last seen \(lastSeen.formatted(date: .abbreviated, time: .shortened))")
                        .interfaceFont(.caption).foregroundStyle(Theme.textSecondary)
                        .allowsHitTesting(false)
                }
                if row.isBroken || row.tiltfilePath == nil {
                    HStack {
                        Button("Relink…", action: onRelink)
                        Button("Remove from Recent", action: onRemove)
                    }
                    .interfaceFont(.caption)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 164, alignment: .topLeading)
        .background {
            Button(action: onOpen) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.surface)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.separator, lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open project \(row.title)")
            .disabled(row.tiltfilePath == nil)
        }
        .opacity(row.isRunning ? 1 : 0.65)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.title)
    }

    private func uptimeText(at date: Date) -> String {
        let uptime = row.startedAt.map { "Up \(Uptime.format(date.timeIntervalSince($0)))" }
            ?? "Uptime unavailable"
        return [uptime, row.port.map { ":\($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    private func counts(_ summary: DashboardSummary) -> some View {
        HStack(spacing: 12) {
            count(summary.ok, "OK", "checkmark.circle.fill", .ok)
            otherCounts(summary)
        }
    }

    @ViewBuilder private func otherCounts(_ summary: DashboardSummary) -> some View {
        if summary.buildingOrPending > 0 {
            count(summary.buildingOrPending, "Building / pending", "hammer.fill", .building)
        }
        if summary.failed > 0 {
            count(summary.failed, "Failed", "xmark.circle.fill", .error)
        }
        if summary.disabled > 0 {
            count(summary.disabled, "Disabled", "pause.circle.fill", .disabled)
        }
    }

    private func count(_ value: Int, _ word: String, _ symbol: String, _ health: ResourceHealth) -> some View {
        Label("\(value) \(word)", systemImage: symbol)
            .interfaceFont(.caption, weight: .medium)
            .foregroundStyle(Theme.color(for: health))
            .fixedSize()
    }
}
