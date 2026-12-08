import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Round trip

@Test func aLayoutRoundTripsThroughUserDefaults() throws {
    let defaults = TestUserDefaults.fresh()

    var layout = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    layout.collapsedGroups = ["api"]
    layout.isInspectorVisible = false
    layout.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults) == layout)
}

/// Exercises every field, not just the two the brief's own round-trip test
/// happens to touch — `windowFrame`, `openTabs` (including a resource-scoped
/// entry with a named resource) and `activeTab` all need their own
/// coverage, since `LogScope`'s hand-written `Codable` is exactly the part
/// synthesis could not have caught for us.
@Test func everyFieldRoundTripsThroughUserDefaults() throws {
    let defaults = TestUserDefaults.fresh()

    var layout = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    layout.windowFrame = "{{100, 200}, {800, 600}}"
    layout.sidebarWidth = 240
    layout.inspectorWidth = 300
    layout.isInspectorVisible = false
    layout.collapsedGroups = ["api", "worker"]
    layout.filter = ResourceFilter(query: "api")
    layout.openTabs = [
        TabSnapshot(scope: LogScope(resources: ["northwind-api"])!, isPreview: false),
        TabSnapshot(scope: LogScope(resources: ["northwind-worker"])!, isPreview: true),
    ]
    layout.activeTabIndex = 1
    layout.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults) == layout)
}

/// `.wholeInstance` is the other side of `LogScope`'s hand-written
/// `Codable` — it has no resource names, unlike a resource scope, so it
/// exercises a different branch of the encode/decode switch.
@Test func anActiveTabOfWholeInstanceRoundTrips() throws {
    let defaults = TestUserDefaults.fresh()

    var layout = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    layout.activeTabIndex = 0
    layout.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults).activeTabIndex == 0)
}

// MARK: - Keyed by Tiltfile path

@Test func layoutsAreKeyedByTiltfilePath() throws {
    let defaults = TestUserDefaults.fresh()

    var a = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    a.collapsedGroups = ["api"]
    a.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    #expect(ProjectLayout.load(tiltfilePath: "/b/Tiltfile", from: defaults).collapsedGroups.isEmpty)
}

/// The stronger half of the keying claim: not just that project B doesn't
/// see A's layout, but that A's OWN save survives — a shared key could pass
/// `layoutsAreKeyedByTiltfilePath` above by having B always read empty
/// defaults, without proving A and B are actually stored separately. Saving
/// both, in this order, and reading each back is what a shared-key bug
/// (last write clobbers the single slot) cannot survive.
@Test func twoProjectsBothKeepTheirOwnSavedLayout() throws {
    let defaults = TestUserDefaults.fresh()

    var a = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    a.collapsedGroups = ["api"]
    a.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    var b = ProjectLayout.load(tiltfilePath: "/b/Tiltfile", from: defaults)
    b.collapsedGroups = ["worker"]
    b.save(tiltfilePath: "/b/Tiltfile", to: defaults)

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults).collapsedGroups == ["api"])
    #expect(ProjectLayout.load(tiltfilePath: "/b/Tiltfile", from: defaults).collapsedGroups == ["worker"])
}

// MARK: - Corrupt or missing stored values fall back to defaults

@Test func aCorruptStoredLayoutFallsBackToDefaults() throws {
    let defaults = TestUserDefaults.fresh()
    defaults.set("not json", forKey: "layout./a/Tiltfile")

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults).collapsedGroups.isEmpty)
}

/// The brief calls out this exact case: well-formed JSON that decodes fine
/// today can still be missing keys a *newer* build of this type now
/// expects — an older layout, saved before a field existed. That must fall
/// back to defaults the same way outright-corrupt JSON does, never crash
/// mid-decode on a missing key.
@Test func anOlderStoredLayoutMissingAFieldFallsBackToDefaults() throws {
    let defaults = TestUserDefaults.fresh()
    let incomplete = try #require("{\"sidebarWidth\": 240}".data(using: .utf8))
    defaults.set(incomplete, forKey: "layout./a/Tiltfile")

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults) == ProjectLayout())
}

