import Foundation
import Observation

/// Per-project state for one project window: resource filter, collapse
/// state, and the derived tree/table content.
///
/// This is the per-project half of what the shared dashboard this replaced
/// (`DashboardModel`, retired in Task 16) held as app-wide state — `filter`
/// and `collapsedGroups` there were shared across every open instance, so
/// switching which project was selected re-pointed them both instead of each
/// project keeping its own. One `ProjectModel` per open window fixes that:
/// two `ProjectModel`s constructed against the same `ProjectStore` never
/// share a filter or a collapse set (see
/// `twoOpenProjectsHaveIndependentFiltersAndCollapseState`).
@Observable
@MainActor
public final class ProjectModel {
    public let project: Project
    private let store: ProjectStore
    private let settings: SettingsStore

    /// This window's per-project name search, paired with `settings`'s
    /// app-wide `alertsOnTop` and `showDisabled` toggles by `filter` below.
    private var filterQuery = ""

    /// This window's active resource filter (per-project name search, plus
    /// app-wide disabled-visibility and alerts-on-top preferences read from
    /// and written directly to `SettingsStore`).
    ///
    /// Keeping `alertsOnTop` and `showDisabled` computed against `settings`
    /// means there is one source of truth across every open project window
    /// and the Settings window: toggling either in one window updates every
    /// other window live, and `ProjectWindowController.focusResource(_:)`'s
    /// `model.filter.showDisabled = true` continues to reveal disabled
    /// targets. Writes guard on actual change so typing in one window's
    /// search box never fires `SettingsStore` mutations or invalidates sibling
    /// windows.
    ///
    /// No `didSet` here reconciling `markedResources` — an earlier version
    /// of this had one, but the filter is only one of several things that
    /// can hide a marked row (tilt's watch events, pushed every few
    /// seconds, can just as easily delete a marked resource or flip it
    /// disabled with `showDisabled` off, and nothing fires a hook for
    /// either). `markedResources` itself is what closes all of those at
    /// once — see its doc comment.
    public var filter: ResourceFilter {
        get {
            ResourceFilter(
                query: filterQuery,
                alertsOnTop: settings.alertsOnTop,
                showDisabled: settings.showDisabled
            )
        }
        set {
            filterQuery = newValue.query
            if settings.alertsOnTop != newValue.alertsOnTop {
                settings.alertsOnTop = newValue.alertsOnTop
            }
            if settings.showDisabled != newValue.showDisabled {
                settings.showDisabled = newValue.showDisabled
            }
        }
    }

    /// Which groups are collapsed, keyed by group name (see `collapseKey(for:)`
    /// for how the ungrouped `nil` bucket — tilt's `(Tiltfile)`-only case —
    /// is represented as a `String`).
    ///
    /// Deliberately independent of `visibleGroups`: tilt pushes a watch event
    /// every few seconds, and `visibleGroups` re-derives fresh `ResourceGroup`
    /// values from the current resource list on every read — nothing about
    /// those values persists between reads. Storing collapse state here,
    /// keyed on the stable group name rather than on an index or on one of
    /// those transient `ResourceGroup` values, is what lets a collapse
    /// survive a refresh instead of silently re-expanding under the user.
    public private(set) var collapsedGroups: Set<String> = []

    /// This window's tab strip. The sole owner of which resource (or All
    /// Logs) is currently open — `selection` reads from it rather than
    /// keeping a second copy; see `selection`'s doc comment for why.
    public let tabs = TabSet()

    public init(project: Project, store: ProjectStore, settings: SettingsStore) {
        self.project = project
        self.store = store
        self.settings = settings
    }

    /// This project's name as `ProjectStore` currently resolves it, falling
    /// back to `project.displayName` — the value snapshotted into this
    /// `ProjectModel` at construction, which can be stale (e.g. a project
    /// opened from `ProjectStore.remember`, or `tilt-10350` before tilt's
    /// own title resolves — see `InstanceStore.displayName`).
    ///
    /// Mirrors `ProjectWindowController.observeProjectTitle()`'s identical
    /// lookup for the window's title bar exactly, so the title bar and the
    /// tree's root row can never show two different names for the same
    /// project. Re-reads `store.projects` on every access rather than
    /// caching, for the same reason `resourceHealthByName` does: a name
    /// resolving between reads is exactly the moment this exists to catch.
    public var displayName: String {
        store.projects.first(where: { $0.id == project.id })?.displayName ?? project.displayName
    }

