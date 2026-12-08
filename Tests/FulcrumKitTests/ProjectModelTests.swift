import Foundation
import Testing
@testable import FulcrumKit

/// Builds a `Resource` stating only the field the test exercises. Local to
/// this file rather than shared with `ResourceGroupTests.res` — this repo
/// keeps one small builder per test file rather than a shared fixture
/// module. Mirrors `ResourceGroupTests.res`'s shape: routed through
/// `UIResource` (there is no memberwise `Resource` initializer), so the
/// health mapping stays anchored to tilt's real `updateStatus`/`disableStatus`
/// vocabulary instead of drifting from it.
private func makeResource(
    name: String,
    group: String? = nil,
    health: ResourceHealth = .ok,
    order: Int = 0
) -> Resource {
    Resource(uiResource: makeUIResource(name: name, group: group, health: health, order: order))
}

/// The `UIResource` behind `makeResource`, factored out so
/// `ProjectModel.fixture(resources:)` can rebuild an equivalent `UIResource`
/// list from a `[Resource]` it is handed — `InstanceStore` only ever accepts
/// resources via `applyList(UIResourceList)`/`apply(WatchEvent)`, both of
/// which take raw `UIResource`, not the already-derived `Resource`.
private func makeUIResource(name: String, group: String?, health: ResourceHealth, order: Int) -> UIResource {
    let updateStatus: String? = {
        switch health {
        case .ok: "ok"
        case .error: "error"
        case .pending: "pending"
        case .building: "in_progress"
        case .disabled: nil
        }
    }()
    return UIResource(
        metadata: .init(name: name, resourceVersion: "1", labels: group.map { [$0: $0] }),
        status: .init(
            updateStatus: updateStatus,
            runtimeStatus: nil,
            disableStatus: health == .disabled ? .init(state: "Disabled") : nil,
            buildHistory: nil,
            pendingBuildSince: nil,
            order: order,
            specs: nil,
            waiting: nil,
            endpointLinks: nil
        )
    )
}

private func makeInstance(port: Int = 10350, token: String = "token") -> TiltInstance {
    TiltInstance(entry: Kubeconfig.Entry(
        name: "tilt-\(port)",
        port: port,
        server: URL(string: "https://127.0.0.1:55501")!,
        certificateAuthorityPEM: Data(),
        token: token
    ))
}

/// A watch event naming only the fields a test cares about — mirrors
/// `MenuDescriptorTests.event`'s shape (group and disabled included), kept
/// as its own private copy per this file's established one-builder-per-file
/// convention rather than shared.
private func event(name: String, update: String, order: Int, group: String? = nil, disabled: Bool = false, type: WatchEvent.Kind = .added) -> WatchEvent {
    WatchEvent(type: type, object: UIResource(
        metadata: .init(name: name, resourceVersion: "1", labels: group.map { [$0: $0] }),
        status: .init(updateStatus: update, runtimeStatus: "ok",
                      disableStatus: .init(state: disabled ? "Disabled" : "Enabled"), buildHistory: nil,
                      pendingBuildSince: nil, order: order)
    ))
}

private extension Project {
    /// A project identity for tests that don't care about a live instance
    /// behind it — Step 1's two independent `ProjectModel`s never sync
    /// anything into their shared `ProjectStore`.
    static func fixture(path: String, displayName: String = "fixture") -> Project {
        Project(tiltfilePath: path, displayName: displayName)
    }
}

private extension ProjectModel {
    /// A `ProjectModel` whose `visibleResources` is exactly `resources`.
    /// Routes through a real `ProjectStore` + `InstanceStore`, the only way
    /// `ProjectModel` is ever supposed to see resources in production, rather
    /// than a test-only backdoor.
    static func fixture(
        resources: [Resource],
        settings: SettingsStore? = nil
    ) -> ProjectModel {
        let path = "/fixture/Tiltfile"
        let instanceStore = InstanceStore(instance: makeInstance())
        instanceStore.applyList(UIResourceList(
            metadata: .init(resourceVersion: "1"),
            items: resources.map {
                makeUIResource(name: $0.name, group: $0.group, health: $0.health, order: $0.order)
            }
        ))
        instanceStore.setResolvedTiltfile(path: path, projectName: "fixture")

        let projectStore = ProjectStore()
        projectStore.sync(with: [instanceStore])
        let project = projectStore.projects.first { $0.id == path }!
        return ProjectModel(
            project: project,
            store: projectStore,
            settings: settings ?? SettingsStore(defaults: TestUserDefaults.fresh())
        )
    }

    /// A `ProjectModel` for a project Fulcrum knows about (remembered) but
    /// with no live instance attached — `visibleResources` is empty and
    /// `store.store(for:)` is `nil`, the detached state `emptyState`'s "Not
    /// running" case exists for.
    static func detachedFixture(
        path: String = "/detached/Tiltfile",
        settings: SettingsStore? = nil
    ) -> ProjectModel {
        let projectStore = ProjectStore()
        projectStore.remember(tiltfilePath: path, displayName: "detached")
        let project = projectStore.projects.first { $0.id == path }!
        return ProjectModel(
            project: project,
            store: projectStore,
            settings: settings ?? SettingsStore(defaults: TestUserDefaults.fresh())
        )
    }
}

