import AppKit
import SwiftUI
import FulcrumKit

/// The project window's right zone (`ProjectWindow`'s `inspector` slot):
/// describes whatever `model.selection` currently is. Replaces the Task 9
/// placeholder.
///
/// Subject is `model.selection` — ALWAYS. This view holds no selection of
/// its own, not even transiently: `ProjectModel.selection`'s own doc comment
/// records that a throwaway spike of this shell once let the tree, the tab
/// strip, and a hypothetical third selection disagree about which resource
/// was "current". Reading `model.selection` directly, on every render, is
/// what makes that divergence structurally impossible here — there is
/// nothing else in this view that could name a different resource.
///
/// Four shapes, matching `LogScope`:
/// - a single-resource scope: identity, kind, uptime, last build result,
///   endpoints as clickable links, and the trigger/enable-disable controls
///   that live on `ResourceTableView`'s row today (`ResourceInspector`,
///   below). Task 16 deletes that table; this is where those controls live
///   afterwards.
/// - whole-instance (`scope.isWholeInstance`): the project itself —
///   attachment state, instance port, resource count, and Start/Stop
///   (`ProjectInspector`, below).
/// - a multi-resource scope: a minimal rollup (`multiResourceSelection`,
///   below) — nothing wires a multi-resource scope into this view's call
///   sites yet (that's Tasks 6/7's "Open Log Pane for N Resources"), so this
///   is a placeholder, not a designed surface.
/// - `nil`: the tab strip is empty — every tab is closable now, so this is
///   reachable (`noSelection`, below), unlike before this task.
///
/// Every mutating action routes through the app's one
/// `ResourceActionCoordinator` and one `InstanceActionCoordinator` — the
/// same instances `ResourceTableView`/`InstanceToolbarView` drive for the
/// old dashboard — never a fresh coordinator constructed here. That is what
/// keeps "is an action already running against this resource/instance"
/// correct across both windows at once, and it is why `store`,
/// `actionCoordinator`, `instanceActionCoordinator`, and `tiltLauncher` all
/// arrive as plain `let` dependencies rather than being looked up somewhere
/// new.
///
/// No `.alert` lives in this file or in either subview below.
/// `ResourceActionCoordinator.lastFailure` and
/// `InstanceActionCoordinator.lastFailure` are each bound to exactly one
/// `.alert`, at `ProjectWindow` — the one ancestor common to this view and
/// (for the instance coordinator) any future surface that drives the same
/// coordinator. `DashboardWindow.swift`'s doc comment records what
/// happened the one time this shell bound the same `lastFailure` to two
/// `.alert`s at once: one presentation's dismissal cleared the state out
/// from under the other, which is not a bug this file may reintroduce.
struct InspectorView: View {
    @Bindable var model: ProjectModel
    let store: ProjectStore
    let actionCoordinator: ResourceActionCoordinator
    let instanceActionCoordinator: InstanceActionCoordinator
    let tiltLauncher: TiltLauncher