    /// Whether the tree's root row is collapsed, hiding every group and
    /// resource beneath it. Kept as its own flag rather than folded into
    /// `collapsedGroups`: the root has no group name to key on, and a
    /// made-up sentinel key would risk colliding with `collapseKey(for:)`'s
    /// own `\u{0}ungrouped` sentinel for the ungrouped bucket.
    public private(set) var rootCollapsed = false

    /// Toggles `rootCollapsed`.
    public func toggleRootCollapse() {
        rootCollapsed.toggle()
    }

    /// Which resource (or All Logs) this window is currently showing — the
    /// one answer the tree's highlight, the active tab, and the inspector
    /// must all agree on.
    ///
    /// Computed from `tabs.activeID`, never stored. A stored `selection`
    /// sitting alongside `TabSet.activeID` would be two sources of truth for
    /// the same question — a throwaway 300-line spike of this shell did
    /// exactly that (a plain `List(selection:)` binding independent of the
    /// tab set) and the tree ended up highlighting `northwind-api` while the
    /// active tab and the inspector both showed `northwind-worker`. Deriving
    /// this from the active tab instead makes that divergence impossible:
    /// there is only one thing to read.
    ///
    /// `nil` exactly when the tab strip is empty (`TabSet.activeID == nil`)
    /// — every tab is closable now, `closeAll()` included, so a project
    /// window can genuinely have nothing open. That empty state is a
    /// decision for whatever renders this, not something to paper over with
    /// a fake fallback scope here.
    public var selection: LogScope? {
        tabs.tabs.first { $0.id == tabs.activeID }?.scope
    }

    /// Opens (or re-activates) `name`'s tab and, because `selection` is
    /// derived from the active tab, moves the tree/inspector selection to
    /// match in the same step. `pinned` forwards to `TabSet.open(_:pinned:)`
    /// — see there for the preview/pinned distinction.
    public func select(resource name: String, pinned: Bool) {
        tabs.open(LogScope(resources: [name])!, pinned: pinned)
    }

    /// Activates the tab identified by `id` — e.g. a click on the tab strip
    /// — which moves `selection` to match in the same step, for the same
    /// reason `select(resource:pinned:)` does.
    public func activateTab(_ id: LogTab.ID) {
        tabs.activate(id)
    }

    /// Opens (or re-activates) the whole-instance ("All Logs") tab — the
    /// tree's root row's click target, and the way back from an empty tab
    /// strip (`TabSet.closeAll()` can now close every tab, whole-instance
    /// included). Thin forward to `select(resource:pinned:)`'s sibling
    /// behaviour on `tabs.open(_:pinned:)` — preview semantics, same as an
    /// ordinary resource row click — rather than `activateTab(_:)`, because
    /// unlike before, the whole-instance tab is no longer guaranteed to
    /// exist: it must be genuinely opened, not merely found.
    public func selectAllLogs() {
        tabs.open(.wholeInstance, pinned: false)
    }

    /// Task 7's "New Log Pane" and "Open Log Pane for N Resources": always
    /// appends a new, pinned pane for `scope`, even when a pane for it is
    /// already open — thin forward to `TabSet.openNewPane(_:)`, matching
    /// `closeTab(_:)`'s shape and reason for existing: one call site every
    /// tree context menu action routes through, rather than each reaching
    /// into `tabs` directly.
    public func openNewPane(_ scope: LogScope) {
        tabs.openNewPane(scope)
    }

    /// Closes the tab identified by `id` — e.g. the tab strip's close button
    /// — forwarding to `TabSet.close(_:)`. Exists so `TabStripView` (Task 13)
    /// can route every strip interaction through `ProjectModel`, matching
    /// `activateTab(_:)`, rather than reaching into `tabs` directly. `tabs`
    /// being a public `let` on this reference type means a view *could* call
    /// `tabs.close(_:)` itself with no correctness hazard — `selection`
    /// re-reads `tabs` on every access either way — but a thin wrapper here
    /// keeps every tab-strip call site looking the same.
    public func closeTab(_ id: LogTab.ID) {
        tabs.close(id)
    }

    /// Reorders the same collection that selection and layout persistence read.
    public func moveTab(_ id: LogTab.ID, to index: Int) {
        tabs.move(id, to: index)
    }

