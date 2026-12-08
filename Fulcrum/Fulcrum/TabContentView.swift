import SwiftUI
import FulcrumKit

/// The project window's tab content: the ACTIVE tab's own `LogPaneModel`
/// (`LogRouter.pane(for:)`), rendered through the existing `LogPaneView` —
/// the same view the shared dashboard's `DashboardWindow` used (deleted in
/// Task 16), decoupled from `DashboardModel` back in Task 14 (the other half
/// of that change, in `LogPaneView.swift`/`LogFilterBarView.swift`
/// themselves) — which is exactly what let this view keep using it once
/// `DashboardModel` itself was retired.
///
/// Owns no streaming or backfill logic itself, and never drives
/// `LogRouter`'s tick — `ProjectWindowController` already does both (it owns
/// the one `tilt logs --follow` child and the `LogStreaming` seam a backfill
/// fetch needs, and it is a class with a lifetime a backfill `Task` can be
/// cancelled against, neither of which a transient SwiftUI `View` struct
/// has). See `ProjectWindowController.reconcileTabBuffers()` for where a
/// newly opened tab's buffer actually gets opened and backfilled, and a
/// closed tab's buffer actually gets discarded. This view only ever READS
/// `router.pane(for:)` — by the time it renders a subject, that subject's
/// buffer already exists (`LogRouter.pane(for:)` creates on first access
/// regardless), so there is nothing here that could race the controller's
/// own wiring into showing a missing pane.
struct TabContentView: View {
    @Bindable var model: ProjectModel
    let router: LogRouter
    let settings: SettingsStore

    /// The active tab itself, not just its `scope` — needed for
    /// `isAvailable`, which `model.selection` alone does not carry, and to
    /// tell "no active tab" (the strip is empty — `nil`) from "an active tab
    /// whose scope happens to be whole-instance".
    private var activeTab: LogTab? {
        model.tabs.tabs.first { $0.id == model.tabs.activeID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let activeTab {
                if !activeTab.isAvailable {
                    unavailableBanner(for: activeTab.scope)
                }
                LogPaneView(
                    pane: router.pane(for: activeTab.scope),
                    settings: settings,
                    healthByName: model.resourceHealthByName,
                    // The dashboard-only "scoped to one resource" chip has no
                    // meaning here: a resource tab is already scoped to its own
                    // resource by construction (`LogRouter.ingest(_:)` routes by
                    // scope), not by `LogPaneModel.filter.resource` — see
                    // `LogPaneView.selectedResourceName`'s own doc comment.
                    selectedResourceName: nil,
                    clearSelectedResource: {}
                )
            } else {
                emptyStripView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "The resource is gone" — not an empty pane, which would read as "this
    /// service is silent", the exact plausible-wrong-answer failure per-tab
    /// buffers exist to prevent (see `LogRouter`'s own doc comment). The
    /// buffer itself is untouched underneath this banner: `TabSet.reconcile(availableResources:)`
    /// never closes an unavailable tab (`LogRouter.closeBuffer(for:)`'s doc
    /// comment — only an ACTUAL close does that), so whatever this resource
    /// logged on its way out is still right there, still rendering, just
    /// with this banner stating why nothing new is arriving.
    private func unavailableBanner(for scope: LogScope) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
            Text("\(TabStripView.title(for: scope)) is no longer part of this project. Showing its retained logs.")
        }
        .interfaceFont(.caption2)
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }

    /// What the centre zone shows once every pane has been closed
    /// (`TabSet.closeAll()`, or closing the last tab one at a time) — every
    /// tab is closable now, All Logs included, so this is a real, reachable
    /// state, not a theoretical one. Points at the way back explicitly:
    /// the tree's root row (`ResourceTreeView`'s `RootRow`, wired to
    /// `ProjectModel.selectAllLogs()`) opens a fresh whole-instance pane.
    /// Mirrors `ResourceTreeView.emptyStateView`'s layout — a title over a
    /// detail line, centred — so every empty pane in this window reads as
    /// one convention.
    private var emptyStripView: some View {
        VStack(spacing: 6) {
            Text("No panes open")
                .interfaceFont()
                .foregroundStyle(Theme.textSecondary)
            Text("Select the project in the tree to open All Logs.")
                .interfaceFont(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
    }
}
