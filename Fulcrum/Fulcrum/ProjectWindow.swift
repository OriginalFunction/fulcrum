import SwiftUI
import FulcrumKit

/// The three-zone layout for one project window: a resource tree on the
/// left, a tab strip and its content in the centre, and an optional
/// inspector on the right — each zone reading `model`, a `ProjectModel`
/// constructed for THIS window alone (`ProjectWindowController.init`), so
/// two open project windows never share a filter or a collapse set.
///
/// The left and centre-strip zones are real: `ResourceTreeView` (Task 12) and
/// `TabStripView` (Task 13), each built in its own file. Tab content is real
/// too as of Task 14 (`TabContentView`, its own file). The inspector is real
/// as of Task 15: `InspectorView`, its own file, replacing this file's
/// former placeholder.
struct ProjectWindow: View {
    @Bindable var model: ProjectModel
    /// The project's one `LogRouter` — owned and started by
    /// `ProjectWindowController`, handed down here so `TabContentView` can
    /// read `router.pane(for:)`. Never constructed here: a second router
    /// would carry no project identity of its own and would silently split
    /// the one `tilt logs --follow` stream `ProjectWindowController` feeds
    /// into it — see `LogRouter`'s own doc comment.
    let logRouter: LogRouter
    let settings: SettingsStore
    /// `InspectorView`'s three action dependencies — the SAME
    /// `ProjectStore`/`ResourceActionCoordinator`/`InstanceActionCoordinator`/
    /// `TiltLauncher` instances the rest of the app already shares (see
    /// `AppDelegate`), never constructed fresh for this window. Held here,
    /// not just handed straight to `InspectorView` at its one call site,
    /// because `actionCoordinator` and `instanceActionCoordinator` also back
    /// this view's own `.alert`s below.
    let store: ProjectStore
    let actionCoordinator: ResourceActionCoordinator
    let instanceActionCoordinator: InstanceActionCoordinator
    let tiltLauncher: TiltLauncher
    @Bindable var layout: ProjectWindowLayout
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    init(
        model: ProjectModel,
        logRouter: LogRouter,
        settings: SettingsStore,
        store: ProjectStore,
        actionCoordinator: ResourceActionCoordinator,
        instanceActionCoordinator: InstanceActionCoordinator,
        tiltLauncher: TiltLauncher,
        layout: ProjectWindowLayout
    ) {
        self.model = model
        self.logRouter = logRouter
        self.settings = settings
        self.store = store
        self.actionCoordinator = actionCoordinator
        self.instanceActionCoordinator = instanceActionCoordinator
        self.tiltLauncher = tiltLauncher
        self.layout = layout
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ResourceTreeView(model: model)
                .navigationSplitViewColumnWidth(
                    min: ProjectWindowLayout.minimumColumnWidth,
                    ideal: layout.initialSidebarWidth,
                    max: ProjectWindowLayout.maximumSidebarWidth
                )
                .background {
                    GeometryReader { geometry in
                        Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in
                            layout.recordSidebarWidth(width, isVisible: columnVisibility != .detailOnly)
                        }
                    }
                }
        } detail: {
            VStack(spacing: 0) {
                TabStripView(model: model)
                TabContentView(model: model, router: logRouter, settings: settings)
                statusStrip
            }
            // minWidth is already 0 so the collapsed inspector split can
            // settle its width. The log pane's ideal height depends on that
            // width, and the default minimum is the ideal, so each pass
            // dirties layout again (AppKit's 300-iteration warning on macOS
            // 27 while the inspector is hidden). A zero minimum lets the
            // window's height win in that state. With the inspector open the
            // ideal minimum is what lets the split settle, so it stays.
            .frame(
                minWidth: 0,
                maxWidth: .infinity,
                minHeight: layout.isInspectorVisible ? nil : 0,
                maxHeight: .infinity
            )
            .inspector(isPresented: $layout.isInspectorVisible) {
                InspectorView(
                    model: model,
                    store: store,
                    actionCoordinator: actionCoordinator,
                    instanceActionCoordinator: instanceActionCoordinator,
                    tiltLauncher: tiltLauncher
                )
                .inspectorColumnWidth(
                    min: ProjectWindowLayout.minimumColumnWidth,
                    ideal: layout.initialInspectorWidth,
                    max: ProjectWindowLayout.maximumInspectorWidth
                )
                .background {
                    GeometryReader { geometry in
                        Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in
                            layout.recordInspectorWidth(width, isVisible: layout.isInspectorVisible)
                        }
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            // NavigationSplitView supplies the native sidebar toggle;
            // the principal area is free to display the window title.
            ToolbarItem(placement: .primaryAction) {
                Button("Inspector", systemImage: "sidebar.right") {
                    layout.setInspectorVisible(!layout.isInspectorVisible)
                }
                .help(layout.isInspectorVisible ? "Hide Inspector" : "Show Inspector")
                .accessibilityValue(layout.isInspectorVisible ? "Shown" : "Hidden")
                .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .environment(\.interfaceScale, settings.interfaceTextSize.scale)
        // Each coordinator's `lastFailure` is bound to exactly ONE `.alert`,
        // here at the window level — the ancestor common to every view in
        // this window that can drive it (`InspectorView` for both; see that
        // file's own doc comment). The shared dashboard this replaced
        // (`DashboardWindow.swift`, deleted in Task 16) bound two `.alert`s
        // to the same `lastFailure` at once, and its doc comment recorded
        // what that did: one presentation's dismissal cleared the state out
        // from under the other. Two separate `.alert` modifiers here, one
        // per coordinator, is not that mistake repeated — each is keyed on a
        // DIFFERENT coordinator's `lastFailure`, so the two can never race
        // each other the way two bindings to the SAME property did.
        .alert(
            "Action Failed",
            isPresented: Binding(
                get: { actionCoordinator.lastFailure != nil },
                set: { isPresented in if !isPresented { actionCoordinator.clearFailure() } }
            )
        ) {
            Button("OK", role: .cancel) { actionCoordinator.clearFailure() }
        } message: {
            Text(actionCoordinator.lastFailure?.message ?? "")
        }
        .alert(
            "Action Failed",
            isPresented: Binding(
                get: { instanceActionCoordinator.lastFailure != nil },
                set: { isPresented in if !isPresented { instanceActionCoordinator.clearFailure() } }
            )
        ) {
            Button("OK", role: .cancel) { instanceActionCoordinator.clearFailure() }
        } message: {
            Text(instanceActionCoordinator.lastFailure?.message ?? "")
        }
    }

    /// This window's own rollup, along the bottom — the per-project
    /// replacement for the shared dashboard's `StatusStripView` (deleted in
    /// Task 16 once its only consumer, `DashboardWindow`, went with it).
    /// Ports that file's chip-plus-`GroupCounts` rendering rather than
    /// leaving this task's own placeholder text in place — see Task 16's
    /// report for why porting the richer rendering, not the dashboard-wide
    /// DATA it read, was the right half to keep: `StatusStripView` mixed an
    /// aggregate across every open instance (meaningless for a window that
    /// only ever shows one project) with the selected instance's own rollup
    /// (meaningful here, unchanged in shape). `model.worstHealth` and
    /// `model.summary` are that second half, scoped to this window's one
    /// project instead of "whichever instance the dashboard had selected".
    private var statusStrip: some View {
        HStack(spacing: 8) {
            StatusChip(health: model.worstHealth, label: model.statusStripLabel, size: 8)
            Text("RESOURCES")
                .interfaceFont(.caption2, weight: .semibold)
            GroupCounts(summary: model.summary)
            Spacer()
        }
        .interfaceFont(.caption)
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.chrome)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }
}

/// A rollup's counts, `×2 ⚙2 ✓45/49` — tilt's own header shape. Error and
/// pending chips only appear when their count is non-zero (an all-healthy
/// group of 1, the common case among the four singleton groups, should not
/// show `×0 ⚙0`); the healthy/total chip always shows.
///
/// Formerly `ResourceTableView.GroupCounts`, shared with the shared
/// dashboard's `StatusStripView` for its own selected-instance rollup —
/// relocated here in Task 16 when `ResourceTableView` was deleted, since
/// this window's own status strip (above) is now its only caller.
struct GroupCounts: View {
    let summary: ResourceSummary

    var body: some View {
        HStack(spacing: 8) {
            if summary.error > 0 {
                chip(.error, count: "\(summary.error)", label: "\(summary.error) error\(summary.error == 1 ? "" : "s")")
            }
            if summary.pending > 0 {
                chip(.pending, count: "\(summary.pending)", label: "\(summary.pending) pending")
            }
            // Only shown when non-zero, same rule as error/pending — an
            // all-enabled group should not carry a permanent "0 disabled".
            // Disabled resources are excluded from `healthy`/`total` here
            // entirely (see `ResourceSummary`'s doc comment), so this chip is
            // the only place their count appears at all.
            if summary.disabled > 0 {
                chip(.disabled, count: "\(summary.disabled)", label: "\(summary.disabled) disabled")
            }
            chip(.ok, count: "\(summary.healthy)/\(summary.total)",
                 label: "\(summary.healthy) of \(summary.total) healthy")
        }
        .interfaceFont(.caption2)
        .monospacedDigit()
    }

    private func chip(_ health: ResourceHealth, count: String, label: String) -> some View {
        HStack(spacing: 3) {
            StatusChip(health: health, label: label, size: 7)
            Text(count)
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

/// Measurements are persistence-only: Observation ignores them, and no view
/// reads them to size a toolbar or split column. Restore ideals never change.
@MainActor
@Observable
final class ProjectWindowLayout {
    let initialSidebarWidth: CGFloat
    let initialInspectorWidth: CGFloat
    var isInspectorVisible: Bool
    /// Runs before `isInspectorVisible` changes so the window can grow to
    /// the shown floor first. A layout pass at the hidden floor, with the
    /// inspector already presented, is the constraint crash.
    @ObservationIgnored var onInspectorVisibilityChange: ((Bool) -> Void)?
    /// Last width that has been still for `settledWidthDelay`, or the value
    /// loaded from the saved layout. A drag that is still inside the delay
    /// lives in `pendingSidebarWidth` until the delay elapses or a close
    /// reads `sidebarWidth`.
    @ObservationIgnored private var storedSidebarWidth: CGFloat
    @ObservationIgnored private var storedInspectorWidth: CGFloat
    @ObservationIgnored private var pendingSidebarWidth: CGFloat?
    @ObservationIgnored private var pendingInspectorWidth: CGFloat?
    /// One in-flight settle per panel. A newer sample cancels the previous
    /// task, so a width is stored only when samples have stopped. The tasks
    /// are not observed and they write only the ignored stored widths.
    @ObservationIgnored private var sidebarWidthCommit: Task<Void, Never>?
    @ObservationIgnored private var inspectorWidthCommit: Task<Void, Never>?

    /// Long enough to outlive a couple of dropped animation frames, short
    /// enough that a divider left alone is saved promptly. Collapse frames
    /// keep arriving inside this window, so a mid-animation width is
    /// superseded rather than stored. Not derived from a view size.
    private static let settledWidthDelay: Duration = .milliseconds(200)

    /// The width `ProjectWindowController.savePersistedLayout` reads. That
    /// method runs from `windowWillClose` and `prepareForTermination`, and
    /// it is the only reader, so the read is the close and quit flush: a
    /// divider dragged just before closing is committed instead of being
    /// dropped when the debounce task is cancelled with the window.
    var sidebarWidth: CGFloat {
        flushPendingWidths()
        return storedSidebarWidth
    }

    /// See `sidebarWidth`. The same close and quit read flushes this too.
    var inspectorWidth: CGFloat {
        flushPendingWidths()
        return storedInspectorWidth
    }

    /// Both columns share this minimum. The detail column holds whatever
    /// width the sidebar currently has, so the shown window floor is twice
    /// the sidebar maximum plus the inspector maximum — see
    /// `ProjectWindowMetrics`. 260 and 340 keep that sum at 860. Wider
    /// published maximums (320 and 400) would hold 1040.
    nonisolated static let minimumColumnWidth: CGFloat = 180
    nonisolated static let maximumSidebarWidth: CGFloat = 260
    nonisolated static let maximumInspectorWidth: CGFloat = 340

    static func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        width.isFinite ? min(max(width, minimumColumnWidth), maximumSidebarWidth) : 220
    }

    static func clampedInspectorWidth(_ width: CGFloat) -> CGFloat {
        width.isFinite ? min(max(width, minimumColumnWidth), maximumInspectorWidth) : 220
    }

    init(_ saved: ProjectLayout) {
        initialSidebarWidth = Self.clampedSidebarWidth(saved.sidebarWidth)
        initialInspectorWidth = Self.clampedInspectorWidth(saved.inspectorWidth)
        storedSidebarWidth = initialSidebarWidth
        storedInspectorWidth = initialInspectorWidth
        isInspectorVisible = saved.isInspectorVisible
    }

    /// The one way the inspector is shown or hidden. The callback sees the
    /// new value before the property changes.
    func setInspectorVisible(_ visible: Bool) {
        onInspectorVisibilityChange?(visible)
        isInspectorVisible = visible
    }

    func recordSidebarWidth(_ width: CGFloat, isVisible: Bool) {
        // Sub-minimum frames belong to collapse animations, not user widths.
        // Clearing the pending sample here drops a width that was still
        // >= 180 when the column started collapsing, so closing mid-collapse
        // keeps the last settled width rather than the in-between frame.
        sidebarWidthCommit?.cancel()
        sidebarWidthCommit = nil
        guard isVisible, width.isFinite, width >= Self.minimumColumnWidth else {
            pendingSidebarWidth = nil
            return
        }
        let settled = Self.clampedSidebarWidth(width)
        pendingSidebarWidth = settled
        sidebarWidthCommit = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.settledWidthDelay)
            guard !Task.isCancelled, let self else { return }
            self.storedSidebarWidth = settled
            self.pendingSidebarWidth = nil
            self.sidebarWidthCommit = nil
        }
    }

    func recordInspectorWidth(_ width: CGFloat, isVisible: Bool) {
        inspectorWidthCommit?.cancel()
        inspectorWidthCommit = nil
        guard isVisible, width.isFinite, width >= Self.minimumColumnWidth else {
            pendingInspectorWidth = nil
            return
        }
        let settled = Self.clampedInspectorWidth(width)
        pendingInspectorWidth = settled
        inspectorWidthCommit = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.settledWidthDelay)
            guard !Task.isCancelled, let self else { return }
            self.storedInspectorWidth = settled
            self.pendingInspectorWidth = nil
            self.inspectorWidthCommit = nil
        }
    }

    /// Writes any sample still waiting on the debounce into the stored
    /// widths. Safe to call more than once. Does not read a view size and
    /// does not change the restore ideals.
    private func flushPendingWidths() {
        if let pending = pendingSidebarWidth {
            sidebarWidthCommit?.cancel()
            sidebarWidthCommit = nil
            pendingSidebarWidth = nil
            storedSidebarWidth = pending
        }
        if let pending = pendingInspectorWidth {
            inspectorWidthCommit?.cancel()
            inspectorWidthCommit = nil
            pendingInspectorWidth = nil
            storedInspectorWidth = pending
        }
    }
}