    /// Closes every closable tab except `id` — thin forward to
    /// `TabSet.closeOthers(_:)`, matching `closeTab(_:)`'s shape and reason
    /// for existing.
    public func closeOtherTabs(_ id: LogTab.ID) {
        tabs.closeOthers(id)
    }

    /// Closes every closable tab to the right of `id` — thin forward to
    /// `TabSet.closeToTheRight(_:)`, matching `closeTab(_:)`'s shape and
    /// reason for existing.
    public func closeTabsToTheRight(_ id: LogTab.ID) {
        tabs.closeToTheRight(id)
    }

    /// Closes every closable tab — thin forward to `TabSet.closeAll()`,
    /// matching `closeTab(_:)`'s shape and reason for existing.
    public func closeAllTabs() {
        tabs.closeAll()
    }

    /// Converts the tab identified by `id` from preview to pinned — thin
    /// forward to `TabSet.pin(_:)`, matching `closeTab(_:)`'s shape and
    /// reason for existing.
    public func pinTab(_ id: LogTab.ID) {
        tabs.pin(id)
    }

    /// The tree's marked resources — "what do I want to act on", a
    /// different question from `selection`'s "what am I looking at". Drives
    /// nothing but the tree's marked styling and (Task 7) its context menu
    /// — never the active pane, never the inspector.
    ///
    /// Computed as `rawMarkedResources` intersected with the names
    /// `visibleResourceNamesInTreeOrder` currently reports, fresh on every
    /// access, rather than a plain stored set kept in sync by hooks. A
    /// first version hooked only `filter`'s `didSet` to clear marks when the
    /// filter changed — but the filter is just one of several things that
    /// can make a marked row disappear: tilt pushes a watch event every few
    /// seconds (see `filteredResources`'s doc comment), and that can just as
    /// easily delete a marked resource outright or flip it disabled while
    /// `showDisabled` is off, neither of which fires any hook at all. A
    /// bulk action reading a stale stored set in either case is exactly the
    /// "hits a row the user can no longer see" hazard marks exist to
    /// prevent. Filtering on every read closes all of those at once, the
    /// same way `selection` and `resourceHealthByName` are computed fresh
    /// rather than cached and invalidated by hand — see their doc comments
    /// for the staleness this project has already paid for once.
    ///
    /// Never persisted — Task 8 does not save this.
    public var markedResources: Set<String> {
        rawMarkedResources.intersection(visibleResourceNamesInTreeOrder)
    }

    /// The user's raw marking intent: every name `markOnly`/`toggleMark`/
    /// `extendMarks(to:)` last set, independent of whether it is currently a
    /// visible row. `markedResources` is the only thing anything outside
    /// this file should read — this stays private so nothing can act on an
    /// unfiltered mark by mistake.
    ///
    /// Deliberately not pruned the moment a row goes invisible: a resource
    /// that blips out of the tree and back (disabled then re-enabled, or a
    /// `tilt down`/`tilt up` restoring the same name) picks its mark back up
    /// rather than losing it to a single missed update, since
    /// `markedResources` already keeps anything currently hidden from acting
    /// on anything.
    private var rawMarkedResources: Set<String> = []

    /// The resource `markOnly(_:)` last recorded — `extendMarks(to:)`'s
    /// anchor, per the spec's "extends the marks from the last plain click"
    /// rule. `toggleMark(_:)` deliberately does not move this: a shift-click
    /// after a run of command-clicks still extends from the last *plain*
    /// click, not from whichever row a command-click most recently touched.
    private var markAnchor: String?

    /// Resource names in the order the tree actually renders them —
    /// `treeRows` filtered down to its `.resource` rows — with collapsed
    /// groups' resources excluded, not the underlying resource list's order
    /// and not alphabetical order. The single source both `markedResources`
    /// (for "is this row still visible at all") and `extendMarks(to:)` (for
    /// "which rows lie between the anchor and the target") read, so the two
    /// can never disagree about what's on screen.
    private var visibleResourceNamesInTreeOrder: [String] {
        treeRows.compactMap { row in
            guard case .resource(let resource, _) = row else { return nil }
            return resource.name
        }
    }

    /// A plain click: replaces the marks with just `name`. Callers open the
    /// preview pane separately (Task 7) — this only ever touches
    /// `rawMarkedResources`/`markAnchor`, never `tabs`, so a plain click's
    /// two effects (opening a pane, replacing the marks) stay two
    /// independent calls rather than one hiding the other.
    public func markOnly(_ name: String) {
        rawMarkedResources = [name]
        markAnchor = name
    }

