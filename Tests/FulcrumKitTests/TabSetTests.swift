import Foundation
import Testing
@testable import FulcrumKit

/// A single-resource scope, force-unwrapped — every name literal in this
/// file is non-empty, so the only failure mode `LogScope.init?(resources:)`
/// has (an empty set) never applies here. Local to this file rather than a
/// shared fixture, per this repo's "one small builder per test file"
/// convention.
private func scope(_ name: String) -> LogScope {
    LogScope(resources: [name])!
}

// MARK: - Preview reuse

@Test @MainActor func aSecondSingleClickReplacesThePreviewTabRatherThanAddingOne() {
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: false)
    set.open(scope("contoso-auth"), pinned: false)

    #expect(set.tabs.count == 2)                       // All Logs + one preview
    #expect(set.tabs.last?.scope == scope("contoso-auth"))
    #expect(set.tabs.last?.isPreview == true)
}

@Test @MainActor func pinningKeepsTheTabWhenTheNextResourceIsPreviewed() {
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: true)
    set.open(scope("contoso-auth"), pinned: false)

    #expect(set.tabs.count == 3)
    #expect(set.tabs.map(\.scope).contains(scope("northwind-api")))
}

// MARK: - Every tab is closable, All Logs included

@Test @MainActor func allLogsTabClosesLikeAnyOtherTab() {
    let set = TabSet()
    let allLogs = set.tabs[0]
    set.open(scope("northwind-api"), pinned: true)

    set.close(allLogs.id)

    #expect(!set.tabs.contains { $0.id == allLogs.id })
    #expect(set.tabs.map(\.scope) == [scope("northwind-api")])
}

// MARK: - openNewPane always appends, even onto an already-open scope

@Test @MainActor func openNewPaneAppendsADuplicateEvenWhenOneAlreadyShowsThatScope() throws {
    let set = TabSet()
    let resourceScope = try #require(LogScope(resources: ["auth-api"]))
    set.open(resourceScope, pinned: true)
    set.openNewPane(resourceScope)
    #expect(set.tabs.filter { $0.scope == resourceScope }.count == 2)
}

@Test @MainActor func openNewPaneAppendsRatherThanActivatingAnExistingPreviewTab() {
    // Distinguishing behaviour from `open(_:pinned:)`: a preview tab already
    // open elsewhere must not be reused or replaced by `openNewPane`.
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: false)
    let previewCountBefore = set.tabs.count

    set.openNewPane(scope("northwind-api"))

    #expect(set.tabs.count == previewCountBefore + 1)
}

@Test @MainActor func openNewPaneCreatesAPinnedTabAndActivatesIt() throws {
    let set = TabSet()
    set.openNewPane(scope("northwind-api"))

    let created = try #require(set.tabs.last)
    #expect(created.isPreview == false)
    #expect(set.activeID == created.id)
}

// MARK: - Vanished resources go inert, they do not close

@Test @MainActor func aResourceDisappearingLeavesItsTabOpenButUnavailable() throws {
    let set = TabSet()
    set.open(scope("northwind-worker"), pinned: true)

    set.reconcile(availableResources: ["northwind-api"])
    let tab = try #require(set.tabs.first { $0.scope == scope("northwind-worker") })
    #expect(tab.isAvailable == false)

    set.reconcile(availableResources: ["northwind-api", "northwind-worker"])
    let back = try #require(set.tabs.first { $0.scope == scope("northwind-worker") })
    #expect(back.isAvailable == true)
}

@Test @MainActor func reconcileNeverClosesAnUnavailableTab() {
    // The load-bearing rule of this task: a tab whose resource disappears
    // must not close. This asserts the tab count itself, distinct from
    // `aResourceDisappearingLeavesItsTabOpenButUnavailable`'s assertion about
    // `isAvailable` — a mutation that removed unavailable tabs would still
    // leave that other test's `isAvailable` check moot (the tab wouldn't
    // exist to query), but this one catches the count directly.
    let set = TabSet()
    set.open(scope("northwind-worker"), pinned: true)
    #expect(set.tabs.count == 2)

    set.reconcile(availableResources: [])
    #expect(set.tabs.count == 2)
}