    var body: some View {
        ScrollView {
            content
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .controlSize(.small)
        .interfaceFont()
    }

    @ViewBuilder
    private var content: some View {
        if let selection = model.selection {
            if selection.isWholeInstance {
                ProjectInspector(
                    displayName: displayName,
                    tiltfilePath: model.project.tiltfilePath,
                    attachment: store.attachment(of: model.project.id),
                    connection: store.store(for: model.project.id)?.connection,
                    instance: instance,
                    resourceCount: model.visibleResources.count,
                    instanceActionCoordinator: instanceActionCoordinator,
                    tiltLauncher: tiltLauncher
                )
            } else if selection.resourceNames.count == 1, let name = selection.resourceNames.first {
                // `model.visibleResources`, not some cached copy: this is the
                // exact same source `ResourceTreeView`'s rows and
                // `TabContentView`'s health-by-name map read, so the inspector
                // cannot show a resource's stale health or build result after
                // the tree has already moved on. A name with no match here is
                // real — the resource left the project while its tab (and the
                // tree's now-vanished row) stayed open, same as
                // `TabContentView.unavailableBanner(for:)` — and is shown as
                // such rather than silently rendering nothing.
                if let resource = model.visibleResources.first(where: { $0.name == name }) {
                    ResourceInspector(resource: resource, instance: instance, actionCoordinator: actionCoordinator)
                } else {
                    unavailableResource(name)
                }
            } else {
                // A genuinely multi-resource scope, reachable through
                // `TabSet.openNewPane(_:)` but not through any call site
                // this task wires into the UI (that's Tasks 6/7's "Open Log
                // Pane for N Resources"). What the inspector shows for one —
                // a rollup across the named resources, presumably — is a
                // design decision that belongs with that feature, not a
                // half-built guess here.
                multiResourceSelection(selection)
            }
        } else {
            // The tab strip is empty (`TabSet.closeAll()`, or the last tab
            // closed one at a time) — nothing is selected because nothing is
            // open. Mirrors `TabContentView.emptyStripView`'s wording so the
            // inspector and the centre zone agree on the way back.
            noSelection
        }
    }

    /// `ProjectStore.store(for:)` can name a dying instance for exactly one
    /// poll cycle — see that method's own doc comment (via
    /// `ProjectStore.sync`) for why, and `ProjectWindowController.refreshLogStream()`
    /// for the established way to tolerate it: never treat this as proof of
    /// liveness, only as "the best answer available this render", the same
    /// tolerance `ResourceTableView`'s `ResourceRow.instance` already
    /// carries for the old dashboard's identical row actions.
    private var instance: TiltInstance? { store.store(for: model.project.id)?.instance }

    /// Mirrors `ProjectWindowController.observeProjectTitle()` exactly — the
    /// resolved name from `ProjectStore.projects` when available, else the
    /// `let` fallback captured at window construction — so the inspector's
    /// header and the window's title bar can never show two different names
    /// for the same project.
    private var displayName: String {
        store.projects.first(where: { $0.id == model.project.id })?.displayName ?? model.project.displayName
    }

    private func unavailableResource(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .interfaceFont(.headline)
                .foregroundStyle(Theme.textSecondary)
            Text("This resource is no longer part of the project.")
                .interfaceFont(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func multiResourceSelection(_ scope: LogScope) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(TabStripView.title(for: scope))
                .interfaceFont(.headline)
                .foregroundStyle(Theme.textSecondary)
            Text("\(scope.resourceNames.count) resources.")
                .interfaceFont(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var noSelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No panes open")
                .interfaceFont(.headline)
                .foregroundStyle(Theme.textSecondary)
            Text("Select the project in the tree to open All Logs.")
                .interfaceFont(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

/// The single-resource half of the inspector: identity, kind, uptime, last
/// build, endpoints, and the same trigger/enable-disable actions
/// `ResourceTableView.ResourceRow` fires today — same coordinator, same
/// in-flight/disabled-reason reasoning, just laid out as a detail panel
/// instead of a table row.
private struct ResourceInspector: View {
    let resource: Resource
    let instance: TiltInstance?
    let actionCoordinator: ResourceActionCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            InspectorRow(label: "Status", value: resource.statusLabel)
            InspectorRow(label: "Kind", value: resource.kind.displayName)
            uptimeRow
            InspectorRow(label: "Last Build", value: resource.lastBuildText)

            if !resource.waitingOn.isEmpty {
                waitingSection
            }
            if let buildError = resource.buildError, !buildError.isEmpty {
                buildErrorSection(buildError)
            }
            if !resource.endpoints.isEmpty {
                endpointsSection
            }

            Divider()
            controls
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            StatusChip(health: resource.health, label: resource.statusLabel, size: 10)
                .padding(.top, 4)
            Text(resource.name)
                .interfaceFont(.headline)
                .foregroundStyle(resource.isDisabled ? Theme.textSecondary : Theme.textPrimary)
                .textSelection(.enabled)
        }
    }

    /// `Uptime.format(now - readySince)`, computed in a view body, does not
    /// tick on its own — it only re-runs when something else invalidates
    /// this view, which for a selected-but-otherwise-idle resource can be
    /// arbitrarily long. That is the exact "a value that silently stops
    /// updating" failure this project keeps re-finding, so this reuses
    /// `ResourceTableView.UptimeCell`'s fix: a `TimelineView` scoped to just
    /// this row, ticking once a second on its own schedule, independent of
    /// whatever else does or doesn't cause `ResourceInspector.body` to
    /// re-evaluate.
    @ViewBuilder
    private var uptimeRow: some View {
        if let readySince = resource.readySince {
            TimelineView(.periodic(from: readySince, by: 1)) { context in
                InspectorRow(label: "Uptime", value: Uptime.format(context.date.timeIntervalSince(readySince)))
            }
        } else {
            InspectorRow(label: "Uptime", value: "—")
        }
    }

    /// Matches `ResourceTableView.ResourceRow`'s "Waiting on …" line —
    /// tilt's own explanation for why a blocked resource looks merely idle
    /// rather than broken.
    private var waitingSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Waiting on \(resource.waitingOn.joined(separator: ", "))")
                .interfaceFont(.caption)
                .foregroundStyle(Theme.textPrimary)
            if let reason = resource.waitingReason {
                Text(reason)
                    .interfaceFont(.caption2)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func buildErrorSection(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Build Error")
                .interfaceFont(.caption2, weight: .semibold)
                .foregroundStyle(Theme.textSecondary)
            Text(message)
                .interfaceFont(.caption, design: .monospaced)
                .foregroundStyle(Theme.color(for: ResourceHealth.error))
                .textSelection(.enabled)
        }
    }

    /// `Link`, not a `Button` that shells out to `NSWorkspace` (the context
    /// menu's "Open …" items in `ResourceTableView.ResourceRow` do that) —
    /// the brief calls for endpoints that render as clickable links, and
    /// `Link` is that affordance natively: underlined accent text that opens
    /// `destination` in the default browser with no extra wiring.
    private var endpointsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Endpoints")
                .interfaceFont(.caption2, weight: .semibold)
                .foregroundStyle(Theme.textSecondary)
            ForEach(resource.endpoints, id: \.self) { url in
                Link(url.absoluteString, destination: url)
                    .interfaceFont(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { trigger() } label: { Text("Trigger").interfaceFont(size: 11) }
                .disabled(!canAct || actionCoordinator.isInFlight(resource.name))
                .help(disabledReason ?? "Trigger \(resource.name)")
            Button { setEnabled() } label: { Text(resource.isDisabled ? "Enable" : "Disable").interfaceFont(size: 11) }
                .disabled(!canAct || actionCoordinator.isInFlight(resource.name))
                .help(disabledReason ?? (resource.isDisabled ? "Enable \(resource.name)" : "Disable \(resource.name)"))
        }
    }

    /// Same two-part gate `ResourceTableView.ResourceRow.canAct` uses: tilt
    /// must have been located, AND this render must have an instance to
    /// target. `instance` can momentarily be the stale one `ProjectStore`
    /// warns about — see `InspectorView.instance`'s doc comment — which this
    /// tolerates rather than tries to detect: a trigger against a dying
    /// instance fails through `TiltActions`' own error path and surfaces via
    /// `lastFailure`, same as any other transient tilt failure.
    private var canAct: Bool { actionCoordinator.isAvailable && instance != nil }

    private var disabledReason: String? {
        guard actionCoordinator.isAvailable else { return ResourceActionCoordinator.unavailableReason }
        guard instance != nil else { return "This project is no longer running." }
        if actionCoordinator.isInFlight(resource.name) { return "\(resource.name) is already running an action." }
        return nil
    }

    private func trigger() {
        guard let instance else { return }
        Task { await actionCoordinator.trigger(resource.name, on: instance) }
    }

    private func setEnabled() {
        guard let instance else { return }
        Task { await actionCoordinator.setEnabled(resource.isDisabled, resource: resource.name, on: instance) }
    }
}

/// The whole-instance half of the inspector: the project itself, rather than
/// any one resource — attachment state, instance port, resource count, and
/// Reload Tiltfile / Enable All / Disable All / Start / Stop.
///
/// The first three were `InstanceToolbarView`'s icon row on the shared
/// dashboard until Task 16 deleted that file — its ONLY surface for
/// `InstanceActionCoordinator.reloadTiltfile`/`enableAll`/`disableAll`, all
/// three of which still exist and still work. Relocated here, alongside
/// Start/Stop, rather than left unreachable: a feature disappearing because
/// its last UI went with an unrelated deletion is not a decision anyone
/// made. Same coordinator, same in-flight/disabled-reason reasoning,
/// `InstanceToolbarView.instanceActionTooltip(_:)` copied over verbatim as
/// `instanceActionReason`.
///
/// ## Stop is the destructive control this task's safety block is about
///
/// `confirmAndStop()` below calls `InstanceActionCoordinator.down(tiltfilePath:)`,
/// which runs `tilt down` — it deletes every resource the Tiltfile defines,
/// Kubernetes objects included, and does not stop a running `tilt up`. It is
/// gated behind `presentConfirmation(.tiltDown(projectName:))` (the same
/// confirmation, same copy, `confirmAndDisableAll()` below and the shared
/// dashboard's sidebar context menu both used) so this is never one
/// accidental click. This method — and therefore this button — was verified
/// by reading `InstanceActionCoordinator.down(_:)` and its `TiltActions`
/// call, NOT by clicking it against the developer's real 49-resource
/// instance on port 10350; see the task report for where (10360 only) this
/// was, or was not, actually exercised.
private struct ProjectInspector: View {
    let displayName: String
    let tiltfilePath: String
    let attachment: Attachment
    /// `nil` when `attachment` is `.detached` — there is no `InstanceStore`
    /// to read a connection state from. Kept separate from `attachment`
    /// itself (rather than folded into a single enum) because the two are
    /// resolved from two different reads of `ProjectStore` a render apart —
    /// see `InspectorView.content`'s call site — and forcing them into one
    /// value would imply an atomicity between them that does not exist.
    let connection: ConnectionState?
    let instance: TiltInstance?
    let resourceCount: Int
    let instanceActionCoordinator: InstanceActionCoordinator
    let tiltLauncher: TiltLauncher

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(displayName)
                .interfaceFont(.headline)
                .textSelection(.enabled)

            tiltfilePathRow

            InspectorRow(label: "Status", value: statusText)
            if let instance {
                InspectorRow(label: "Port", value: "\(instance.webPort)")
            }
            InspectorRow(label: "Resources", value: "\(resourceCount)")

            Divider()
            controls
        }
    }

    /// Truncated in the middle, matching `InstanceToolbarView.tiltfilePathLine`'s
    /// own reasoning: the directory and the filename are both informative
    /// ends of a long path, and tail truncation would hide the filename.
    private var tiltfilePathRow: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Tiltfile")
                .interfaceFont(.caption2, weight: .semibold)
                .foregroundStyle(Theme.textSecondary)
            Text(tiltfilePath.abbreviatedPath)
                .interfaceFont(.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(tiltfilePath)
        }
    }

    private var isAttached: Bool {
        if case .attached = attachment { return true }
        return false
    }

    /// Attachment alone only answers "is *something* attached" — this also
    /// folds in `InstanceStore.connection` (when there is one) so a watch
    /// that has dropped reads as "Degraded", not silently as plain
    /// "Attached", the same distinction `ConnectionState`'s own doc comment
    /// says must never be confused with a tilt-side problem.
    private var statusText: String {
        guard isAttached else { return "Not Running" }
        switch connection {
        case .live, nil: return "Attached"
        case .connecting: return "Connecting…"
        case .degraded: return "Degraded — data may be stale"
        case .gone: return "Gone"
        }
    }

    @ViewBuilder
    private var controls: some View {
        if isAttached {
            VStack(alignment: .leading, spacing: 8) {
                // The native inspector can narrow to 180pt. Keep labels
                // intact and stack each pair when two buttons no longer fit.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { reloadAndEnableControls }
                    VStack(alignment: .leading, spacing: 8) { reloadAndEnableControls }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { disableAndStopControls }
                    VStack(alignment: .leading, spacing: 8) { disableAndStopControls }
                }
            }
        } else {
            Button { start() } label: { Text("Start").interfaceFont(size: 11) }
        }
    }