    /// A command-click: toggles `name`'s mark without touching `markAnchor`
    /// or opening anything.
    public func toggleMark(_ name: String) {
        if rawMarkedResources.contains(name) {
            rawMarkedResources.remove(name)
        } else {
            rawMarkedResources.insert(name)
        }
    }

    /// A shift-click: replaces the marks with every resource between
    /// `markAnchor` (the last plain click) and `name`, inclusive, in
    /// `visibleResourceNamesInTreeOrder`. Reusing that shared order (rather
    /// than re-deriving one from `visibleGroups` or `visibleResources`) is
    /// what keeps this in sync with whatever the tree is actually drawing.
    ///
    /// Falls back to marking just `name` when there is no anchor yet, or
    /// when either endpoint is not currently visible (e.g. hidden by the
    /// filter, or by a group collapsing) — there is no visible range to
    /// extend across.
    public func extendMarks(to name: String) {
        let visibleOrder = visibleResourceNamesInTreeOrder

        guard
            let anchor = markAnchor,
            let anchorIndex = visibleOrder.firstIndex(of: anchor),
            let targetIndex = visibleOrder.firstIndex(of: name)
        else {
            rawMarkedResources = [name]
            return
        }

        let range = anchorIndex <= targetIndex ? anchorIndex...targetIndex : targetIndex...anchorIndex
        rawMarkedResources = Set(visibleOrder[range])
    }

    /// Empties the marks and forgets `markAnchor`. Available for Task 7's
    /// own clearing needs (e.g. a project detaching).
    public func clearMarks() {
        rawMarkedResources = []
        markAnchor = nil
    }

    /// This project's resources, straight from its attached instance, or
    /// empty when no instance is currently attached. Unfiltered — this is
    /// the source `resourceHealthByName` reads, and that map needs every
    /// resource's health, not just the ones the current search/visibility
    /// filter happens to leave on screen.
    public var visibleResources: [Resource] {
        store.store(for: project.id)?.resources ?? []
    }

    /// `visibleResources` as a name → health lookup, for the log pane's
    /// per-line border colour. Computed fresh on every access rather than
    /// cached — an earlier version of the shared dashboard this replaced
    /// snapshotted this into `LogPaneModel`, refreshed only on reconcile, and
    /// a resource's health changing between reconciles — the exact moment
    /// this feature exists to catch — left that snapshot stale.
    ///
    /// Delegates to `ResourceHealth.healthMap(from:)` — a pure map lookup
    /// relocated there in Task 16 when the shared dashboard that used to own
    /// a copy of this same `reduce(into:)` (`DashboardModel.healthMap(from:)`)
    /// was retired, since `LogPaneView`'s per-line lookup needed a home that
    /// outlived it. See that function's own doc comment for why it is
    /// `reduce(into:)`, never `Dictionary(uniqueKeysWithValues:)`.
    public var resourceHealthByName: [String: ResourceHealth] {
        ResourceHealth.healthMap(from: visibleResources)
    }

    /// Toggles whether `groupName`'s rows are hidden. `nil` names the
    /// ungrouped bucket (tilt's `(Tiltfile)`-only case).
    public func toggleCollapse(_ groupName: String?) {
        let key = Self.collapseKey(for: groupName)
        if collapsedGroups.contains(key) {
            collapsedGroups.remove(key)
        } else {
            collapsedGroups.insert(key)
        }
    }

    /// Ensures `groupName`'s rows are visible, expanding it if currently
    /// collapsed — a no-op otherwise. `nil` names the ungrouped bucket, same
    /// as `toggleCollapse(_:)`.
    ///
    /// Exists for the menu bar's resource jump
    /// (`ProjectWindowRegistry.focusResource(_:in:)`), the per-project
    /// replacement for the shared dashboard this replaced's
    /// `DashboardModel.focus(resource:onInstanceWithPort:)`: landing on a
    /// resource whose group happens to be collapsed must not leave it
    /// hidden. `Set.remove` is already idempotent on an absent element, so
    /// this needs no "is it actually collapsed" check of its own.
    public func ensureGroupExpanded(_ groupName: String?) {
        collapsedGroups.remove(Self.collapseKey(for: groupName))
    }

