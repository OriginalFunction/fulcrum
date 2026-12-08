import Foundation
import Testing
import Observation
@testable import FulcrumKit

private func instance(port: Int, token: String = "t") -> TiltInstance {
    TiltInstance(entry: Kubeconfig.Entry(
        name: "tilt-\(port)",
        port: port,
        server: URL(string: "https://127.0.0.1:\(port + 45000)")!,
        certificateAuthorityPEM: Data("pem".utf8),
        token: token
    ))
}

@MainActor private func makeModel() -> (welcome: WelcomeModel, app: AppModel, recents: RecentsStore, projects: ProjectStore) {
    let app = AppModel(
        settings: SettingsStore(defaults: TestUserDefaults.fresh()),
        aliasesDefaults: TestUserDefaults.fresh()
    )
    let recents = RecentsStore(storage: InMemoryRecentsStorage())
    let projects = ProjectStore()
    let welcome = WelcomeModel(recents: recents, projectStore: projects, appModel: app)
    return (welcome, app, recents, projects)
}

// MARK: - rows: wiring RecentsStore + ProjectStore + AppModel.aliases together

@Test @MainActor func rowsListsEveryRememberedProjectEvenNoneCurrentlyRunning() {
    let (welcome, _, recents, _) = makeModel()
    recents.remember(instance(port: 10350))
    #expect(welcome.rows.count == 1)
    #expect(welcome.rows.first?.isRunning == false)
}

@Test @MainActor func rowsMarksAProjectAttachedInProjectStoreAsRunning() throws {
    let (welcome, _, recents, projects) = makeModel()
    let path = "/tmp/northwind/Tiltfile"
    recents.remember(instance(port: 10350))
    recents.updateResolvedName("northwind", tiltfilePath: path, forPort: 10350)

    let store = InstanceStore(instance: instance(port: 10350))
    store.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [store])

    let row = try #require(welcome.rows.first)
    #expect(row.isRunning == true)
}

@Test @MainActor func rowsReflectARenamedAlias() {
    let (welcome, app, recents, _) = makeModel()
    recents.remember(instance(port: 10350))
    recents.updateResolvedName("northwind", tiltfilePath: "/tmp/northwind/Tiltfile", forPort: 10350)
    app.aliases.setAlias("My Project", forTiltfilePath: "/tmp/northwind/Tiltfile")

    #expect(welcome.rows.first?.title == "My Project")
}

@Test @MainActor func searchQueryNarrowsRows() {
    let (welcome, _, recents, _) = makeModel()
    recents.remember(instance(port: 10350))
    recents.updateResolvedName("northwind", tiltfilePath: "/tmp/northwind/Tiltfile", forPort: 10350)
    recents.remember(instance(port: 10360))
    recents.updateResolvedName("southwind", tiltfilePath: "/tmp/southwind/Tiltfile", forPort: 10360)
    #expect(welcome.rows.count == 2)

    welcome.searchQuery = "north"
    #expect(welcome.rows.map(\.title) == ["northwind"])
}

@Test @MainActor func clearingTheSearchQueryRestoresEveryRow() {
    let (welcome, _, recents, _) = makeModel()
    recents.remember(instance(port: 10350))
    recents.remember(instance(port: 10360))
    welcome.searchQuery = "does-not-match-anything"
    #expect(welcome.rows.isEmpty)

    welcome.searchQuery = ""
    #expect(welcome.rows.count == 2)
}

// MARK: - Relink

@MainActor private func brokenRow(
    _ welcome: WelcomeModel, _ recents: RecentsStore,
    port: Int = 10361, path: String = "/private/tmp/detachtest/Tiltfile"
) throws -> WelcomeProjectRow {
    recents.remember(instance(port: port))
    recents.updateResolvedName("detachtest", tiltfilePath: path, forPort: port)
    return try #require(welcome.rows.first)
}