    @ViewBuilder
    private var reloadAndEnableControls: some View {
        Button { reloadTiltfile() } label: { Text("Reload Tiltfile").interfaceFont(size: 11) }
            .disabled(!canActOnInstance)
            .help(instanceActionReason("Reload Tiltfile"))
            .fixedSize()
        Button { enableAll() } label: { Text("Enable All").interfaceFont(size: 11) }
            .disabled(!canActOnInstance)
            .help(instanceActionReason("Enable all resources"))
            .fixedSize()
    }

    @ViewBuilder
    private var disableAndStopControls: some View {
        Button { confirmAndDisableAll() } label: { Text("Disable All").interfaceFont(size: 11) }
            .disabled(!canActOnInstance)
            .help(instanceActionReason("Disable all resources"))
            .fixedSize()
        Button(role: .destructive) { confirmAndStop() } label: { Text("Stop").interfaceFont(size: 11) }
            .disabled(!canStop)
            .help(stopReason)
            .fixedSize()
    }

    /// Whether tilt was located and this project has an instance to target
    /// — the same two-part gate `canStop` below and `ResourceInspector.canAct`
    /// use, backing Reload/Enable All/Disable All. `instance` can
    /// momentarily be the stale one `ProjectStore` warns about — see
    /// `InspectorView.instance`'s doc comment — tolerated the same way: an
    /// action against a dying instance fails through `TiltActions`' own
    /// error path and surfaces via `lastFailure`.
    private var canActOnInstance: Bool {
        guard instanceActionCoordinator.isAvailable, let instance else { return false }
        return !instanceActionCoordinator.isInFlight(on: instance)
    }