@Test @MainActor func twoOpenProjectsHaveIndependentFiltersAndCollapseState() {
    let store = ProjectStore()
    let settings = SettingsStore(defaults: TestUserDefaults.fresh())
    let a = ProjectModel(project: .fixture(path: "/a/Tiltfile"), store: store, settings: settings)
    let b = ProjectModel(project: .fixture(path: "/b/Tiltfile"), store: store, settings: settings)

    a.filter.query = "worker"
    a.toggleCollapse("api")

    #expect(b.filter.query.isEmpty)
    #expect(b.collapsedGroups.isEmpty)
    #expect(a.collapsedGroups.contains("api"))
}

@Test @MainActor func aCollapsedGroupStillReportsTheErrorsInsideIt() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "northwind-api", group: "api", health: .ok),
        makeResource(name: "northwind-worker", group: "api", health: .error),
        makeResource(name: "contoso-auth", group: "auth", health: .ok),
    ])
    model.toggleCollapse("api")

    let api = try #require(model.visibleGroups.first { $0.name == "api" })
    let auth = try #require(model.visibleGroups.first { $0.name == "auth" })

    #expect(api.resources.isEmpty)          // collapsed: no rows rendered
    #expect(api.summary.error == 1)         // header still tells the truth
    #expect(api.summary.total == 2)
    #expect(auth.summary.error == 0)
}

@Test @MainActor func theUngroupedBucketCanBeCollapsedLikeAnyOtherGroup() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "(Tiltfile)", group: nil, health: .ok),
        makeResource(name: "northwind-api", group: "api", health: .ok),
    ])
    model.toggleCollapse(nil)

    let ungrouped = try #require(model.visibleGroups.first { $0.name == nil })
    #expect(ungrouped.resources.isEmpty)
    #expect(ungrouped.summary.total == 1)
}

// MARK: - summary / worstHealth / statusStripLabel
//
// Ported from `DashboardModelTests.swift`'s `selectedSummary`/`worstHealth`/
// `statusStripLabel` coverage when those properties moved onto `ProjectModel`
// in Task 16 (the shared dashboard's app-wide `statusSummary` did NOT move —
// see that task's report for why). Scope changed from "the selected
// instance among several" to "this project's own resources", so the
// selection-switching setup these once needed is gone; the counting logic
// and its regression guard are not.

@Test @MainActor func summaryReflectsThisProjectsOwnResources() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "a", health: .ok),
        makeResource(name: "b", health: .error),
    ])
    #expect(model.summary.total == 2)
    #expect(model.summary.error == 1)
    #expect(model.summary.healthy == 1)
}

/// The settled answer to "what does the strip count?": whatever the tree is
/// showing. `summary` follows the active filter, because the group headers
/// below it always have — a strip reading `✓2/2` above a tree drawing one
/// row is the header disagreeing with the thing it heads.
@Test @MainActor func summaryFollowsTheActiveFilter() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
        makeResource(name: "auth-svc", group: "auth", health: .ok),
    ])
    model.filter.query = "auth"
    #expect(model.summary.total == 1)
}

/// The same answer for the other hider. Disabled resources are excluded from
/// the counts unless the user has asked to see them, exactly as they are
/// excluded from the rows.
@Test @MainActor func summaryExcludesDisabledResourcesUntilTheUserAsksForThem() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
        makeResource(name: "ai-batch", group: "ai", health: .disabled),
        makeResource(name: "ai-worker", group: "ai", health: .disabled),
    ])

    // Measured before the fix this guards, on the shared dashboard this
    // replaced: this read `✓3/3` while the group header directly beneath it
    // read `✓1/1`.
    #expect(model.summary.total == 1)

    model.filter.showDisabled = true
    #expect(model.summary.total == 3)
    // The two disabled resources must land in their own bucket, not get
    // folded into `healthy` — see `ResourceSummary`'s doc comment.
    #expect(model.summary.disabled == 2)
    #expect(model.summary.healthy == 1)
}