// MARK: - A multi-resource pane is available while ANY of its resources exists

@Test @MainActor func aMultiResourcePaneStaysAvailableWhileAnyOfItsResourcesExists() throws {
    let set = TabSet()
    let multi = try #require(LogScope(resources: ["a", "b"]))
    set.openNewPane(multi)
    let tabID = try #require(set.tabs.last).id

    // "b" vanishes, "a" survives — the pane still has content to show, so it
    // must stay available.
    set.reconcile(availableResources: ["a"])
    #expect(set.tabs.first { $0.id == tabID }?.isAvailable == true)

    // Now neither resource exists — only then does the pane go inert.
    set.reconcile(availableResources: [])
    #expect(set.tabs.first { $0.id == tabID }?.isAvailable == false)
}

@Test @MainActor func aWholeInstancePaneIsNeverUnavailable() {
    let set = TabSet()
    set.reconcile(availableResources: [])
    #expect(set.tabs[0].isAvailable == true)
}

// MARK: - Resolution 3: closing the active tab activates its left neighbour

@Test @MainActor func closingTheActiveTabActivatesItsLeftNeighbour() {
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: true)
    set.open(scope("contoso-auth"), pinned: true)
    // tabs: [All Logs, northwind-api, contoso-auth], active = contoso-auth
    let activeID = set.activeID
    let middle = set.tabs[1]
    #expect(activeID == set.tabs[2].id)

    set.close(activeID!)

    #expect(set.activeID == middle.id)
    #expect(set.tabs.map(\.scope) == [.wholeInstance, scope("northwind-api")])
}

@Test @MainActor func closingANonActiveTabLeavesTheActiveTabAlone() {
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: true)
    set.open(scope("contoso-auth"), pinned: true)
    // Activate the middle tab, then close the last one.
    let middle = set.tabs[1]
    set.activate(middle.id)
    let last = set.tabs[2]

    set.close(last.id)

    #expect(set.activeID == middle.id)
    #expect(set.tabs.map(\.scope) == [.wholeInstance, scope("northwind-api")])
}

@Test @MainActor func closingTheOnlyOtherTabFallsBackToAllLogs() {
    // All Logs is always leftmost when present, so it's the fallback left
    // neighbour here.
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: true)
    let allLogs = set.tabs[0]
    let onlyTab = set.tabs[1]
    #expect(set.activeID == onlyTab.id)

    set.close(onlyTab.id)

    #expect(set.activeID == allLogs.id)
}

@Test @MainActor func closingTheLastRemainingTabLeavesActiveIDNil() {
    let set = TabSet()
    let onlyTab = set.tabs[0]

    set.close(onlyTab.id)

    #expect(set.tabs.isEmpty)
    #expect(set.activeID == nil)
}

// MARK: - reconcile never touches a whole-instance tab

@Test @MainActor func reconcileNeverMarksAWholeInstanceTabUnavailable() {
    let set = TabSet()
    set.reconcile(availableResources: [])
    #expect(set.tabs.first?.isAvailable == true)

    set.reconcile(availableResources: ["northwind-api"])
    #expect(set.tabs.first?.isAvailable == true)
}

// MARK: - Resolution 5: an unavailable tab keeps its position in the order

@Test @MainActor func anUnavailableTabStaysExactlyWhereItWasInTheOrder() {
    let set = TabSet()
    set.open(scope("northwind-api"), pinned: true)
    set.open(scope("contoso-auth"), pinned: true)
    set.open(scope("fabrikam-worker"), pinned: true)
    let orderBefore = set.tabs.map(\.scope)

    // The middle resource vanishes.
    set.reconcile(availableResources: ["northwind-api", "fabrikam-worker"])

    #expect(set.tabs.map(\.scope) == orderBefore)
    #expect(set.tabs.first { $0.scope == scope("contoso-auth") }?.isAvailable == false)
}