    /// This project's resources after the active filter, before grouping and
    /// before collapse. THE one filtered source: every count this window
    /// shows — the status strip's rollup (`summary`, below) and each group
    /// header's — derives from this single expression, so the two cannot
    /// report different numbers for the same project.
    ///
    /// This exists because, on the shared dashboard this replaced
    /// (`DashboardModel`, retired in Task 16), they didn't: an earlier
    /// rollup was built from unfiltered resources while the grouped view
    /// filtered, and — measured on 3 resources with 2 disabled — its status
    /// strip read `✓3/3` while the group header directly beneath it read
    /// `✓1/1`. Worst case there was a 5-resource instance showing `RESOURCES
    /// ✓5/5` — everything healthy — over a table with zero rows in it. That
    /// finding is the whole reason this single-filtered-source design
    /// exists, and it still applies here even though the surface it was
    /// measured on is gone.
    private var filteredResources: [Resource] {
        filter.apply(to: visibleResources)
    }

    /// The scope Task 7's "New Log Pane" builds for a group node — exactly
    /// that group's currently filtered members, independent of collapse. A
    /// collapsed group's `ResourceGroup.resources` is emptied for display
    /// (`ResourceGroup.collapsed(from:)`) while its `summary` alone keeps the
    /// true counts, the same asymmetry `GroupRow.health(for:)` reads around —
    /// so a group's "New Log Pane" must not read `ResourceGroup.resources`
    /// either, or a collapsed group would always look member-less. Filtering
    /// `filteredResources` directly (the same source `visibleGroups` groups,
    /// before collapse ever gets applied) is what keeps this correct whether
    /// or not the group happens to be expanded right now.
    ///
    /// `nil` when the group's filtered membership is empty — every member
    /// currently hidden by the filter. This is the one call site the spec's
    /// "Risks" section calls out by name: `LogScope(resources:)` refuses an
    /// empty set rather than silently becoming whole-instance, and a caller
    /// that fell back to `.wholeInstance` here would make "New Log Pane" on
    /// an empty group silently open a pane showing every resource in the
    /// project — exactly the plausible-wrong-answer failure that initializer
    /// exists to make unreachable. Callers must disable the menu item rather
    /// than substitute a different scope.
    public func scope(forGroup groupName: String?) -> LogScope? {
        let names = filteredResources.filter { $0.group == groupName }.map(\.name)
        return LogScope(resources: Set(names))
    }

    /// This project's rollup counts, matching tilt's own header (`×2 ⚙2
    /// ✓45/49`) — what `ProjectWindow`'s status strip renders, and the
    /// per-project replacement for the shared dashboard this replaced
    /// (`DashboardModel.selectedSummary`, retired in Task 16). Unlike that
    /// property, this is never `nil`: a `ProjectModel` always names exactly
    /// one project, running or not, so there is always a rollup to report —
    /// `ResourceSummary(resources: [])` for a detached project reads
    /// honestly as `✓0/0`, not as "nothing to show".
    ///
    /// Counts what the tree is actually showing — `filteredResources`, the
    /// same source the group headers sum to. See that property's doc comment
    /// for the measured finding this design exists to keep from recurring.
    public var summary: ResourceSummary {
        ResourceSummary(resources: filteredResources)
    }

    /// Worst health across this project's own resources — unfiltered, unlike
    /// `summary`: the status strip's chip should read the project's true
    /// state regardless of what the search box currently hides. `nil` when
    /// there are no resources to have a worst one (not running, or running
    /// with nothing reported yet) — distinct from healthy, the same
    /// distinction `AppModel.worstHealth` (the app-wide equivalent, spanning
    /// every project rather than just this one) already keeps.
    public var worstHealth: ResourceHealth? {
        visibleResources.map(\.health).max()
    }

    /// The status strip chip's accessibility label. Worded to name what the
    /// chip actually is — this project's own state, not an app-wide
    /// aggregate — unlike the shared dashboard this replaced, whose
    /// `statusStripLabel` deliberately said "aggregate" because its chip
    /// really did span every open instance at once; a `ProjectModel` only
    /// ever speaks for the one project it names.
    public var statusStripLabel: String {
        guard let worstHealth else { return "no resources" }
        return "project status: \(worstHealth.label)"
    }

