import Foundation
import Testing
@testable import FulcrumKit

/// Builds a `Resource` stating only the field the test exercises. Local to
/// this file rather than shared with `ProjectModelTests.makeResource` or
/// `ResourceGroupTests.res` — this repo keeps one small builder per test
/// file rather than a shared fixture module. Routed through `UIResource`
/// (there is no memberwise `Resource` initializer) so the health mapping
/// stays anchored to tilt's real `updateStatus`/`disableStatus` vocabulary.
private extension Resource {
    static func fixture(name: String, group: String? = nil, health: ResourceHealth = .ok, order: Int = 0) -> Resource {
        Resource(uiResource: makeUIResource(name: name, group: group, health: health, order: order))
    }
}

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

private extension Project {
    /// A project identity for tests that don't care about a live instance
    /// behind it.
    static func fixture(path: String, displayName: String = "fixture") -> Project {
        Project(tiltfilePath: path, displayName: displayName)
    }
}

private extension ProjectModel {
    /// A `ProjectModel` whose `visibleResources` is exactly `resources`.
    /// Routes through a real `ProjectStore` + `InstanceStore`, the only way
    /// `ProjectModel` is ever supposed to see resources in production,
    /// rather than a test-only backdoor. Local copy of
    /// `ProjectModelTests.fixture(resources:)` — this repo keeps one small
    /// builder per test file rather than sharing fixtures across files.
    static func fixture(resources: [Resource]) -> ProjectModel {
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
            settings: SettingsStore(defaults: TestUserDefaults.fresh())
        )
    }
}

// MARK: - Brief step 1: activating a tab moves the tree selection

@Test @MainActor func activatingATabMovesTheTreeSelectionToMatch() throws {
    let model = ProjectModel.fixture(resources: [
        .fixture(name: "northwind-api", group: "api", health: .ok),
        .fixture(name: "northwind-worker", group: "api", health: .error),
    ])
    model.select(resource: "northwind-api", pinned: true)
    model.select(resource: "northwind-worker", pinned: true)

    let apiTab = try #require(model.tabs.tabs.first { $0.scope == LogScope(resources: ["northwind-api"])! })
    model.activateTab(apiTab.id)

    #expect(model.selection == LogScope(resources: ["northwind-api"])!)
}

// MARK: - Brief step 2: selecting in the tree activates the tab

@Test @MainActor func selectingAResourceActivatesItsTab() throws {
    let model = ProjectModel.fixture(resources: [.fixture(name: "contoso-auth", group: "auth", health: .ok)])
    model.select(resource: "contoso-auth", pinned: false)

    let active = try #require(model.tabs.tabs.first { $0.id == model.tabs.activeID })
    #expect(active.scope == LogScope(resources: ["contoso-auth"])!)
    #expect(model.selection == LogScope(resources: ["contoso-auth"])!)
}

// MARK: - Beyond the brief

@Test @MainActor func closingTheActiveTabMovesSelectionToTheLeftNeighbour() throws {
    let model = ProjectModel.fixture(resources: [
        .fixture(name: "northwind-api", group: "api", health: .ok),
        .fixture(name: "contoso-auth", group: "auth", health: .ok),
    ])
    model.select(resource: "northwind-api", pinned: true)
    model.select(resource: "contoso-auth", pinned: true)
    #expect(model.selection == LogScope(resources: ["contoso-auth"])!)

    let activeID = try #require(model.tabs.activeID)
    model.tabs.close(activeID)

    #expect(model.selection == LogScope(resources: ["northwind-api"])!)
}

@Test @MainActor func selectionIsWholeInstanceOnAFreshlyConstructedProjectModel() {
    let model = ProjectModel.fixture(resources: [
        .fixture(name: "northwind-api", group: "api", health: .ok),
    ])

    #expect(model.selection == .wholeInstance)
}

@Test @MainActor func selectionIsNilOnceTheStripIsClosedCompletely() {
    let model = ProjectModel.fixture(resources: [
        .fixture(name: "northwind-api", group: "api", health: .ok),
    ])

    model.closeAllTabs()

    #expect(model.selection == nil)
}

@Test @MainActor func aResourceGoingUnavailableDoesNotChangeSelection() {
    let model = ProjectModel.fixture(resources: [
        .fixture(name: "northwind-worker", group: "api", health: .ok),
    ])
    model.select(resource: "northwind-worker", pinned: true)
    #expect(model.selection == LogScope(resources: ["northwind-worker"])!)

    model.tabs.reconcile(availableResources: [])

    #expect(model.selection == LogScope(resources: ["northwind-worker"])!)
}