@Test @MainActor func relinkingARowUpdatesItsStoredPath() throws {
    let (welcome, _, recents, _) = makeModel()
    let row = try brokenRow(welcome, recents)

    #expect(welcome.relink(row: row, toTiltfilePath: "/Users/r/detachtest/Tiltfile") == .relinked)
    #expect(recents.projects.first?.tiltfilePath == "/Users/r/detachtest/Tiltfile")
}

/// Mutating `relink` to drop the alias-move block fails this — see
/// `WelcomeModel.relink`'s doc comment.
@Test @MainActor func relinkingCarriesAnExistingAliasAcrossToTheNewPath() throws {
    let (welcome, app, recents, _) = makeModel()
    let row = try brokenRow(welcome, recents, path: "/gone/Tiltfile")
    app.aliases.setAlias("My Nickname", forTiltfilePath: "/gone/Tiltfile")

    #expect(welcome.relink(row: row, toTiltfilePath: "/found/Tiltfile") == .relinked)
    #expect(app.aliases.alias(forTiltfilePath: "/found/Tiltfile") == "My Nickname")
    #expect(app.aliases.alias(forTiltfilePath: "/gone/Tiltfile") == nil, "the old key must not linger")
}

@Test @MainActor func relinkingWithoutAnAliasSetsNoAlias() throws {
    let (welcome, app, recents, _) = makeModel()
    let row = try brokenRow(welcome, recents, path: "/gone/Tiltfile")

    #expect(welcome.relink(row: row, toTiltfilePath: "/found/Tiltfile") == .relinked)
    #expect(app.aliases.alias(forTiltfilePath: "/found/Tiltfile") == nil)
}

@Test @MainActor func relinkingARunningRowIsRefused() throws {
    let (welcome, _, recents, projects) = makeModel()
    let path = "/tmp/northwind/Tiltfile"
    recents.remember(instance(port: 10350))
    recents.updateResolvedName("northwind", tiltfilePath: path, forPort: 10350)
    let store = InstanceStore(instance: instance(port: 10350))
    store.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [store])

    let row = try #require(welcome.rows.first)
    #expect(row.isRunning == true)
    #expect(welcome.relink(row: row, toTiltfilePath: "/elsewhere/Tiltfile") == .notARecentEntry)
}

@Test @MainActor func relinkingARowThatVanishedWhileThePanelWasOpenReportsIt() throws {
    let (welcome, _, recents, _) = makeModel()
    let row = try brokenRow(welcome, recents)
    recents.remove(id: row.id)

    #expect(welcome.relink(row: row, toTiltfilePath: "/found/Tiltfile") == .entryNoLongerExists)
}

// MARK: - Remove from recent

@Test @MainActor func removingAStoppedRowForgetsIt() throws {
    let (welcome, _, recents, _) = makeModel()
    let row = try brokenRow(welcome, recents)

    #expect(welcome.removeFromRecent(row: row) == true)
    #expect(recents.projects.isEmpty)
}

@Test @MainActor func removingTheSameRowTwiceReportsFalseTheSecondTime() throws {
    let (welcome, _, recents, _) = makeModel()
    let row = try brokenRow(welcome, recents)

    #expect(welcome.removeFromRecent(row: row) == true)
    #expect(welcome.removeFromRecent(row: row) == false)
}

@Test @MainActor func removingARunningRowIsRefused() throws {
    let (welcome, _, recents, projects) = makeModel()
    let path = "/tmp/northwind/Tiltfile"
    recents.remember(instance(port: 10350))
    recents.updateResolvedName("northwind", tiltfilePath: path, forPort: 10350)
    let store = InstanceStore(instance: instance(port: 10350))
    store.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [store])

    let row = try #require(welcome.rows.first)
    #expect(welcome.removeFromRecent(row: row) == false)
    #expect(recents.projects.isEmpty == false)
}

// MARK: - New Tiltfile

