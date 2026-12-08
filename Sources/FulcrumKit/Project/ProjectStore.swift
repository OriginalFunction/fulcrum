import Foundation
import Observation

/// The list of projects Fulcrum knows about, keyed by Tiltfile path rather
/// than by tilt instance.
///
/// `InstanceStore` and `TiltInstance` model a *running process*, which tilt
/// deliberately gives a fresh `InstanceID` every time it restarts, even on
/// the same Tiltfile. `ProjectStore` sits a level above that: it is the
/// stable list a later task keys windows on, so a restart must never appear
/// as a new entry, and a project must never vanish just because its process
/// did.
@Observable
@MainActor
public final class ProjectStore {
    public private(set) var projects: [Project] = []

    private var attachments: [String: Attachment] = [:]
    private var stores: [String: InstanceStore] = [:]

    public init() {}

    public func attachment(of id: Project.ID) -> Attachment {
        attachments[id] ?? .detached
    }

    public func store(for id: Project.ID) -> InstanceStore? {
        stores[id]
    }

    /// Reconciles the project list against the currently discovered
    /// instances.
    ///
    /// Takes `[InstanceStore]`, not `[TiltInstance]`, because the Tiltfile
    /// path a project is keyed on lives on `InstanceStore.tiltfilePath` —
    /// resolved asynchronously from `uisessions`, not on `TiltInstance`
    /// itself. A store whose path hasn't resolved yet is skipped entirely
    /// rather than given a provisional identity: a placeholder row that
    /// later collapses into a real one would be a visible duplicate.
    ///
    /// Never removes a project because its instance vanished. A project
    /// already in `projects` whose instance is absent from `stores` is
    /// marked `.detached`, not dropped — projects leave the list solely via
    /// an explicit user action (forget), which this method does not perform.
    ///
    /// Two resolved stores CAN legitimately share a Tiltfile path within a
    /// single call: `AppModel.sync`'s own doc comment records that tilt
    /// writes its kubeconfig non-atomically, so a mid-write read can surface
    /// a stale context (dead server, dead token) alongside a fresh one, both
    /// of which pass `Discovery`'s liveness probe in the same tick — the old
    /// apiserver just hasn't finished dying yet — and both of which can go on
    /// to resolve the same `uisessions` answer before the stale one's next
    /// poll finally fails. `AppModel.sync` dedupes by `InstanceID`, not by
    /// Tiltfile path, so it does not filter this out before it reaches here.
    ///
    /// There is no reliable way to tell the two apart at this point:
    /// - `InstanceStore.connection` reflects that *store's own* independent
    ///   `InstanceSupervisor` polling loop, which runs asynchronously and is
    ///   not synchronized with this call. A freshly created store defaults
    ///   to `.connecting` — unproven, not "worse" — while the stale store
    ///   can still read `.live`, from a real success moments before its
    ///   process actually exited. Preferring `.live` would therefore
    ///   systematically prefer the stale one in exactly this race.
    /// - `LivenessProbing` already ran, once, inside `Discovery`, before
    ///   either `InstanceStore` existed. Both stores here already passed
    ///   that identical check on the same tick; consulting it again cannot
    ///   discriminate between two things that already passed the same test.
    ///
    /// So the tie-break is deliberately arbitrary rather than a guess dressed
    /// up as a signal: whichever store is LAST for a given path in the
    /// `stores` array passed to this call wins — attached, and the one
    /// `store(for:)` returns. This is wrong exactly as often as it is right,
    /// and does not need to be right: the race is one discovery tick wide.
    /// By the *next* `sync`, the stale entry has failed its own next
    /// liveness probe and `Discovery` has dropped it from the instances list
    /// entirely, leaving only the real one for this method to attach to.
    public func sync(with stores: [InstanceStore]) {
        var latestByPath: [String: InstanceStore] = [:]
        var orderedPaths: [String] = []
        for store in stores {
            guard let path = store.tiltfilePath else { continue }
            if latestByPath[path] == nil {
                orderedPaths.append(path)
            }
            // Last store for this path in the input array wins. See the
            // doc comment above for why this is an explicit, deterministic,
            // but deliberately unprincipled tie-break rather than a claim
            // that the later entry is actually the live one.
            latestByPath[path] = store
        }

        for path in orderedPaths {
            let store = latestByPath[path]!
            if let index = projects.firstIndex(where: { $0.tiltfilePath == path }) {
                projects[index].displayName = store.displayName
            } else {
                projects.append(Project(tiltfilePath: path, displayName: store.displayName))
            }
            attachments[path] = .attached(store.instance.id)
        }

        let attachedPaths = Set(orderedPaths)
        for project in projects where !attachedPaths.contains(project.tiltfilePath) {
            attachments[project.tiltfilePath] = .detached
        }

        self.stores = latestByPath
    }

    /// Adds a project Fulcrum knows about without a live instance behind it
    /// — e.g. restoring the list from `RecentsStore` at launch. A no-op if
    /// the path is already known: `sync`'s live data must never be
    /// overwritten by a possibly-stale remembered name.
    public func remember(tiltfilePath: String, displayName: String) {
        guard !projects.contains(where: { $0.tiltfilePath == tiltfilePath }) else { return }
        projects.append(Project(tiltfilePath: tiltfilePath, displayName: displayName))
    }
}