/// The regression guard proper: the status strip and the group headers are
/// two independent readers, and this drives BOTH of their real code paths
/// and compares the results. `summary` is what `ProjectWindow`'s status
/// strip renders; `visibleGroups.map(\.summary)` is what each group header in
/// `ResourceTreeView` renders. It deliberately does not recompute the
/// expected numbers from a third expression — a test that computes the same
/// thing twice compares production to itself and can never fail, which this
/// project has already shipped once.
///
/// Driven through the worst case the shared dashboard this replaced made
/// reachable: "Disable All" disables every resource, after which its strip
/// read `RESOURCES ✓5/5` — everything healthy — above a table with no rows
/// in it at all.
@Test @MainActor func theStatusStripAndTheGroupHeadersNeverReportDifferentCounts() {
    let path = "/regression/Tiltfile"
    let instanceStore = InstanceStore(instance: makeInstance())
    instanceStore.setResolvedTiltfile(path: path, projectName: "regression")
    let projectStore = ProjectStore()
    projectStore.sync(with: [instanceStore])
    let project = projectStore.projects.first { $0.id == path }!
    let model = ProjectModel(
        project: project,
        store: projectStore,
        settings: SettingsStore(defaults: TestUserDefaults.fresh())
    )

    instanceStore.apply(event(name: "ai-api", update: "error", order: 1, group: "ai"))
    instanceStore.apply(event(name: "ai-batch", update: "pending", order: 2, group: "ai"))
    instanceStore.apply(event(name: "auth-svc", update: "ok", order: 3, group: "auth"))
    instanceStore.apply(event(name: "auth-db", update: "ok", order: 4, group: "auth", disabled: true))
    instanceStore.apply(event(name: "(Tiltfile)", update: "ok", order: 0, group: nil))

    // Every state a user can actually put a project window into, including
    // the one that produced the measured `✓5/5` over an empty table.
    let states: [(name: String, apply: @MainActor () -> Void)] = [
        ("untouched", {}),
        ("searching", { model.filter.query = "auth" }),
        ("search matching nothing", { model.filter.query = "zzz" }),
        ("showing disabled", { model.filter.query = ""; model.filter.showDisabled = true }),
        ("a group collapsed", { model.filter.showDisabled = false; model.toggleCollapse("ai") }),
        ("every resource disabled", {
            model.toggleCollapse("ai")
            instanceStore.apply(event(name: "ai-api", update: "error", order: 1, group: "ai", disabled: true))
            instanceStore.apply(event(name: "ai-batch", update: "pending", order: 2, group: "ai", disabled: true))
            instanceStore.apply(event(name: "auth-svc", update: "ok", order: 3, group: "auth", disabled: true))
            instanceStore.apply(event(name: "(Tiltfile)", update: "ok", order: 0, group: nil, disabled: true))
        })
    ]

    for state in states {
        state.apply()

        let strip = model.summary
        let headers = model.visibleGroups.map(\.summary)

        #expect(strip.total == headers.reduce(0) { $0 + $1.total }, "totals disagree while \(state.name)")
        #expect(strip.error == headers.reduce(0) { $0 + $1.error }, "error counts disagree while \(state.name)")
        #expect(strip.pending == headers.reduce(0) { $0 + $1.pending }, "pending counts disagree while \(state.name)")
        #expect(strip.healthy == headers.reduce(0) { $0 + $1.healthy }, "healthy counts disagree while \(state.name)")
        #expect(strip.disabled == headers.reduce(0) { $0 + $1.disabled }, "disabled counts disagree while \(state.name)")
    }
}

@Test @MainActor func worstHealthIsTheMaximumAcrossThisProjectsResources() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "a", health: .ok),
        makeResource(name: "b", health: .pending),
        makeResource(name: "c", health: .error),
    ])
    #expect(model.worstHealth == .error)
}

@Test @MainActor func worstHealthIsNilWhenThereAreNoResources() {
    #expect(ProjectModel.detachedFixture().worstHealth == nil)
}

@Test @MainActor func statusStripLabelReadsNoResourcesWhenThereAreNone() {
    #expect(ProjectModel.detachedFixture().statusStripLabel == "no resources")
}

@Test @MainActor func statusStripLabelNamesThisProjectsWorstHealth() {
    let model = ProjectModel.fixture(resources: [makeResource(name: "a", health: .error)])
    #expect(model.statusStripLabel == "project status: error")
}

// MARK: - Empty state
//
// Ported from `DashboardModelTests.swift`'s `emptyState` coverage. The
// "nothing selected at all" case does not carry over — a `ProjectModel`
// always names exactly one project — but the other four do, unchanged in
// substance: not running, no resources, search matches nothing, everything
// left is disabled.

@Test @MainActor func aSearchMatchingNothingExplainsItselfInsteadOfShowingABlankTree() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
        makeResource(name: "auth-svc", group: "auth", health: .ok),
    ])
    #expect(model.emptyState == nil)

    model.filter.query = "zzz"

    #expect(model.visibleGroups.isEmpty)
    let state = try #require(model.emptyState)
    #expect(state.title.contains("zzz"))
    #expect(try #require(state.detail).contains("Clear the search"))
    #expect(try #require(state.detail).contains("2 resources"))
}

/// The other way this branch can empty the tree: "Disable All". Every
/// resource still exists, so "No resources" would be a lie; the way out is
/// the Show disabled toggle, not the search box.
@Test @MainActor func disablingEveryResourceSaysSoRatherThanClaimingThereAreNone() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .disabled),
        makeResource(name: "auth-svc", group: "auth", health: .disabled),
    ])

    let state = try #require(model.emptyState)
    #expect(state.title == "All resources are disabled")
    #expect(try #require(state.detail).contains("2 disabled resources"))
    #expect(try #require(state.detail).contains("Show disabled"))

    model.filter.showDisabled = true
    #expect(model.emptyState == nil)
}

/// Both hiders at once: the query matches, but everything it matched is
/// disabled. Blaming the search alone would send the user to clear a query
/// that is not the problem.
@Test @MainActor func aQueryThatOnlyMatchesDisabledResourcesBlamesTheRightHider() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
        makeResource(name: "auth-svc", group: "auth", health: .disabled),
    ])
    model.filter.query = "auth"

    let state = try #require(model.emptyState)
    #expect(state.title == "No enabled resources match “auth”")
    #expect(try #require(state.detail).contains("1 disabled resource "))
}