    /// Mirrors the shared dashboard's `InstanceToolbarView.instanceActionTooltip(_:)`
    /// exactly — same three reasons a Reload/Enable All/Disable All control
    /// can be disabled (tilt not located, project not running, an action
    /// already in flight), same wording.
    private func instanceActionReason(_ description: String) -> String {
        guard instanceActionCoordinator.isAvailable else { return InstanceActionCoordinator.unavailableReason }
        guard let instance else { return "This project is not running." }
        return instanceActionCoordinator.isInFlight(on: instance)
            ? "An action is already running for this project."
            : description
    }

    private func reloadTiltfile() {
        guard let instance else { return }
        Task { await instanceActionCoordinator.reloadTiltfile(on: instance) }
    }

    private func enableAll() {
        guard let instance else { return }
        Task { await instanceActionCoordinator.enableAll(on: instance) }
    }

    /// Gated behind the same `presentConfirmation(_:)` — and the same
    /// `.disableAll` copy — `confirmAndStop()` below uses for `.tiltDown`:
    /// Disable All is not `tilt down`'s severity, but it does silently stop
    /// every resource in the project, which earns a confirmation of its own
    /// rather than firing on a single click.
    private func confirmAndDisableAll() {
        guard let instance else { return }
        guard presentConfirmation(.disableAll(projectName: displayName)) else { return }
        Task { await instanceActionCoordinator.disableAll(on: instance) }
    }