@Test @MainActor func newTiltfileCreatedAddsARowNamedForItsParentDirectory() throws {
    let (welcome, _, _, _) = makeModel()
    welcome.newTiltfileCreated(atTiltfilePath: "/tmp/northwind/Tiltfile")

    let row = try #require(welcome.rows.first)
    #expect(row.title == "northwind")
    #expect(row.tiltfilePath == "/tmp/northwind/Tiltfile")
    #expect(row.isRunning == false)
}

// MARK: - Alias passthrough

@Test @MainActor func settingAnAliasThroughTheModelIsReadableThroughIt() {
    let (welcome, _, _, _) = makeModel()
    welcome.setAlias("Nicky", forTiltfilePath: "/tmp/x/Tiltfile")
    #expect(welcome.alias(forTiltfilePath: "/tmp/x/Tiltfile") == "Nicky")
}

@Test @MainActor func dashboardModelShowsAndUpdatesALiveInstanceAbsentFromRecents() throws {
    let (welcome, app, recents, _) = makeModel()
    app.sync(with: [instance(port: 10435)])
    let store = try #require(app.stores.first)
    store.setResolvedTiltfile(path: "/tmp/terminal-only/Tiltfile", projectName: "terminal-only")
    #expect(recents.projects.isEmpty)
    #expect(welcome.rows.first?.title == "terminal-only")
    #expect(welcome.rows.first?.summary?.failed == 0)
    let list = try JSONDecoder().decode(UIResourceList.self, from: Data(#"{"metadata":{"resourceVersion":"1"},"items":[{"metadata":{"name":"broken-api"},"status":{"updateStatus":"error"}}]}"#.utf8))
    store.applyList(list)
    #expect(welcome.rows.first?.summary?.failed == 1)
    #expect(welcome.rows.first?.summary?.visibleFailingNames == ["broken-api"])
    welcome.searchQuery = "terminal-only"
    #expect(welcome.rows.count == 1)
}


private func dashboardEvent(_ name: String = "api", update: String) throws -> WatchEvent {
    try JSONDecoder().decode(WatchEvent.self, from: Data("""
    {"type":"MODIFIED","object":{"metadata":{"name":"\(name)"},"status":{"updateStatus":"\(update)"}}}
    """.utf8))
}

/// Observe the same metadata/row boundaries as the window. Count actual summary
/// derivations, not reads of a cached value, including a full snapshot read.
/// Mutating InstanceStore.dashboardSummary to derive on read makes this fail.
@Test @MainActor func oneStoreUpdateDerivesOneDashboardSummaryAndInvalidatesOnlyItsCard() throws {
    let (welcome, app, _, _) = makeModel()
    app.sync(with: (10435...10439).map { instance(port: $0) })
    let derivations = InvocationCounter()
    let sorts = InvocationCounter()
    welcome.dashboardSortCounter = sorts
    for (index, store) in app.stores.enumerated() {
        store.dashboardSummaryDerivationCounter = derivations
        store.setResolvedTiltfile(path: "/demo-\(index)/Tiltfile", projectName: "demo-\(index)")
        store.apply(try dashboardEvent(update: "ok"))
    }
    let cards = welcome.visibleCards
    let listChanges = InvocationCounter()
    let headerChanges = InvocationCounter()
    let cardChanges = cards.map { _ in InvocationCounter() }
    withObservationTracking { _ = welcome.visibleCards } onChange: { listChanges.increment() }
    withObservationTracking { _ = welcome.overview } onChange: { headerChanges.increment() }
    for (card, changes) in zip(cards, cardChanges) {
        withObservationTracking { _ = card.row(fileExists: { _ in true }) } onChange: { changes.increment() }
    }
    let before = derivations.count
    app.stores[0].apply(try dashboardEvent(update: "in_progress"))
    // Exercise the header, list, affected card and snapshot consumers after the
    // event. None may derive another summary, even when all rows are requested.
    _ = welcome.overview
    _ = welcome.visibleCards
    let rows = welcome.allRows
    #expect(rows.first?.summary?.building == 1)
    #expect(derivations.count - before == 1)
    #expect(cardChanges.map(\.count) == [1, 0, 0, 0, 0])
    #expect(listChanges.count == 0)
    #expect(headerChanges.count == 0)
    #expect(sorts.count == 1)
}

@Test @MainActor func dashboardSortsOnlyWhenAnOrderKeyChanges() throws {
    let (welcome, app, recents, _) = makeModel()
    app.sync(with: [instance(port: 10435), instance(port: 10436)])
    let sorts = InvocationCounter()
    welcome.dashboardSortCounter = sorts
    _ = welcome.cards
    #expect(sorts.count == 1)
    app.stores[0].apply(try dashboardEvent(update: "in_progress"))
    _ = welcome.cards
    #expect(sorts.count == 1)
    app.stores[0].apply(try dashboardEvent(update: "error"))
    _ = welcome.cards
    #expect(sorts.count == 2)
    // One failure becoming two changes the header and card, but not ordering.
    let listChanges = InvocationCounter()
    let headerChanges = InvocationCounter()
    withObservationTracking { _ = welcome.cards } onChange: { listChanges.increment() }
    withObservationTracking { _ = welcome.overview } onChange: { headerChanges.increment() }
    app.stores[0].apply(try dashboardEvent("worker", update: "error"))
    _ = welcome.cards
    #expect(sorts.count == 2)
    #expect(listChanges.count == 0)
    #expect(headerChanges.count == 1)
    #expect(welcome.overview.failed == 2)
    app.stores[0].setResolvedTiltfile(path: "/z/Tiltfile", projectName: "zulu")
    _ = welcome.cards
    #expect(sorts.count == 3)
    app.aliases.setAlias("alpha", forTiltfilePath: "/z/Tiltfile")
    _ = welcome.cards
    #expect(sorts.count == 4)
    welcome.searchQuery = "alpha"
    #expect(welcome.visibleCards.count == 1)
    #expect(sorts.count == 4)
    recents.remember(instance(port: 10435))
    _ = welcome.cards
    // This Recent is hidden by the matching live port, so no key changed.
    #expect(sorts.count == 4)
    app.sync(with: [])
    #expect(welcome.cards.first?.store == nil)
    #expect(sorts.count == 5)
}

@Test @MainActor func duplicateRecentIDsKeepTheFirstCardWithoutCrashing() throws {
    let entries = [
        RecentProject(id: "duplicate", displayName: "Zulu", lastPort: 10491,
                      lastSeen: Date(timeIntervalSince1970: 200)),
        RecentProject(id: "duplicate", displayName: "Alpha", lastPort: 10492,
                      lastSeen: Date(timeIntervalSince1970: 100)),
        RecentProject(id: "other", displayName: "Bravo", lastPort: 10493,
                      lastSeen: Date(timeIntervalSince1970: 50))
    ]
    let recents = RecentsStore(storage: InMemoryRecentsStorage(seeded: try JSONEncoder().encode(entries)))
    #expect(recents.projects.map(\.id) == ["duplicate", "duplicate", "other"])
    let app = AppModel(settings: SettingsStore(defaults: TestUserDefaults.fresh()),
                       aliasesDefaults: TestUserDefaults.fresh())
    let welcome = WelcomeModel(recents: recents, projectStore: ProjectStore(), appModel: app)

    #expect(welcome.cards.map(\.id) == ["other", "duplicate"])
    #expect(welcome.cards.map(\.title) == ["Bravo", "Zulu"])
    #expect(welcome.allRows.map(\.lastSeen) == [entries[2].lastSeen, entries[0].lastSeen])
    // Exercise the cached order as well as its initial construction.
    #expect(welcome.cards.map(\.id) == ["other", "duplicate"])
}