@Test @MainActor func aRunningProjectWithNoResourcesSaysSoWithNoWayOutToOffer() throws {
    let model = ProjectModel.fixture(resources: [])
    let state = try #require(model.emptyState)
    #expect(state.title == "No resources")
    #expect(state.detail == nil)
}

@Test @MainActor func aDetachedProjectIsTheOneEmptyStateThatTellsYouToStartIt() throws {
    let state = try #require(ProjectModel.detachedFixture().emptyState)
    #expect(state.title == "Not running")
    #expect(state.detail == "Start this project to see its resources.")
}

// MARK: - ensureGroupExpanded

@Test @MainActor func ensureGroupExpandedUncollapsesAGroup() {
    let model = ProjectModel.fixture(resources: [makeResource(name: "a", group: "ai")])
    model.toggleCollapse("ai")
    #expect(model.collapsedGroups.contains("ai"))

    model.ensureGroupExpanded("ai")
    #expect(!model.collapsedGroups.contains("ai"))
}

@Test @MainActor func ensureGroupExpandedOnAnAlreadyExpandedGroupIsANoOp() {
    let model = ProjectModel.fixture(resources: [makeResource(name: "a", group: "ai")])
    #expect(model.collapsedGroups.isEmpty)

    model.ensureGroupExpanded("ai")
    #expect(model.collapsedGroups.isEmpty)
}

/// `(Tiltfile)` is tilt's one ungrouped resource — its collapse key is the
/// `nil`-standing-in sentinel, not the literal group name. This proves
/// `ensureGroupExpanded(nil)` agrees with `toggleCollapse(nil)` about that
/// key, the same way `focusingAnUngroupedResourceExpandsTheUngroupedBucket`
/// proved it for the shared dashboard this replaced.
@Test @MainActor func ensureGroupExpandedOnTheUngroupedBucketAgreesWithToggleCollapse() {
    let model = ProjectModel.fixture(resources: [makeResource(name: "(Tiltfile)", group: nil)])
    model.toggleCollapse(nil)
    #expect(model.visibleGroups.first { $0.name == nil }?.resources.isEmpty == true)

    model.ensureGroupExpanded(nil)
    #expect(model.visibleGroups.first { $0.name == nil }?.resources.isEmpty == false)
}

// MARK: - displayName
//
// `ProjectModel.project` is a `let`, snapshotted at construction — a window
// opened from a remembered/recent project (`ProjectStore.remember`, e.g.
// restoring at launch before any instance is live) can be constructed with
// a stale name and never see it update on its own. `displayName` exists so
// the tree's root row tracks `ProjectStore`'s live resolution instead,
// mirroring `ProjectWindowController.observeProjectTitle()`'s identical
// lookup for the window's title bar.

@Test @MainActor func displayNameReadsTheStaleSnapshotBeforeAnyLiveInstanceResolves() {
    let path = "/remembered/Tiltfile"
    let store = ProjectStore()
    store.remember(tiltfilePath: path, displayName: "tilt-10350")
    let project = store.projects.first { $0.id == path }!
    let model = ProjectModel(
        project: project,
        store: store,
        settings: SettingsStore(defaults: TestUserDefaults.fresh())
    )

    #expect(model.displayName == "tilt-10350")
}

@Test @MainActor func displayNameFollowsProjectStoresLiveResolutionEvenThoughTheSnapshotStaysStale() {
    let path = "/remembered/Tiltfile"
    let store = ProjectStore()
    store.remember(tiltfilePath: path, displayName: "tilt-10350")
    let project = store.projects.first { $0.id == path }!
    let model = ProjectModel(
        project: project,
        store: store,
        settings: SettingsStore(defaults: TestUserDefaults.fresh())
    )

    let instanceStore = InstanceStore(instance: makeInstance())
    instanceStore.setResolvedTiltfile(path: path, projectName: "northwind")
    store.sync(with: [instanceStore])

    // The snapshot `ProjectModel` was built with never changes...
    #expect(model.project.displayName == "tilt-10350")
    // ...but `displayName` re-reads the store and sees the resolved name.
    #expect(model.displayName == "northwind")
}

// MARK: - treeRows / root collapse

@Test @MainActor func treeRowsAlwaysStartsWithTheRootRow() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
    ])
    guard case .root = model.treeRows.first else {
        Issue.record("expected the root row first, got \(String(describing: model.treeRows.first))")
        return
    }
}

@Test @MainActor func treeRowsIncludesEveryGroupAndResourceBeneathTheRoot() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
        makeResource(name: "auth-svc", group: "auth", health: .ok),
    ])
    // root + 2 group headers + 2 resources
    #expect(model.treeRows.count == 5)
}

@Test @MainActor func collapsingTheRootHidesEveryGroupAndResourceButKeepsTheRootRowItself() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai", health: .ok),
    ])
    #expect(model.rootCollapsed == false)

    model.toggleRootCollapse()

    #expect(model.rootCollapsed == true)
    #expect(model.treeRows.count == 1)
    guard case .root = model.treeRows.first else {
        Issue.record("expected only the root row while collapsed")
        return
    }

    model.toggleRootCollapse()
    #expect(model.rootCollapsed == false)
    // root + the "ai" group header + its one resource
    #expect(model.treeRows.count == 3)
}