    private var canStop: Bool {
        guard instanceActionCoordinator.isAvailable else { return false }
        return !instanceActionCoordinator.isTiltDownInFlight(tiltfilePath: tiltfilePath)
    }

    private var stopReason: String {
        guard instanceActionCoordinator.isAvailable else { return InstanceActionCoordinator.unavailableReason }
        return instanceActionCoordinator.isTiltDownInFlight(tiltfilePath: tiltfilePath)
            ? "Tilt Down is already running for this project."
            : "Tilt Down — delete resources"
    }

    /// `OpenTiltfileCommand.launch(tiltfilePath:using:)` — the one launch
    /// path every "Start" in this app already goes through (status menu,
    /// ⌘O, the welcome window's row), so a launch failure (tilt not found, a
    /// busy port) reports through the one alert that path already owns
    /// rather than a second one invented here.
    private func start() {
        Task { await OpenTiltfileCommand.launch(tiltfilePath: tiltfilePath, using: tiltLauncher) }
    }

    /// The SAFETY-critical call in this file: `presentConfirmation(_:)`
    /// first — see this file's own `presentConfirmation(_:)`, below, for why
    /// it lives here now — and only on confirmation does
    /// `InstanceActionCoordinator.down(tiltfilePath:)` run `tilt down`.
    private func confirmAndStop() {
        guard presentConfirmation(.tiltDown(projectName: displayName)) else { return }
        Task { await instanceActionCoordinator.down(tiltfilePath: tiltfilePath) }
    }
}