// MARK: - Resolution 6: an unavailable active tab stays active

@Test @MainActor func anActiveTabThatBecomesUnavailableStaysActive() {
    let set = TabSet()
    set.open(scope("northwind-worker"), pinned: true)
    let tabID = set.activeID
    #expect(set.tabs.first { $0.id == tabID }?.scope == scope("northwind-worker"))

    set.reconcile(availableResources: [])

    #expect(set.activeID == tabID)
    #expect(set.tabs.first { $0.id == tabID }?.isAvailable == false)
}

// MARK: - closeOthers

@Test @MainActor func closeOthersClosesEveryOtherTabIncludingAllLogs() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: true)
    set.open(scope("c"), pinned: true)
    let keep = set.tabs.first { $0.scope == scope("b") }!

    set.closeOthers(keep.id)

    #expect(set.tabs.map(\.scope) == [scope("b")])
}

@Test @MainActor func closeOthersInvokedOnAllLogsClosesEveryResourceTab() {
    // All Logs is never itself among "the others" to keep — it is being
    // kept, in this scenario, exactly like any other id could be.
    let set = TabSet()
    for name in ["a", "b", "c", "d", "e"] {
        set.open(scope(name), pinned: true)
    }
    let allLogs = set.tabs[0]
    #expect(set.tabs.count == 6)

    set.closeOthers(allLogs.id)

    #expect(set.tabs.map(\.scope) == [.wholeInstance])
}

@Test @MainActor func closeOthersLeavesActiveTabValidWhenTheActiveTabIsAmongThoseClosed() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: true)
    // tabs: [All Logs, a, b]. Make "a" active, then close every tab except
    // "b" — "a", the active tab, is one of the ones that closes.
    let a = set.tabs.first { $0.scope == scope("a") }!
    let b = set.tabs.first { $0.scope == scope("b") }!
    set.activate(a.id)
    #expect(set.activeID == a.id)

    set.closeOthers(b.id)

    #expect(set.tabs.contains { $0.id == set.activeID })
}

// MARK: - closeToTheRight

@Test @MainActor func closeToTheRightClosesEveryTabAfterTheGivenOne() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: true)
    set.open(scope("c"), pinned: true)
    let a = set.tabs.first { $0.scope == scope("a") }!

    set.closeToTheRight(a.id)

    #expect(set.tabs.map(\.scope) == [.wholeInstance, scope("a")])
}

@Test @MainActor func closeToTheRightOnTheRightmostTabIsANoOp() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: true)
    let before = set.tabs.map(\.scope)
    let b = set.tabs.last!

    set.closeToTheRight(b.id)

    #expect(set.tabs.map(\.scope) == before)
}

@Test @MainActor func closeToTheRightInvokedOnAllLogsClosesEveryResourceTab() {
    // Since All Logs is always leftmost when present, invoking it there
    // means "everything is to the right" — every resource tab closes.
    let set = TabSet()
    for name in ["a", "b", "c", "d", "e"] {
        set.open(scope(name), pinned: true)
    }
    let allLogs = set.tabs[0]

    set.closeToTheRight(allLogs.id)

    #expect(set.tabs.map(\.scope) == [.wholeInstance])
}

@Test @MainActor func closeToTheRightLeavesActiveTabValidWhenTheActiveTabIsAmongThoseClosed() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: true)
    set.open(scope("c"), pinned: true)
    // tabs: [All Logs, a, b, c]. Make "b" active, then close everything to
    // the right of "a" — "b" and "c", including the active one.
    let a = set.tabs.first { $0.scope == scope("a") }!
    let b = set.tabs.first { $0.scope == scope("b") }!
    set.activate(b.id)
    #expect(set.activeID == b.id)

    set.closeToTheRight(a.id)

    #expect(set.tabs.contains { $0.id == set.activeID })
}

