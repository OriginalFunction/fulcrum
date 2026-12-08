import SwiftUI
import AppKit
import FulcrumKit

/// A live overview of running and recent projects. Cards open project windows.
struct WelcomeWindow: View {
    @Bindable var model: WelcomeModel
    let settings: SettingsStore
    let tiltLauncher: TiltLauncher
    /// Opens or focuses a project while keeping the Dashboard available.
    let onOpenProject: (_ tiltfilePath: String, _ displayName: String) -> Void
    let onFocusResource: (_ resourceName: String, _ port: Int) -> Void

    @State private var renameTarget: WelcomeProjectRow?

    var body: some View {
        let cards = model.visibleCards
        VStack(spacing: 0) {
            DashboardOverview(model: model)
            searchField
            if cards.isEmpty {
                emptyState
            } else {
                projectCards(cards)
            }
        }
        .interfaceFont()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Tiltfile…", systemImage: "doc.badge.plus") { newTiltfile() }
                    .help("Create a new Tiltfile")
                Button("Open…", systemImage: "folder") { openPanel() }
                    .help("Open a Tiltfile…")
                Button("Settings…", systemImage: "gearshape") { SettingsWindowOpener.open() }
                    .help("Open Settings…")
            }
        }
        .environment(\.interfaceScale, settings.interfaceTextSize.scale)
        .sheet(item: $renameTarget) { row in
            RenameSheet(
                row: row,
                currentAlias: row.tiltfilePath.flatMap { model.alias(forTiltfilePath: $0) },
                onSave: { newAlias in
                    guard let path = row.tiltfilePath else { return }
                    model.setAlias(newAlias, forTiltfilePath: path)
                }
            )
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.textSecondary)
            TextField("Search projects", text: $model.searchQuery)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(12)
    }

    private func projectCards(_ cards: [DashboardCard]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(cards) { card in
                    DashboardCardContent(card: card, existence: model.tiltfileExistence) { row in
                        DashboardProjectCard(
                            row: row, onOpen: { open(row) }, onStart: { start(row) },
                            onRelink: { relink(row) }, onRemove: { removeFromRecent(row) },
                            onFocusResource: { name in
                                guard let port = row.port else { return }
                                onFocusResource(name, port)
                            }
                        )
                        .contextMenu { contextMenu(for: row) }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text(model.searchQuery.isEmpty ? "No projects yet" : "No projects match “\(model.searchQuery)”")
                .foregroundStyle(Theme.textSecondary)
            if model.searchQuery.isEmpty {
                Text("Use the folder button in the toolbar to open a Tiltfile.")
                    .interfaceFont(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open(_ row: WelcomeProjectRow) {
        guard let path = row.tiltfilePath else { return }
        onOpenProject(path, row.title)
    }

    @ViewBuilder
    private func contextMenu(for row: WelcomeProjectRow) -> some View {
        Button("Start") { start(row) }
            .disabled(!row.canRestart)
            .help(row.restartUnavailableReason ?? "Start this project again")

        Button("Rename…") { renameTarget = row }
            .disabled(row.tiltfilePath == nil)
            .help(row.tiltfilePath == nil ? tiltfileUnknownReason : "")

        Button("Relink…") { relink(row) }
            .disabled(!row.canRelink)
            .help(row.relinkUnavailableReason ?? "Point this project at its Tiltfile's new location")

        Divider()

        Button("Remove from Recent") { removeFromRecent(row) }
            .disabled(!row.canRemoveFromRecent)
            .help(row.removeFromRecentUnavailableReason ?? "Forget this project")
    }

    private var tiltfileUnknownReason: String {
        "This project's Tiltfile path isn't known yet — it resolves shortly after tilt starts."
    }

    /// Reuses `OpenTiltfileCommand.launch(tiltfilePath:using:)` — the same
    /// launch path and `TiltLaunchError` alert `SidebarView.restart(_:)` and
    /// the app menu's ⌘O use — rather than a second call into `TiltLauncher`.
    private func start(_ row: WelcomeProjectRow) {
        guard let path = row.tiltfilePath else { return }
        Task { await OpenTiltfileCommand.launch(tiltfilePath: path, using: tiltLauncher) }
    }

    /// Mirrors `SidebarView.relink(_:)` exactly: same panel, same outcome
    /// handling, same alert on a no-op outcome.
    private func relink(_ row: WelcomeProjectRow) {
        guard let url = OpenTiltfileCommand.presentOpenPanel() else { return }
        let outcome = model.relink(row: row, toTiltfilePath: url.path)
        if let message = outcome.failureMessage {
            presentFailure(title: "Couldn't Relink Project", message: message)
        }
    }

    /// Mirrors `SidebarView.removeFromRecent(_:)`: no confirmation (Recent is
    /// a cache of convenience — see `WelcomeModel.removeFromRecent`), but a
    /// failed removal is reported rather than silently doing nothing.
    private func removeFromRecent(_ row: WelcomeProjectRow) {
        guard model.removeFromRecent(row: row) else {
            presentFailure(
                title: "Couldn't Remove Project",
                message: "“\(row.title)” is no longer in the Recent list."
            )
            return
        }
    }

    /// "Open…" — a Tiltfile not in the list. Reuses the same panel and
    /// launch path as "Start" and the status menu's "Open Tiltfile…", so
    /// this is not a second, differently-filtered file picker.
    private func openPanel() {
        guard let url = OpenTiltfileCommand.presentOpenPanel() else { return }
        Task { await OpenTiltfileCommand.launch(tiltfilePath: url.path, using: tiltLauncher) }
    }

    /// "New Tiltfile…" — choose a directory, scaffold a starter Tiltfile
    /// into it (`NewTiltfileCommand.run(in:)`, which also reveals it in
    /// Finder and hands it to the user's editor), then remember it so the
    /// new project appears in this list right away rather than vanishing
    /// until something else happens to notice it.
    private func newTiltfile() {
        guard let directory = NewTiltfileCommand.presentDirectoryPanel() else { return }
        guard let tiltfilePath = NewTiltfileCommand.run(in: directory) else { return }
        model.newTiltfileCreated(atTiltfilePath: tiltfilePath)
    }
}

/// A separate observation scope: summary changes invalidate this header rather
/// than the parent list. It reads cached counts, never derives project rows.
private struct DashboardOverview: View {
    let model: WelcomeModel

    var body: some View {
        let counts = model.overview
        Text("\(counts.running) running · \(counts.failed) failing resource\(counts.failed == 1 ? "" : "s")")
            .interfaceFont(.title3, weight: .semibold)
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
    }
}

/// The store's cached summary, uptime and file existence are read here, inside
/// one card's observation scope, rather than while the parent builds its grid.
private struct DashboardCardContent<Content: View>: View {
    let card: DashboardCard
    let existence: TiltfileExistenceCache
    @ViewBuilder let content: (WelcomeProjectRow) -> Content

    var body: some View {
        content(card.row(fileExists: existence.exists(atPath:)))
    }
}

/// A small sheet prefilled with the project's current name — submitting an
/// empty (or all-whitespace) name clears the alias rather than setting a
/// blank one. Mirrors `SidebarView`'s private `RenameSheet` exactly; kept as
/// a second, small type (rather than sharing one) because `SidebarView`'s is
/// `private` to that file and keyed on `SidebarItem`, not `WelcomeProjectRow`
/// — `SidebarView` and its whole model are retired in Task 16.
private struct RenameSheet: View {
    let row: WelcomeProjectRow
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(row: WelcomeProjectRow, currentAlias: String?, onSave: @escaping (String?) -> Void) {
        self.row = row
        self.onSave = onSave
        _text = State(initialValue: currentAlias ?? row.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Project")
                .interfaceFont(.headline)
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(trimmed.isEmpty ? nil : trimmed)
        dismiss()
    }
}