// MARK: - Marks
//
// `markedResources` answers "what do I want to act on" — a different
// question from `selection`'s "what am I looking at" (`ProjectModel.selection`'s
// own doc comment). These tests exist to prove the two never entangle: a
// mark must never move the active tab, and opening a tab must never touch
// the marks.

/// A plain click's contract: it replaces the marks with just the clicked
/// row, and it does not disturb `selection` — proven here by opening a tab
/// first and checking it is untouched after marking a *different* resource.
/// This is the test Step 8 mutates: making `markOnly` also set a stored
/// selection must make this fail.
@Test @MainActor func markOnlyReplacesTheMarksAndLeavesSelectionAlone() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "a"),
        makeResource(name: "b"),
    ])
    model.select(resource: "a", pinned: false)
    let selectionBefore = model.selection
    let tabCountBefore = model.tabs.tabs.count

    model.markOnly("b")

    #expect(model.markedResources == ["b"])
    #expect(model.selection == selectionBefore)
    #expect(model.tabs.tabs.count == tabCountBefore)
}

/// A second plain click replaces, rather than adds to, the marks.
@Test @MainActor func aSecondPlainClickReplacesThePreviousMark() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "a"),
        makeResource(name: "b"),
    ])
    model.markOnly("a")
    model.markOnly("b")
    #expect(model.markedResources == ["b"])
}

/// A command-click toggles a mark and opens nothing at all — the tab strip
/// (which `TabSet.init()` starts with one whole-instance tab, never empty)
/// and `selection` are exactly as they were before, proving `toggleMark`
/// never reaches into `tabs`.
@Test @MainActor func toggleMarkTogglesWithoutOpeningATab() {
    let model = ProjectModel.fixture(resources: [makeResource(name: "a")])
    let selectionBefore = model.selection
    let tabsBefore = model.tabs.tabs

    model.toggleMark("a")
    #expect(model.markedResources == ["a"])
    #expect(model.selection == selectionBefore)
    #expect(model.tabs.tabs == tabsBefore)

    model.toggleMark("a")
    #expect(model.markedResources.isEmpty)
    #expect(model.tabs.tabs == tabsBefore)
}

/// The rule under test: `extendMarks(to:)` walks the tree's VISIBLE order,
/// not the order resources were constructed in and not alphabetical order.
/// Resources are built here in an order (`zeta`, `ai`, `mid`, `auth`) that
/// disagrees with both the tree's actual display order (groups sorted
/// alphabetically: `ai`, `auth`, `mid`, `zeta`) and with itself, and the
/// `mid` group is collapsed so its resource is not currently a visible row
/// at all. A shift-click from `r-ai` to `r-zeta` must land on exactly
/// `{r-ai, r-auth, r-zeta}` — the rows actually on screen between them —
/// and must NOT include `r-mid`, which sits between them in every other
/// candidate ordering but is hidden.
@Test @MainActor func extendMarksWalksTheTreesVisibleOrderSkippingCollapsedRows() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "r-zeta", group: "zeta"),
        makeResource(name: "r-ai", group: "ai"),
        makeResource(name: "r-mid", group: "mid"),
        makeResource(name: "r-auth", group: "auth"),
    ])
    model.toggleCollapse("mid")

    model.markOnly("r-ai")
    model.extendMarks(to: "r-zeta")

    #expect(model.markedResources == ["r-ai", "r-auth", "r-zeta"])
}

/// The same rule, extending backwards (later visible row to an earlier
/// one), to prove the range isn't accidentally direction-dependent.
@Test @MainActor func extendMarksWorksBackwardsThroughTheVisibleOrderToo() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "r-ai", group: "ai"),
        makeResource(name: "r-auth", group: "auth"),
        makeResource(name: "r-zeta", group: "zeta"),
    ])

    model.markOnly("r-zeta")
    model.extendMarks(to: "r-ai")

    #expect(model.markedResources == ["r-ai", "r-auth", "r-zeta"])
}

/// `markedResources` is self-reconciling rather than cleared wholesale by a
/// filter hook: narrowing the search drops exactly the mark it hides
/// (`auth-svc`, no longer matching `"ai"`) and keeps the one still on
/// screen (`ai-api`) — not an empty set. A cruder "any filter change wipes
/// every mark" design would fail this by over-clearing.
@Test @MainActor func narrowingTheFilterDropsOnlyTheMarksItActuallyHides() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai"),
        makeResource(name: "auth-svc", group: "auth"),
    ])
    model.markOnly("ai-api")
    model.toggleMark("auth-svc")
    #expect(model.markedResources == ["ai-api", "auth-svc"])

    model.filter.query = "ai"

    #expect(model.markedResources == ["ai-api"])
}