// MARK: - closeAll

@Test @MainActor func closeAllEmptiesTheStripCompletely() {
    // The exact scenario this task's brief names: All Logs plus five
    // resource tabs, `closeAll()` now leaves nothing — every tab is
    // closable, so there is no permanent survivor anymore.
    let set = TabSet()
    for name in ["a", "b", "c", "d", "e"] {
        set.open(scope(name), pinned: true)
    }
    #expect(set.tabs.count == 6)

    set.closeAll()

    #expect(set.tabs.isEmpty)
    #expect(set.activeID == nil)
}

@Test @MainActor func closeAllOnAStripWithOnlyOneTabEmptiesIt() {
    let set = TabSet()

    set.closeAll()

    #expect(set.tabs.isEmpty)
    #expect(set.activeID == nil)
}

@Test @MainActor func closeAllOnAnAlreadyEmptyStripIsANoOp() {
    let set = TabSet()
    set.closeAll()

    set.closeAll()

    #expect(set.tabs.isEmpty)
    #expect(set.activeID == nil)
}

// MARK: - pin

@Test @MainActor func pinConvertsAPreviewTabToPinned() {
    let set = TabSet()
    set.open(scope("a"), pinned: false)
    let preview = set.tabs.last!
    #expect(preview.isPreview == true)

    set.pin(preview.id)

    #expect(set.tabs.first { $0.id == preview.id }?.isPreview == false)
}

@Test @MainActor func pinOnAnAlreadyPinnedTabIsANoOp() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: true)
    // Make "a" active, then pin the already-pinned, non-active "b" — nothing
    // should move, including `activeID`.
    let a = set.tabs.first { $0.scope == scope("a") }!
    let b = set.tabs.first { $0.scope == scope("b") }!
    set.activate(a.id)
    let tabsBefore = set.tabs

    set.pin(b.id)

    #expect(set.tabs == tabsBefore)
    #expect(set.activeID == a.id)
}

@Test @MainActor func pinActivatesThePreviewTabItPins() {
    // Documents the delegation to `open(_:pinned:)` this task's brief hints
    // at: pinning a preview tab that is not currently active also activates
    // it, the same side effect a fresh `open(_:pinned: true)` call has.
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: false)
    let a = set.tabs.first { $0.scope == scope("a") }!
    let b = set.tabs.first { $0.scope == scope("b") }!
    set.activate(a.id)
    #expect(set.activeID == a.id)

    set.pin(b.id)

    #expect(set.activeID == b.id)
    #expect(set.tabs.first { $0.id == b.id }?.isPreview == false)
}

// MARK: - restoreTab always appends, even onto an already-restored scope

@Test @MainActor func restoreTabAppendsADuplicateEvenWhenOneAlreadyShowsThatScope() throws {
    // The exact case layout restore must not regress: two persisted panes
    // on the same scope (from `openNewPane`'s duplicates surviving a
    // save/restore round trip) must come back as two tabs, not collapse
    // into one the way `open(_:pinned:)` would.
    let set = TabSet()
    let resourceScope = try #require(LogScope(resources: ["auth-api"]))
    set.restoreTab(resourceScope, isPreview: false)
    set.restoreTab(resourceScope, isPreview: false)
    #expect(set.tabs.filter { $0.scope == resourceScope }.count == 2)
}

@Test @MainActor func restoreTabPreservesIsPreviewRatherThanForcingPinned() throws {
    let set = TabSet()
    let resourceScope = try #require(LogScope(resources: ["auth-api"]))

    set.restoreTab(resourceScope, isPreview: true)

    let restored = try #require(set.tabs.last)
    #expect(restored.isPreview == true)
}