/// Shows `confirmation`'s copy in a modal `NSAlert` and returns whether the
/// user confirmed.
///
/// Formerly defined in `InstanceToolbarView.swift`, shared with the shared
/// dashboard's sidebar context menu — both retired in Task 16. Relocated
/// here rather than deleted with that file: this view's `confirmAndStop()`
/// and `confirmAndDisableAll()` above are now its only callers, but a
/// destructive instance-level action's confirmation must still be presented
/// from exactly one place, so the two (now one) call sites can never show
/// two different dialogs for the same action.
///
/// `NSAlert.runModal()` rather than a SwiftUI `.confirmationDialog` because
/// the shared dashboard's sidebar call site was a context-menu action, not a
/// currently-visible piece of view state a SwiftUI modifier could bind to —
/// `runModal()` works synchronously regardless of which view triggered it.
@MainActor
func presentConfirmation(_ confirmation: InstanceActionConfirmation) -> Bool {
    let alert = NSAlert()
    alert.messageText = confirmation.title
    alert.informativeText = confirmation.message
    alert.alertStyle = .warning
    alert.addButton(withTitle: confirmation.confirmButtonTitle)
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
}

/// Reports a failed action that has no `Error` behind it — a Relink whose
/// entry vanished, a Remove that found no row. Deliberately the same modal
/// `NSAlert` shape as `presentConfirmation` above and `OpenTiltfileCommand`'s
/// own failure alert, and for the same reason: `WelcomeWindow`'s call sites
/// are row actions with no currently-visible view state for a SwiftUI
/// `.alert` to bind to, so an alert that only fires when some view happens
/// to be mounted would be "reported sometimes", which is indistinguishable
/// from a silent no-op when it matters.
///
/// Formerly defined in `InstanceToolbarView.swift`, alongside
/// `presentConfirmation(_:)` above — see that function's doc comment for why
/// both moved here in Task 16 rather than being deleted with their old home.
@MainActor
func presentFailure(title: String, message: String) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "OK")
    alert.runModal()
}

/// One label/value pair, the inspector's basic unit — used by both
/// `ResourceInspector` and `ProjectInspector` so every fact in this panel is
/// laid out identically.
private struct InspectorRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .interfaceFont(.caption2, weight: .semibold)
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .interfaceFont(.callout)
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
        }
    }
}