/// The other half of self-reconciling: nothing is lost. A mark the filter
/// hides comes back the moment the filter widens again, since the raw mark
/// was never actually erased — only excluded from the visible-filtered
/// read while it was hidden.
@Test @MainActor func aMarkHiddenByTheFilterReappearsOnceTheFilterWidensBackOut() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "ai-api", group: "ai"),
        makeResource(name: "auth-svc", group: "auth"),
    ])
    model.markOnly("ai-api")
    model.toggleMark("auth-svc")
    model.filter.query = "ai"
    #expect(model.markedResources == ["ai-api"])

    model.filter.query = ""

    #expect(model.markedResources == ["ai-api", "auth-svc"])
}

/// Reassigning `filter` to an equal value changes nothing about marks —
/// there is no hook to trigger in the first place; this just proves the
/// self-reconciling read doesn't spuriously drop anything on a no-op write.
@Test @MainActor func reassigningAnUnchangedFilterDoesNotAffectTheMarks() {
    let model = ProjectModel.fixture(resources: [makeResource(name: "a")])
    model.markOnly("a")

    model.filter = model.filter

    #expect(model.markedResources == ["a"])
}

/// The hazard this design generalizes to: tilt pushes a watch event every
/// few seconds (see `ProjectModel.filteredResources`'s doc comment), and a
/// marked resource flipping disabled while `showDisabled` is off makes it
/// disappear from the tree with NO filter mutation at all — proven here by
/// going straight through `InstanceStore.apply(_:)`, the real watch-event
/// path, rather than through `filter`. A design that only reconciled on
/// `filter`'s `didSet` would leave this mark stale.
@Test @MainActor func aMarkedResourceThatTurnsDisabledViaAWatchEventDropsOutWithNoFilterChange() {
    let path = "/marks-disable/Tiltfile"
    let instanceStore = InstanceStore(instance: makeInstance())
    instanceStore.setResolvedTiltfile(path: path, projectName: "marks-disable")
    let projectStore = ProjectStore()
    projectStore.sync(with: [instanceStore])
    let project = projectStore.projects.first { $0.id == path }!
    let model = ProjectModel(
        project: project,
        store: projectStore,
        settings: SettingsStore(defaults: TestUserDefaults.fresh())
    )

    instanceStore.apply(event(name: "ai-api", update: "ok", order: 0, group: "ai"))
    model.markOnly("ai-api")
    #expect(model.markedResources == ["ai-api"])

    instanceStore.apply(event(name: "ai-api", update: "ok", order: 0, group: "ai", disabled: true))

    #expect(model.markedResources.isEmpty)
}

/// The same hazard, one step further: the resource is deleted outright
/// (tilt's `DELETED` watch event, `InstanceStore.apply`'s `.deleted` case)
/// rather than merely disabled. A stale stored mark would let a bulk action
/// address a resource that no longer exists at all.
@Test @MainActor func aMarkedResourceThatIsDeletedViaAWatchEventDropsOutWithNoFilterChange() {
    let path = "/marks-delete/Tiltfile"
    let instanceStore = InstanceStore(instance: makeInstance())
    instanceStore.setResolvedTiltfile(path: path, projectName: "marks-delete")
    let projectStore = ProjectStore()
    projectStore.sync(with: [instanceStore])
    let project = projectStore.projects.first { $0.id == path }!
    let model = ProjectModel(
        project: project,
        store: projectStore,
        settings: SettingsStore(defaults: TestUserDefaults.fresh())
    )

    instanceStore.apply(event(name: "ai-api", update: "ok", order: 0, group: "ai"))
    model.markOnly("ai-api")
    #expect(model.markedResources == ["ai-api"])

    instanceStore.apply(event(name: "ai-api", update: "ok", order: 0, group: "ai", type: .deleted))

    #expect(model.markedResources.isEmpty)
}

/// `extendMarks(to:)`'s anchor-not-visible fallback: the last plain click
/// (`markAnchor`) is no longer among the tree's visible rows — here because
/// the filter now hides it — so there is no visible range to walk, and the
/// call degrades to marking just the target, matching the no-anchor-yet
/// case rather than throwing away the shift-click entirely.
/// A third, still-visible resource (`r-mid`) sits alongside the target so
/// the fallback is checked against a real alternative, not just the one
/// remaining row: a wrong fallback that marks everything still visible
/// (rather than just the target) would mark `r-mid` too, and this would not
/// catch that with only one visible row left.
@Test @MainActor func extendMarksFallsBackToTheTargetAloneWhenTheAnchorIsNoLongerVisible() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "r-anchor", group: "a"),
        makeResource(name: "r-mid", group: "b"),
        makeResource(name: "r-target", group: "c"),
    ])
    model.markOnly("r-anchor")
    model.toggleCollapse("a") // hides r-anchor, the anchor; r-mid and r-target stay visible

    model.extendMarks(to: "r-target")

    #expect(model.markedResources == ["r-target"])
}

// `scope(forGroup:)` — Task 7's "New Log Pane" on a group node. The
// existence of these tests is the point as much as their content: this is
// the one call site the spec's "Risks" section calls out by name (an
// accidentally-empty scope silently becoming whole-instance), so it gets
// its own coverage rather than trusting the call site to get it right.

