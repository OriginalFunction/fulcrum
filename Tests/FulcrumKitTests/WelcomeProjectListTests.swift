import Foundation
import Testing
@testable import FulcrumKit

private func recentProject(
    id: String = "port-10350",
    displayName: String = "northwind",
    lastPort: Int = 10350,
    tiltfilePath: String? = "/tmp/northwind/Tiltfile"
) -> RecentProject {
    RecentProject(
        id: id,
        displayName: displayName,
        lastPort: lastPort,
        lastSeen: Date(timeIntervalSince1970: 1_000),
        tiltfilePath: tiltfilePath
    )
}

private func build(
    _ recents: [RecentProject],
    aliases: InstanceAliases = InstanceAliases(),
    isAttached: @escaping (String) -> Bool = { _ in false },
    health: @escaping (String) -> ResourceHealth? = { _ in nil },
    fileExists: @escaping (String) -> Bool = { _ in true }
) -> [WelcomeProjectRow] {
    WelcomeProjectList.build(
        recents: recents,
        aliases: aliases,
        isAttached: isAttached,
        health: health,
        fileExists: fileExists
    )
}

// MARK: - Composition: recents drives the list, ProjectStore only annotates it

@Test @MainActor func aProjectProjectStoreHasNeverAttachedStillAppearsInTheList() {
    // The design fact this pins down: the welcome list is built by iterating
    // RECENTS and asking ProjectStore about each entry, not the other way
    // round. `isAttached` here always answers false — standing in for a
    // ProjectStore that has never synced this path at all — and the row must
    // still be there.
    let rows = build([recentProject()], isAttached: { _ in false })
    #expect(rows.count == 1)
    #expect(rows.first?.isRunning == false)
}

@Test @MainActor func aRecentEntryWithNoResolvedTiltfilePathStillAppears() {
    // `.unlinked` — an entry Fulcrum saw before it tracked tiltfilePath, or
    // one whose session never resolved one. Must not be dropped.
    let rows = build([recentProject(tiltfilePath: nil)])
    #expect(rows.count == 1)
    #expect(rows.first?.tiltfilePath == nil)
    #expect(rows.first?.isRunning == false)
}

@Test @MainActor func aProjectAttachedInProjectStoreShowsAsRunning() {
    let rows = build([recentProject(tiltfilePath: "/tmp/northwind/Tiltfile")],
                      isAttached: { $0 == "/tmp/northwind/Tiltfile" })
    #expect(rows.first?.isRunning == true)
}

// Mutation this catches: swapping `isAttached` to always return `true`
// regardless of path would make this pass along with the one above, but
// this one alone proves the path is actually threaded through rather than
// ignored — it's the one row `isAttached` must answer false for.
@Test @MainActor func onlyTheMatchingPathIsMarkedRunningAmongSeveralRecents() {
    let rows = build(
        [
            recentProject(id: "port-1", lastPort: 1, tiltfilePath: "/a/Tiltfile"),
            recentProject(id: "port-2", lastPort: 2, tiltfilePath: "/b/Tiltfile")
        ],
        isAttached: { $0 == "/b/Tiltfile" }
    )
    #expect(rows.first { $0.id == "port-1" }?.isRunning == false)
    #expect(rows.first { $0.id == "port-2" }?.isRunning == true)
}

@Test @MainActor func aRunningRowCarriesTheAttachedInstancesHealth() {
    let rows = build(
        [recentProject(tiltfilePath: "/tmp/northwind/Tiltfile")],
        isAttached: { _ in true },
        health: { _ in .error }
    )
    #expect(rows.first?.health == .error)
}

@Test @MainActor func aStoppedRowCarriesNoHealth() {
    let rows = build([recentProject()], isAttached: { _ in false }, health: { _ in .error })
    #expect(rows.first?.health == nil)
}

// MARK: - Titles: alias precedence

@Test @MainActor func anAliasOverridesTheDisplayedTitle() {
    var aliases = InstanceAliases()
    aliases.setAlias("My Project", forTiltfilePath: "/tmp/northwind/Tiltfile")
    let rows = build([recentProject(displayName: "northwind")], aliases: aliases)
    #expect(rows.first?.title == "My Project")
}

@Test @MainActor func withNoAliasTheRecentsDisplayNameIsShown() {
    let rows = build([recentProject(displayName: "northwind")])
    #expect(rows.first?.title == "northwind")
}

// MARK: - Link state

@Test @MainActor func aRecordedPathThatNoLongerExistsIsBroken() {
    let rows = build([recentProject(tiltfilePath: "/gone/Tiltfile")], fileExists: { _ in false })
    #expect(rows.first?.isBroken == true)
    #expect(rows.first?.brokenReason != nil)
}

@Test @MainActor func anUnlinkedEntryIsNotFlaggedAsBroken() {
    // See TiltfileLinkState's doc comment: no recorded path is a gap, not a
    // fault, and must not earn the broken indicator.
    let rows = build([recentProject(tiltfilePath: nil)])
    #expect(rows.first?.isBroken == false)
}

// MARK: - Restart availability
//
// Ported from the retired `SidebarItemTests` (Task 16 deleted `SidebarItem`
// itself but not its test coverage — this is that coverage, re-checked
// against `WelcomeProjectRow`'s actual behaviour rather than resurrected
// verbatim).