@Test @MainActor func restoreTabActivatesTheTabItAppends() throws {
    let set = TabSet()
    let resourceScope = try #require(LogScope(resources: ["auth-api"]))

    set.restoreTab(resourceScope, isPreview: false)

    #expect(set.activeID == set.tabs.last?.id)
}

// MARK: - Restoring a persisted strip

@Suite("Restoring persisted panes")
@MainActor
struct TabSetRestoreTests {
    /// The case that shipped broken and no test caught, because every other
    /// test seeds snapshots. `openTabs` is empty for a brand-new project AND
    /// for the decode fallback when an older build's layout cannot be read —
    /// so clearing first and restoring nothing would open the window with no
    /// panes at all, rather than the default pane the fallback exists to give.
    @Test func restoringFromAnEmptySetLeavesTheDefaultPaneAlone() throws {
        let set = TabSet()
        let before = set.tabs.map(\.scope)

        set.restore(from: [])

        #expect(set.tabs.map(\.scope) == before)
        #expect(!set.tabs.isEmpty)
        #expect(set.activeID != nil)
    }

    @Test func restoringTwoPanesOnOneScopeKeepsBothRatherThanCollapsingThem() throws {
        let set = TabSet()
        let scope = try #require(LogScope(resources: ["auth-api"]))

        set.restore(from: [(scope, false), (scope, false)])

        #expect(set.tabs.filter { $0.scope == scope }.count == 2)
    }

    @Test func restoringReplacesTheDefaultPaneRatherThanAddingToIt() throws {
        let set = TabSet()
        let scope = try #require(LogScope(resources: ["auth-api"]))

        set.restore(from: [(scope, false)])

        #expect(set.tabs.count == 1)
        #expect(set.tabs.first?.scope == scope)
    }
}

// MARK: - Reordering

@Test @MainActor func movingTabsInBothDirectionsPreservesIdentityAndSelection() throws {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: false)
    let original = set.tabs
    let active = set.activeID

    set.move(original[0].id, to: 2)
    #expect(set.tabs == [original[1], original[2], original[0]])
    #expect(set.activeID == active)

    set.move(original[0].id, to: 0)
    #expect(set.tabs == original)
    #expect(set.activeID == active)
}

@Test @MainActor func invalidTabMovesLeaveTheCollectionUnchanged() {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    let original = set.tabs
    let active = set.activeID
    set.move(UUID(), to: 0)
    set.move(original[0].id, to: -1)
    set.move(original[0].id, to: original.count)
    set.move(original[0].id, to: 0)
    #expect(set.tabs == original)
    #expect(set.activeID == active)
    set.closeAll()
    set.move(original[0].id, to: 0)
    #expect(set.tabs.isEmpty)
    #expect(set.activeID == nil)
}

@Test @MainActor func reorderedTabsRoundTripThroughThePersistedLayout() throws {
    let set = TabSet()
    set.open(scope("a"), pinned: true)
    set.open(scope("b"), pinned: false)
    let active = try #require(set.activeID)
    set.move(active, to: 0)
    let defaults = TestUserDefaults.fresh()
    let layout = ProjectLayout(
        openTabs: set.tabs.map { TabSnapshot(scope: $0.scope, isPreview: $0.isPreview) },
        activeTabIndex: set.tabs.firstIndex { $0.id == active }
    )
    layout.save(tiltfilePath: "/rig/Tiltfile", to: defaults)

    let saved = ProjectLayout.load(tiltfilePath: "/rig/Tiltfile", from: defaults)
    let restored = TabSet()
    restored.restore(from: saved.openTabs.map { ($0.scope, $0.isPreview) })
    restored.activate(restored.tabs[try #require(saved.activeTabIndex)].id)
    #expect(restored.tabs.map(\.scope) == set.tabs.map(\.scope))
    #expect(restored.tabs.map(\.isPreview) == set.tabs.map(\.isPreview))
    #expect(restored.activeID == restored.tabs[0].id)
}