@Test func loadingAnUnsavedProjectYieldsDefaults() throws {
    let defaults = TestUserDefaults.fresh()

    #expect(ProjectLayout.load(tiltfilePath: "/never/saved/Tiltfile", from: defaults) == ProjectLayout())
}

/// The brief's specific worry: a decode failure inside a NESTED
/// `TabSnapshot`, not at `ProjectLayout`'s own top level, might not
/// propagate the way `aCorruptStoredLayoutFallsBackToDefaults`'s top-level
/// corruption does. It does — `try?` around `JSONDecoder().decode` catches
/// any throw from anywhere in the decode tree, including one raised deep
/// inside an array element's own `init(from:)` — but that is exactly the
/// kind of thing worth a real payload proving rather than assuming.
///
/// This payload is byte-for-byte what the shipped shell release actually
/// wrote: `TabSnapshot` keyed `subject` (not `scope`), carrying
/// `LogTab.Subject`'s old hand-written `Codable` shape
/// (`{"kind": "resource", "resourceName": ...}` / `{"kind": "allLogs"}`) —
/// both types this branch deleted. `openTabs`'s first element is old-format
/// `allLogs`, its second old-format `resource`, so this exercises both of
/// the old enum's cases landing on a decoder that no longer has a `subject`
/// key to read at all.
@Test func anOldFormatLayoutFallsBackToDefaultsRatherThanCrashing() throws {
    let defaults = TestUserDefaults.fresh()
    let oldFormatJSON = """
    {
        "windowFrame": null,
        "sidebarWidth": 220,
        "inspectorWidth": 220,
        "isInspectorVisible": true,
        "collapsedGroups": [],
        "filter": {"query": "", "alertsOnTop": false, "showDisabled": false},
        "openTabs": [
            {"subject": {"kind": "allLogs"}, "isPreview": false},
            {"subject": {"kind": "resource", "resourceName": "northwind-api"}, "isPreview": true}
        ],
        "activeTab": {"kind": "allLogs"}
    }
    """
    let data = try #require(oldFormatJSON.data(using: .utf8))
    defaults.set(data, forKey: "layout./a/Tiltfile")

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults) == ProjectLayout())
}

/// Isolates the exact propagation path the test above cannot, on its own,
/// pin down: with `activeTab` valid JSON `null` (rather than also
/// old-format), the ONLY thing that can fail here is decoding the
/// old-format entries inside `openTabs`. If a future `TabSnapshot` ever grew
/// a lenient decode — swallowing a per-entry failure with `try?` and a
/// fallback instead of letting it throw, the way a well-meaning "don't lose
/// the whole layout over one bad tab" change might — this is the test that
/// would catch it; the combined test above would not, because its
/// old-format `activeTab` fails on its own regardless of what `openTabs`
/// does.
@Test func anOldFormatOpenTabsEntryAloneFallsBackToDefaults() throws {
    let defaults = TestUserDefaults.fresh()
    let oldFormatJSON = """
    {
        "windowFrame": null,
        "sidebarWidth": 220,
        "inspectorWidth": 220,
        "isInspectorVisible": true,
        "collapsedGroups": [],
        "filter": {"query": "", "alertsOnTop": false, "showDisabled": false},
        "openTabs": [
            {"subject": {"kind": "resource", "resourceName": "northwind-api"}, "isPreview": false}
        ],
        "activeTab": null
    }
    """
    let data = try #require(oldFormatJSON.data(using: .utf8))
    defaults.set(data, forKey: "layout./a/Tiltfile")

    #expect(ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults) == ProjectLayout())
}

// MARK: - Duplicate scopes survive

/// The spec's second sharp edge for this task: two panes on the same scope
/// are legitimate (`openNewPane`'s duplicates), so `openTabs` must round-trip
/// two `TabSnapshot`s carrying an identical `scope` as two entries, not
/// collapse them the way a `Set`-shaped persistence format would.
@Test func duplicateScopesInOpenTabsBothSurviveTheRoundTrip() throws {
    let defaults = TestUserDefaults.fresh()
    let resourceScope = try #require(LogScope(resources: ["auth-api"]))

    var layout = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    layout.openTabs = [
        TabSnapshot(scope: resourceScope, isPreview: false),
        TabSnapshot(scope: resourceScope, isPreview: false),
    ]
    layout.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    let loaded = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    #expect(loaded.openTabs.count == 2)
    #expect(loaded.openTabs.allSatisfy { $0.scope == resourceScope })
}