@Test @MainActor func aStoppedProjectWithAKnownPathCanBeStarted() {
    let rows = build([recentProject(tiltfilePath: "/tmp/northwind/Tiltfile")], fileExists: { _ in true })
    #expect(rows.first?.canRestart == true)
    #expect(rows.first?.restartUnavailableReason == nil)
}

/// Recents persisted before `tiltfilePath` existed decode with `nil` there
/// (see `RecentProject.init(from:)`) — `recentProject(tiltfilePath: nil)`
/// reproduces exactly that shape: `.unlinked`, not `.broken`. Nothing is
/// wrong with the project, but Start must still be disabled and explain why.
@Test @MainActor func aStoppedProjectWithNoKnownPathCannotBeStarted() {
    let rows = build([recentProject(tiltfilePath: nil)])
    #expect(rows.first?.canRestart == false)
    #expect(rows.first?.restartUnavailableReason == TiltfileLinkState.unlinkedReason)
}

/// Guards against a mutation that ignores `isRunning` and only checks
/// `linkState`: a running project must never offer "Start" even when its
/// Tiltfile path is known and present on disk — restarting a live instance
/// isn't this action's job, so `isRunning` must win over `.linked`.
@Test @MainActor func aRunningProjectCanNeverBeRestarted() {
    let rows = build(
        [recentProject(tiltfilePath: "/tmp/northwind/Tiltfile")],
        isAttached: { _ in true },
        fileExists: { _ in true }
    )
    #expect(rows.first?.isRunning == true)
    #expect(rows.first?.canRestart == false)
    #expect(rows.first?.restartUnavailableReason == "This project is already running.")
}

/// `canRestart` is defined in terms of `restartUnavailableReason`
/// (`restartUnavailableReason == nil`) rather than as an independently
/// computed boolean, so the Start button's enabled state and its tooltip
/// cannot drift apart. This pins that agreement across every
/// (isRunning, linkState) combination the welcome list can produce — one
/// assertion comparing the two, not two assertions checking each in
/// isolation, which would miss the exact drift this guards against.
@Test @MainActor func theStartTooltipAndTheIndicatorAlwaysAgree() {
    let states: [TiltfileLinkState] = [
        .linked(path: "/a/Tiltfile"),
        .unlinked,
        .broken(path: "/a/Tiltfile")
    ]
    for isRunning in [true, false] {
        for state in states {
            let row = WelcomeProjectRow(
                id: "row", title: "p", tiltfilePath: state.path,
                isRunning: isRunning, health: nil, linkState: state
            )
            #expect(
                row.canRestart == (row.restartUnavailableReason == nil),
                "isRunning=\(isRunning) state=\(state)"
            )
        }
    }
}

// MARK: - Search filtering

@Test @MainActor func searchNarrowsByTitle() {
    let rows = [
        WelcomeProjectRow(id: "a", title: "northwind", tiltfilePath: "/a/Tiltfile", isRunning: false, health: nil, linkState: .linked(path: "/a/Tiltfile")),
        WelcomeProjectRow(id: "b", title: "southwind", tiltfilePath: "/b/Tiltfile", isRunning: false, health: nil, linkState: .linked(path: "/b/Tiltfile"))
    ]
    let filtered = WelcomeProjectList.filter(rows, matching: "north")
    #expect(filtered.map(\.id) == ["a"])
}

@Test @MainActor func searchNarrowsByTiltfilePathEvenWhenTheTitleDoesNotMatch() {
    let rows = [
        WelcomeProjectRow(id: "a", title: "alpha", tiltfilePath: "/Users/dev/northwind/Tiltfile", isRunning: false, health: nil, linkState: .linked(path: "/Users/dev/northwind/Tiltfile")),
        WelcomeProjectRow(id: "b", title: "beta", tiltfilePath: "/Users/dev/other/Tiltfile", isRunning: false, health: nil, linkState: .linked(path: "/Users/dev/other/Tiltfile"))
    ]
    let filtered = WelcomeProjectList.filter(rows, matching: "northwind")
    #expect(filtered.map(\.id) == ["a"])
}

@Test @MainActor func searchIsCaseInsensitive() {
    let rows = [
        WelcomeProjectRow(id: "a", title: "NorthWind", tiltfilePath: nil, isRunning: false, health: nil, linkState: .unlinked)
    ]
    #expect(WelcomeProjectList.filter(rows, matching: "northwind").count == 1)
}

@Test @MainActor func anEmptyQueryReturnsEveryRowUnfiltered() {
    let rows = [
        WelcomeProjectRow(id: "a", title: "alpha", tiltfilePath: nil, isRunning: false, health: nil, linkState: .unlinked),
        WelcomeProjectRow(id: "b", title: "beta", tiltfilePath: nil, isRunning: false, health: nil, linkState: .unlinked)
    ]
    #expect(WelcomeProjectList.filter(rows, matching: "").count == 2)
}

@Test @MainActor func aWhitespaceOnlyQueryReturnsEveryRowUnfiltered() {
    let rows = [
        WelcomeProjectRow(id: "a", title: "alpha", tiltfilePath: nil, isRunning: false, health: nil, linkState: .unlinked)
    ]
    #expect(WelcomeProjectList.filter(rows, matching: "   ").count == 1)
}

@Test @MainActor func aQueryMatchingNothingReturnsAnEmptyList() {
    let rows = [
        WelcomeProjectRow(id: "a", title: "alpha", tiltfilePath: nil, isRunning: false, health: nil, linkState: .unlinked)
    ]
    #expect(WelcomeProjectList.filter(rows, matching: "zzz").isEmpty)
}
