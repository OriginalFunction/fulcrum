import Testing
@testable import FulcrumKit

private func resource(update: String?, runtime: String?, disabled: Bool = false) -> UIResource {
    UIResource(
        metadata: .init(name: "r", resourceVersion: "1"),
        status: .init(
            updateStatus: update,
            runtimeStatus: runtime,
            disableStatus: disabled ? .init(state: "Disabled") : .init(state: "Enabled"),
            buildHistory: nil,
            pendingBuildSince: nil,
            order: 1
        )
    )
}

@Test func errorInEitherChannelIsError() {
    #expect(Resource(uiResource: resource(update: "error", runtime: "ok")).health == .error)
    #expect(Resource(uiResource: resource(update: "ok", runtime: "error")).health == .error)
}

@Test func inProgressUpdateIsBuilding() {
    #expect(Resource(uiResource: resource(update: "in_progress", runtime: "ok")).health == .building)
}

@Test func pendingInEitherChannelIsPending() {
    #expect(Resource(uiResource: resource(update: "pending", runtime: "ok")).health == .pending)
    #expect(Resource(uiResource: resource(update: "ok", runtime: "pending")).health == .pending)
}

@Test func healthyResourceIsOK() {
    #expect(Resource(uiResource: resource(update: "ok", runtime: "ok")).health == .ok)
    #expect(Resource(uiResource: resource(update: "ok", runtime: "not_applicable")).health == .ok)
    #expect(Resource(uiResource: resource(update: "not_applicable", runtime: "ok")).health == .ok)
}

@Test func disabledOverridesEverythingIncludingError() {
    let disabled = Resource(uiResource: resource(update: "error", runtime: "error", disabled: true))
    #expect(disabled.health == .disabled)
    #expect(disabled.isDisabled)
}

@Test func errorOutranksBuildingWhichOutranksPending() {
    #expect(ResourceHealth.error > .building)
    #expect(ResourceHealth.building > .pending)
    #expect(ResourceHealth.pending > .ok)
    #expect(ResourceHealth.ok > .disabled)
}

@Test func worstOfACollectionIsTheMaximum() {
    let healths: [ResourceHealth] = [.ok, .building, .ok]
    #expect(healths.max() == .building)
}

@Test func missingStatusIsTreatedAsPending() {
    let bare = UIResource(metadata: .init(name: "bare", resourceVersion: nil), status: nil)
    #expect(Resource(uiResource: bare).health == .pending)
}

@Test func unassessedUpdateStatusIsPending() {
    #expect(Resource(uiResource: resource(update: "none", runtime: "ok")).health == .pending)
}

@Test func unassessedRuntimeStatusIsPending() {
    #expect(Resource(uiResource: resource(update: "ok", runtime: "unknown")).health == .pending)
    #expect(Resource(uiResource: resource(update: "ok", runtime: "none")).health == .pending)
}

@Test func notApplicableStaysOK() {
    #expect(Resource(uiResource: resource(update: "not_applicable", runtime: "ok")).health == .ok)
    #expect(Resource(uiResource: resource(update: "ok", runtime: "not_applicable")).health == .ok)
}

@Test func errorBeatsUnassessedRuntime() {
    #expect(Resource(uiResource: resource(update: "error", runtime: "unknown")).health == .error)
}

@Test func eachHealthCaseHasItsOwnLabel() {
    #expect(ResourceHealth.error.label == "error")
    #expect(ResourceHealth.building.label == "building")
    #expect(ResourceHealth.pending.label == "pending")
    #expect(ResourceHealth.ok.label == "healthy")
    #expect(ResourceHealth.disabled.label == "disabled")
}

@Test func aResourcesStatusLabelDescribesItsOwnHealth() {
    let error = Resource(uiResource: resource(update: "error", runtime: "ok"))
    #expect(error.statusLabel == "error")

    let healthy = Resource(uiResource: resource(update: "ok", runtime: "ok"))
    #expect(healthy.statusLabel == "healthy")
}

// MARK: - healthMap(from:) / health(forResourceNamed:in:)
//
// Formerly `DashboardModel.healthMap(from:)` / `DashboardModel.health(forResourceNamed:in:)`,
// tested in `DashboardModelTests.swift`. Relocated onto `ResourceHealth`
// itself in Task 16, when the shared dashboard that owned them was retired
// but `LogPaneView`'s per-line health lookup (a SURVIVING file) still called
// the second one — a pure map lookup belongs on neither a per-project nor a
// per-window model, so these tests moved here with the functions rather than
// being deleted alongside their old home.

@Test func healthMapToleratesDuplicateResourceNames() {
    let map = ResourceHealth.healthMap(from: [res("ai-api", health: .error), res("ai-api", health: .ok)])
    #expect(map["ai-api"] == .ok)
}

@Test func healthForResourceNamedLooksUpAKnownResourcesHealth() {
    let map: [String: ResourceHealth] = ["ai-api": .error, "ai-redis": .ok]
    #expect(ResourceHealth.health(forResourceNamed: "ai-api", in: map) == .error)
    #expect(ResourceHealth.health(forResourceNamed: "ai-redis", in: map) == .ok)
}

@Test func healthForResourceNamedIsNilForTiltLevelLines() {
    // "" is a tilt-level message's resource, not any resource's own name —
    // it must never resolve to a colour, even in the unrealistic case where
    // the map itself somehow holds an entry for "". A test that merely left
    // "" absent from the map would pass on an implementation that forgot the
    // explicit guard entirely (plain dictionary lookup already returns nil
    // for an absent key), so this deliberately puts "" -> .ok in the map and
    // asserts the lookup still refuses to return it.
    let map: [String: ResourceHealth] = ["": .ok, "ai-api": .ok]
    #expect(ResourceHealth.health(forResourceNamed: "", in: map) == nil)
}

@Test func healthForResourceNamedIsNilForAnUnknownResource() {
    // Evicted, renamed, or a line that arrived before the resource list did
    // — none of those should crash or default to healthy.
    let map: [String: ResourceHealth] = ["ai-api": .ok]
    #expect(ResourceHealth.health(forResourceNamed: "does-not-exist", in: map) == nil)
}
