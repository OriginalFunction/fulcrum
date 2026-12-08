import Foundation
import Testing
@testable import FulcrumKit

@Test func dashboardCountsKeepBuildingSeparateFromOK() {
    let summary = DashboardSummary(resources: ResourceHealth.allCases.flatMap { health in
        (0..<2).map { res("\(health)-\($0)", health: health) }
    })
    #expect(summary.ok == 2)
    #expect(summary.building == 2)
    #expect(summary.pending == 2)
    #expect(summary.failed == 2)
    #expect(summary.disabled == 2)
    #expect(summary.buildingOrPending == 4)
    #expect(summary.accessibilityLabel == "2 OK, 2 building, 2 pending, 2 failed, 2 disabled resources")
}

private func card(_ name: String, running: Bool, failed: Bool = false) -> WelcomeProjectRow {
    WelcomeProjectRow(id: name, title: name, tiltfilePath: nil, isRunning: running,
                      health: failed ? .error : .ok, linkState: .unlinked,
                      summary: running ? DashboardSummary(resources: [res("api", health: failed ? .error : .ok)]) : nil)
}

@Test func dashboardOrderPrioritizesFailuresThenRunningThenNames() {
    let rows = [card("Alpha stopped", running: false), card("Zulu running", running: true),
                card("Zulu failed", running: true, failed: true), card("Alpha running", running: true),
                card("Alpha failed", running: true, failed: true), card("Zulu stopped", running: false)]
    #expect(WelcomeProjectList.ordered(rows).map(\.title) == [
        "Alpha failed", "Zulu failed", "Alpha running", "Zulu running", "Alpha stopped", "Zulu stopped"
    ])
}

@Test func dashboardFailureNamesTruncateAtThreeAndCountOnlyTheRemainder() {
    for count in 0...6 {
        let names = (0..<count).map { "failed-\($0)" }
        let summary = DashboardSummary(resources: names.reversed().map { res($0, health: .error) } + [res("healthy")])
        #expect(summary.visibleFailingNames == Array(names.prefix(3)))
        #expect(summary.moreFailingCount == max(0, count - 3))
    }
}

@Test @MainActor func dashboardIncludesDiscoveryOutsideRecentsAndDeduplicatesKnownPaths() throws {
    let instance = TiltInstance(entry: .init(name: "tilt-10435", port: 10435,
        server: URL(string: "https://localhost:54321")!, certificateAuthorityPEM: Data(), token: "test"))
    let store = InstanceStore(instance: instance)
    let aliases = InstanceAliases()
    var rows = WelcomeProjectList.dashboard(recents: [], stores: [store], aliases: aliases, fileExists: { _ in true })
    #expect(rows.count == 1)
    #expect(rows.first?.port == 10435)
    store.setResolvedTiltfile(path: "/demo/Tiltfile", projectName: "demo")
    store.applyList(.init(metadata: .init(resourceVersion: "1"), items: []))
    let recent = RecentProject(id: "recent", displayName: "old", lastPort: 10434, lastSeen: .now, tiltfilePath: "/demo/Tiltfile")
    rows = WelcomeProjectList.dashboard(recents: [recent], stores: [store], aliases: aliases, fileExists: { _ in true })
    #expect(rows.count == 1)
    #expect(rows.first?.title == "demo")
    #expect(rows.first?.isRunning == true)
}

@Test @MainActor func dashboardUptimeUsesSessionStartAndToleratesMissingTimestamp() throws {
    let json = #"{"items":[{"status":{"tiltfileKey":"/demo/Tiltfile","tiltStartTime":"2026-12-07T12:00:00.123456Z"}}]}"#
    let session = try JSONDecoder().decode(UISessionList.self, from: Data(json.utf8))
    let instance = TiltInstance(entry: .init(name: "tilt-10435", port: 10435,
        server: URL(string: "https://localhost:54321")!, certificateAuthorityPEM: Data(), token: "test"))
    let store = InstanceStore(instance: instance)
    store.setStartTime(session.items.first?.status.tiltStartTime)
    #expect(store.startedAt != nil)
    store.setStartTime(nil)
    #expect(store.startedAt == nil)
}


@Test @MainActor func dashboardDeduplicatesAKnownRecentByPortUntilSessionResolution() {
    let instance = TiltInstance(entry: .init(name: "tilt-10435", port: 10435,
        server: URL(string: "https://localhost:54321")!, certificateAuthorityPEM: Data(), token: "test"))
    let store = InstanceStore(instance: instance)
    let recent = RecentProject(id: "known", displayName: "demo", lastPort: 10435,
                               lastSeen: .now, tiltfilePath: "/demo/Tiltfile")
    let rows = WelcomeProjectList.dashboard(recents: [recent], stores: [store],
                                          aliases: InstanceAliases(), fileExists: { _ in true })
    #expect(rows.count == 1)
    #expect(rows.first?.isRunning == true)
    #expect(rows.first?.tiltfilePath == nil)
    // A different resolved project reusing the port must not hide the old Recent.
    store.setResolvedTiltfile(path: "/other/Tiltfile", projectName: "other")
    let resolved = WelcomeProjectList.dashboard(recents: [recent], stores: [store],
                                              aliases: InstanceAliases(), fileExists: { _ in true })
    #expect(resolved.count == 2)
    #expect(resolved.last?.tiltfilePath == "/demo/Tiltfile")
    #expect(resolved.last?.isRunning == false)
}