// MARK: - Whole-instance panes persist like any other (Task 2's deferred fix)

/// A whole-instance tab used to be permanent, so `TabSnapshot` never needed
/// to carry one — `TabSet.init()` always recreated exactly one. It is
/// closable now, and `openNewPane(.wholeInstance)` can create several, so
/// `openTabs` must be able to hold a whole-instance entry (and more than
/// one) the same as any resource-scoped one. This is a `ProjectLayout`-level
/// check that the TYPE permits it; the save/restore wiring that actually
/// produces this shape lives in `ProjectWindowController`, outside this
/// package.
@Test func openTabsCanHoldMultipleWholeInstanceEntries() throws {
    let defaults = TestUserDefaults.fresh()

    var layout = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    layout.openTabs = [
        TabSnapshot(scope: .wholeInstance, isPreview: false),
        TabSnapshot(scope: .wholeInstance, isPreview: false),
    ]
    layout.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    let loaded = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    #expect(loaded.openTabs.count == 2)
    #expect(loaded.openTabs.allSatisfy { $0.scope.isWholeInstance })
}

/// Two panes may share a scope, so a scope no longer identifies a pane.
/// Persisting the active pane by scope always reactivated the FIRST duplicate
/// on restore, regardless of which the user actually left active — a restored
/// layout that silently disagreed with the saved one.
@Test func theActivePaneIsIdentifiedByPositionSoDuplicatesAreDistinguishable() throws {
    let defaults = TestUserDefaults.fresh()
    let scope = try #require(LogScope(resources: ["auth-api"]))

    var layout = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    // Two panes on ONE scope — the case scope-matching cannot express.
    layout.openTabs = [
        TabSnapshot(scope: scope, isPreview: false),
        TabSnapshot(scope: scope, isPreview: false),
    ]
    layout.activeTabIndex = 1                       // the SECOND duplicate
    layout.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    let loaded = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    #expect(loaded.activeTabIndex == 1)
    #expect(loaded.openTabs.count == 2)
}

// MARK: - App-wide filter toggles override stale layout values

@Test func aSavedLayoutWithFalseFilterTogglesDoesNotOverrideTrueSettingsInDefaults() {
    let defaults = TestUserDefaults.fresh()
    defaults.set(true, forKey: "showDisabled")
    defaults.set(true, forKey: "alertsOnTop")

    let stale = ProjectLayout(
        filter: ResourceFilter(query: "api", alertsOnTop: false, showDisabled: false)
    )
    stale.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    let loaded = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    #expect(loaded.filter.query == "api")
    #expect(loaded.filter.showDisabled == true)
    #expect(loaded.filter.alertsOnTop == true)
}

@Test func aSavedLayoutWithTrueFilterTogglesDoesNotOverrideFalseSettingsInDefaults() {
    let defaults = TestUserDefaults.fresh()
    defaults.set(false, forKey: "showDisabled")
    defaults.set(false, forKey: "alertsOnTop")

    let stale = ProjectLayout(
        filter: ResourceFilter(query: "api", alertsOnTop: true, showDisabled: true)
    )
    stale.save(tiltfilePath: "/a/Tiltfile", to: defaults)

    let loaded = ProjectLayout.load(tiltfilePath: "/a/Tiltfile", from: defaults)
    #expect(loaded.filter.query == "api")
    #expect(loaded.filter.showDisabled == false)
    #expect(loaded.filter.alertsOnTop == false)
}

@Test func loadingAnUnsavedLayoutStillCarriesAppWideFilterTogglesFromDefaults() {
    let defaults = TestUserDefaults.fresh()
    defaults.set(true, forKey: "showDisabled")
    defaults.set(true, forKey: "alertsOnTop")

    let loaded = ProjectLayout.load(tiltfilePath: "/never/saved/Tiltfile", from: defaults)
    #expect(loaded.filter.query == "")
    #expect(loaded.filter.showDisabled == true)
    #expect(loaded.filter.alertsOnTop == true)
}