@Test @MainActor func scopeForGroupCoversExactlyThatGroupsMembers() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "api-1", group: "api"),
        makeResource(name: "api-2", group: "api"),
        makeResource(name: "auth-1", group: "auth"),
    ])

    let scope = try #require(model.scope(forGroup: "api"))

    #expect(scope.resourceNames == ["api-1", "api-2"])
}

/// The trap the spec's "Risks" section names explicitly: a group with no
/// members must produce `nil`, never fall back to whole-instance. Here the
/// group is genuinely never populated (as opposed to filtered down to
/// nothing, covered separately below) — `ResourceGroup.group(_:)` cannot
/// itself produce an empty-membership group from real resources, but
/// `scope(forGroup:)` must still refuse an unknown/empty group name rather
/// than resolve it to "everything".
@Test @MainActor func scopeForAGroupWithNoMembersIsNilNotWholeInstance() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "api-1", group: "api"),
    ])

    #expect(model.scope(forGroup: "nonexistent") == nil)
}

/// The collapse half of the same trap: `visibleGroups` empties a collapsed
/// group's `ResourceGroup.resources` for display (`ResourceGroup
/// .collapsed(from:)`), but its members are still there. `scope(forGroup:)`
/// must read `filteredResources` directly rather than a collapsed group's
/// own (deliberately emptied) `resources`, or "New Log Pane" on a collapsed
/// group would always look member-less.
@Test @MainActor func scopeForACollapsedGroupStillCoversItsMembers() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "api-1", group: "api"),
        makeResource(name: "api-2", group: "api"),
    ])
    model.toggleCollapse("api")

    #expect(model.visibleGroups.first { $0.name == "api" }?.resources.isEmpty == true)

    let scope = try #require(model.scope(forGroup: "api"))
    #expect(scope.resourceNames == ["api-1", "api-2"])
}

/// The filter half: every member of the group is hidden by the active
/// search query, so the group's currently-filtered membership is genuinely
/// empty. Must be `nil`, not `.wholeInstance` — see this test group's own
/// doc comment.
@Test @MainActor func scopeForAGroupFilteredDownToNoMembersIsNil() {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "api-1", group: "api"),
        makeResource(name: "auth-1", group: "auth"),
    ])
    model.filter.query = "auth"

    #expect(model.scope(forGroup: "api") == nil)
}

/// `nil` names the ungrouped bucket (tilt's `(Tiltfile)`-only case) the same
/// way `toggleCollapse(_:)`/`ensureGroupExpanded(_:)` already key on it —
/// `scope(forGroup: nil)` must resolve that bucket's members, not treat
/// `nil` as "no group specified" and return whole-instance.
@Test @MainActor func scopeForTheUngroupedBucketCoversItsOwnMembersOnly() throws {
    let model = ProjectModel.fixture(resources: [
        makeResource(name: "(Tiltfile)", group: nil),
        makeResource(name: "api-1", group: "api"),
    ])

    let scope = try #require(model.scope(forGroup: nil))

    #expect(scope.resourceNames == ["(Tiltfile)"])
}

// MARK: - App-wide filter toggles wired to SettingsStore

@Test @MainActor func projectCreatedWithShowDisabledInSettingsShowsDisabledResources() {
    let defaults = TestUserDefaults.fresh()
    defaults.set(true, forKey: "showDisabled")
    let settings = SettingsStore(defaults: defaults)

    let model = ProjectModel.fixture(
        resources: [
            makeResource(name: "api", group: "backend", health: .ok, order: 1),
            makeResource(name: "worker", group: "backend", health: .disabled, order: 2),
        ],
        settings: settings
    )

    #expect(model.filter.showDisabled == true)
    let names = model.visibleGroups.flatMap(\.resources).map(\.name)
    #expect(names == ["api", "worker"])
}

@Test @MainActor func changingSettingsUpdatesExistingProjectFiltersLive() {
    let defaults = TestUserDefaults.fresh()
    let settings = SettingsStore(defaults: defaults)
    let model = ProjectModel.fixture(
        resources: [
            makeResource(name: "api", group: "alpha", health: .ok, order: 1),
            makeResource(name: "disabled-svc", group: "alpha", health: .disabled, order: 2),
            makeResource(name: "broken-svc", group: "zeta", health: .error, order: 3),
        ],
        settings: settings
    )

    #expect(model.filter.showDisabled == false)
    #expect(model.filter.alertsOnTop == false)
    #expect(model.visibleGroups.map(\.name) == ["alpha", "zeta"])
    #expect(model.visibleGroups.flatMap(\.resources).map(\.name) == ["api", "broken-svc"])

    settings.showDisabled = true
    #expect(model.filter.showDisabled == true)
    #expect(model.visibleGroups.flatMap(\.resources).map(\.name) == ["api", "disabled-svc", "broken-svc"])

    settings.alertsOnTop = true
    #expect(model.filter.alertsOnTop == true)
    #expect(model.visibleGroups.map(\.name) == ["zeta", "alpha"])
    #expect(model.visibleGroups.flatMap(\.resources).map(\.name) == ["broken-svc", "api", "disabled-svc"])
}