    /// This project's resources, filtered and grouped for display.
    ///
    /// A collapsed group's `resources` is emptied so the table renders no
    /// rows for it, but `ResourceGroup.collapsed(from:)` carries the true,
    /// pre-collapse `summary` over regardless, so its header keeps reporting
    /// accurate numbers while collapsed. There is no separate rollup
    /// property here — `summary` is the only source, by design; see
    /// `ResourceGroup`'s own doc comments.
    public var visibleGroups: [ResourceGroup] {
        let grouped = ResourceGroup.group(filteredResources)
        let ordered: [ResourceGroup]
        if filter.alertsOnTop {
            let withAlertsFirst = grouped.map { group in
                ResourceGroup(
                    name: group.name,
                    resources: ResourceFilter.stablePartitionAlertsOnTop(group.resources)
                )
            }
            ordered = ResourceFilter.stablePartitionAlertsOnTop(withAlertsFirst)
        } else {
            ordered = grouped
        }
        return ordered.map { group in
            guard collapsedGroups.contains(Self.collapseKey(for: group.name)) else { return group }
            return ResourceGroup.collapsed(from: group)
        }
    }

    /// The resource tree's full row list — the root project row, then every
    /// group and resource beneath it — for `ResourceTreeView`'s single flat
    /// `ForEach`. See `ResourceTreeRow`'s own doc comment for why this is a
    /// pure FulcrumKit type built here rather than assembled in the view.
    ///
    /// When `rootCollapsed`, only the root row itself is returned —
    /// collapsing the root hides everything under it, the same as
    /// collapsing a group hides its resources.
    public var treeRows: [ResourceTreeRow] {
        let root = ResourceTreeRow.root(displayName: displayName, health: worstHealth)
        guard !rootCollapsed else { return [root] }
        return [root] + ResourceTreeRow.rows(for: visibleGroups)
    }

    /// What the tree shows when it has no rows to draw.
    ///
    /// Lives here rather than in the view for the reason `Resource.lastBuildText`
    /// does: it is logic with edge cases worth testing, and `FulcrumKit` is
    /// where testable things go.
    public struct EmptyState: Equatable, Sendable {
        public let title: String
        /// The line beneath the title, naming the way out. `nil` when there
        /// isn't one — a running project that genuinely has no resources is
        /// not something the user can act on.
        public let detail: String?
    }

    /// The empty state to draw, or `nil` when there are rows.
    ///
    /// Keyed on `visibleGroups`, the same thing the tree draws from, so this
    /// cannot say "here are your rows" while the tree renders none. The
    /// shared dashboard this replaced (`DashboardModel.emptyState`, retired
    /// in Task 16) gated its table's empty state the same way, for the same
    /// reason recorded there: gating on the unfiltered resource list instead
    /// meant a search matching nothing — or "Disable All", which hides every
    /// row by default — produced a blank pane with no rows and no message at
    /// all.
    ///
    /// Unlike that type's version, there is no "nothing selected" case here
    /// — a `ProjectModel` always names exactly one project (`project`, a
    /// `let`), so there is always something to report on. The wording that
    /// remains distinguishes the four ways a project window's tree still
    /// ends up empty, because they have four different ways out: the project
    /// isn't running (start it), it has no resources (nothing to do), the
    /// search matches nothing (clear it), or everything left is disabled
    /// (show disabled, or re-enable them).
    public var emptyState: EmptyState? {
        guard visibleGroups.isEmpty else { return nil }

        guard store.store(for: project.id) != nil else {
            return EmptyState(title: "Not running", detail: "Start this project to see its resources.")
        }

        let all = visibleResources
        guard !all.isEmpty else {
            return EmptyState(title: "No resources", detail: nil)
        }

        let matchingQuery = filter.matchingQuery(all)
        guard !matchingQuery.isEmpty else {
            return EmptyState(
                title: "No resources match “\(filter.query)”",
                detail: "Clear the search to see \(Self.count(all.count, "resource"))."
            )
        }

        // The query matched, so the only thing left that can have emptied the
        // tree is `showDisabled` — every survivor is disabled.
        let hidden = matchingQuery.count
        return EmptyState(
            title: filter.query.isEmpty
                ? "All resources are disabled"
                : "No enabled resources match “\(filter.query)”",
            detail: "\(Self.count(hidden, "disabled resource")) hidden. Turn on Show disabled to see \(hidden == 1 ? "it" : "them")."
        )
    }

    private static func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    /// A stable `String` key for a group name, standing in for the ungrouped
    /// `nil` bucket that `Set<String>` cannot store directly. Not the empty
    /// string: tilt group labels are arbitrary user text, and an empty-string
    /// label would otherwise collide with the ungrouped bucket.
    private static func collapseKey(for groupName: String?) -> String {
        groupName ?? "\u{0}ungrouped"
    }
}
