import Foundation
import Testing
@testable import FulcrumKit

private func makeInstance(port: Int, token: String) -> TiltInstance {
    TiltInstance(entry: Kubeconfig.Entry(
        name: "tilt-\(port)",
        port: port,
        server: URL(string: "https://127.0.0.1:55501")!,
        certificateAuthorityPEM: Data(),
        token: token
    ))
}

@Test @MainActor func aRestartOnTheSamePortKeepsTheSameProject() throws {
    let projects = ProjectStore()
    let path = "/tmp/northwind/Tiltfile"

    let first = InstanceStore(instance: makeInstance(port: 10350, token: "token-a"))
    first.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [first])
    let idsAfterFirst = projects.projects.map(\.id)

    // tilt restarts: same port, same Tiltfile, NEW (server, token) — which is
    // deliberately a different InstanceID, so a window keyed on that would
    // orphan here.
    let second = InstanceStore(instance: makeInstance(port: 10350, token: "token-b"))
    second.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [second])

    #expect(projects.projects.map(\.id) == idsAfterFirst)
    #expect(projects.projects.count == 1)
    #expect(projects.attachment(of: path) == .attached(second.instance.id))
}

@Test @MainActor func stoppingTiltLeavesTheProjectDetachedRatherThanRemovingIt() throws {
    let projects = ProjectStore()
    let path = "/tmp/northwind/Tiltfile"
    let store = InstanceStore(instance: makeInstance(port: 10350, token: "token-a"))
    store.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [store])

    projects.sync(with: [])

    #expect(projects.projects.map(\.id) == [path])
    #expect(projects.attachment(of: path) == .detached)
    #expect(projects.store(for: path) == nil)
}

@Test @MainActor func anInstanceWhoseTiltfileIsNotYetResolvedCreatesNoProject() {
    let projects = ProjectStore()
    let unresolved = InstanceStore(instance: makeInstance(port: 10350, token: "token-a"))
    // setResolvedTiltfile deliberately not called — this is the state between
    // discovery and the uisessions answer.

    projects.sync(with: [unresolved])

    #expect(projects.projects.isEmpty)
}

// Reproduces the race `AppModel.sync`'s doc comment documents: tilt writes
// its kubeconfig non-atomically, so a single discovery tick can hand `sync`
// a stale, dying `InstanceStore` (dead server and token, from before a
// restart) alongside the fresh replacement, both already resolved to the
// same Tiltfile path. `sync` cannot tell which is truly alive (see the
// doc comment on `sync` for why `connection`/`LivenessProbing` don't help),
// so it commits to an explicit, deterministic tie-break — last store for the
// path in the input array wins — rather than an incidental one. This test
// pins that exact choice down.
@Test @MainActor func aDuplicateResolvedPathIsSettledByTheLastStoreInTheInputArray() throws {
    let projects = ProjectStore()
    let path = "/tmp/northwind/Tiltfile"

    let stale = InstanceStore(instance: makeInstance(port: 10350, token: "token-stale"))
    stale.setResolvedTiltfile(path: path, projectName: "northwind")

    let fresh = InstanceStore(instance: makeInstance(port: 10350, token: "token-fresh"))
    fresh.setResolvedTiltfile(path: path, projectName: "northwind")

    projects.sync(with: [stale, fresh])

    #expect(projects.projects.count == 1)
    #expect(projects.attachment(of: path) == .attached(fresh.instance.id))
    #expect(projects.store(for: path)?.instance.id == fresh.instance.id)
}

@Test @MainActor func rememberAddsAProjectForAPathNotAlreadyKnown() {
    let projects = ProjectStore()
    let path = "/tmp/northwind/Tiltfile"

    projects.remember(tiltfilePath: path, displayName: "northwind")

    #expect(projects.projects.map(\.id) == [path])
    #expect(projects.projects.first?.displayName == "northwind")
    #expect(projects.attachment(of: path) == .detached)
}

@Test @MainActor func rememberingAnAlreadyKnownPathDoesNotOverwriteItsLiveDisplayName() throws {
    let projects = ProjectStore()
    let path = "/tmp/northwind/Tiltfile"
    let store = InstanceStore(instance: makeInstance(port: 10350, token: "token-a"))
    store.setResolvedTiltfile(path: path, projectName: "northwind")
    projects.sync(with: [store])

    // A stale name — e.g. from a `RecentsStore` restored before this sync
    // ran — must not clobber the name `sync` already established live.
    projects.remember(tiltfilePath: path, displayName: "stale-name")

    #expect(projects.projects.count == 1)
    #expect(projects.projects.first?.displayName == "northwind")
}