@Test @MainActor func togglingFilterInOneProjectUpdatesSiblingProjectAndSettingsAndPersists() {
    let defaults = TestUserDefaults.fresh()
    let settings = SettingsStore(defaults: defaults)

    let first = ProjectModel.fixture(
        resources: [
            makeResource(name: "ok-a", group: "a", health: .ok, order: 1),
            makeResource(name: "off-a", group: "a", health: .disabled, order: 2),
        ],
        settings: settings
    )
    let second = ProjectModel.fixture(
        resources: [
            makeResource(name: "ok-b", group: "b", health: .ok, order: 1),
            makeResource(name: "off-b", group: "b", health: .disabled, order: 2),
        ],
        settings: settings
    )

    first.filter.showDisabled = true
    #expect(second.filter.showDisabled == true)
    #expect(second.visibleGroups.flatMap(\.resources).map(\.name) == ["ok-b", "off-b"])
    #expect(settings.showDisabled == true)

    // Changing SettingsStore directly (e.g. from SettingsView) updates both windows.
    settings.alertsOnTop = true
    #expect(first.filter.alertsOnTop == true)
    #expect(second.filter.alertsOnTop == true)

    // Persists across relaunch (brand-new SettingsStore reading same UserDefaults).
    let reloadedSettings = SettingsStore(defaults: defaults)
    let reopened = ProjectModel.fixture(
        resources: [makeResource(name: "off-c", group: "c", health: .disabled, order: 1)],
        settings: reloadedSettings
    )
    #expect(reopened.filter.showDisabled == true)
    #expect(reopened.filter.alertsOnTop == true)
    #expect(reopened.visibleGroups.flatMap(\.resources).map(\.name) == ["off-c"])
}

@Test @MainActor func alertsOnTopFloatsAlertingGroupsAndResourcesWithinGroupsStably() {
    let settings = SettingsStore(defaults: TestUserDefaults.fresh())
    let model = ProjectModel.fixture(
        resources: [
            makeResource(name: "a-ok-1", group: "alpha", health: .ok, order: 1),
            makeResource(name: "a-ok-2", group: "alpha", health: .ok, order: 2),
            makeResource(name: "b-ok-1", group: "beta", health: .ok, order: 3),
            makeResource(name: "b-err-1", group: "beta", health: .error, order: 4),
            makeResource(name: "b-ok-2", group: "beta", health: .ok, order: 5),
            makeResource(name: "b-err-2", group: "beta", health: .error, order: 6),
            makeResource(name: "g-ok-1", group: "gamma", health: .ok, order: 7),
            makeResource(name: "z-err-1", group: "zeta", health: .error, order: 8),
        ],
        settings: settings
    )

    #expect(model.visibleGroups.map(\.name) == ["alpha", "beta", "gamma", "zeta"])
    #expect(model.visibleGroups[1].resources.map(\.name) == ["b-ok-1", "b-err-1", "b-ok-2", "b-err-2"])

    settings.alertsOnTop = true

    // Alerting groups ("beta", "zeta") float ahead of healthy groups ("alpha", "gamma"),
    // preserving relative order in both bands.
    #expect(model.visibleGroups.map(\.name) == ["beta", "zeta", "alpha", "gamma"])
    // Within "beta", failing resources float ahead of healthy ones, preserving tilt order in both bands.
    #expect(model.visibleGroups[0].resources.map(\.name) == ["b-err-1", "b-err-2", "b-ok-1", "b-ok-2"])

    // A collapsed alerting group still floats to the top because its summary retains its error count.
    model.toggleCollapse("zeta")
    #expect(model.visibleGroups.map(\.name) == ["beta", "zeta", "alpha", "gamma"])
    #expect(model.visibleGroups[1].resources.isEmpty)
    #expect(model.visibleGroups[1].summary.error == 1)
}

@Test @MainActor func savedLayoutWithFalseTogglesDoesNotOverrideTrueSettingsOnRestore() {
    let defaults = TestUserDefaults.fresh()
    let settings = SettingsStore(defaults: defaults)
    settings.showDisabled = true
    settings.alertsOnTop = true

    // Stale per-project layout persisted while both toggles were off.
    let staleLayout = ProjectLayout(
        filter: ResourceFilter(query: "api", alertsOnTop: false, showDisabled: false)
    )
    staleLayout.save(tiltfilePath: "/fixture/Tiltfile", to: defaults)

    // Mirrors ProjectWindowController.init + applyPersistedLayout(_:).
    let model = ProjectModel.fixture(
        resources: [
            makeResource(name: "api-ok", group: "a", health: .ok, order: 1),
            makeResource(name: "api-disabled", group: "a", health: .disabled, order: 2),
            makeResource(name: "api-err", group: "z", health: .error, order: 3),
        ],
        settings: settings
    )
    let loaded = ProjectLayout.load(tiltfilePath: "/fixture/Tiltfile", from: defaults)
    model.filter = loaded.filter

    #expect(model.filter.query == "api")
    #expect(model.filter.showDisabled == true)
    #expect(model.filter.alertsOnTop == true)
    #expect(settings.showDisabled == true)
    #expect(settings.alertsOnTop == true)
    #expect(model.visibleGroups.map(\.name) == ["z", "a"])
    #expect(model.visibleGroups.flatMap(\.resources).map(\.name) == ["api-err", "api-ok", "api-disabled"])
}
