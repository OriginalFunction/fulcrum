import Foundation
import Observation

/// Live Dashboard state derived from discovery, instance stores and Recents.
@Observable
@MainActor
public final class WelcomeModel {
    private let recents: RecentsStore
    private let projectStore: ProjectStore
    private let appModel: AppModel
    public let tiltfileExistence: TiltfileExistenceCache

    /// The search field's live text. Session-only, matching the reasoning
    /// the shared dashboard this replaced recorded for its own filter query
    /// — a welcome window that opens already filtered down to a previous
    /// search, with no visible reason why, is a worse first impression than
    /// one relaunch losing what was typed.
    public var searchQuery: String = ""

    public init(
        recents: RecentsStore,
        projectStore: ProjectStore,
        appModel: AppModel,
        tiltfileExistence: TiltfileExistenceCache = TiltfileExistenceCache()
    ) {
        self.recents = recents
        self.projectStore = projectStore
        self.appModel = appModel
        self.tiltfileExistence = tiltfileExistence
    }

    @ObservationIgnored private var cachedOrderKeys: [String: DashboardCardOrderKey] = [:]
    @ObservationIgnored private var cachedOrder: [String] = []
    @ObservationIgnored var dashboardSortCounter: InvocationCounter?

    private var liveStores: [InstanceStore] {
        var stores = appModel.stores
        let known = Set(stores.map { $0.instance.id })
        stores += projectStore.projects.compactMap { projectStore.store(for: $0.id) }
            .filter { !known.contains($0.instance.id) }
        return stores
    }

    /// The parent window observes metadata and failing-state keys only. Reusing
    /// the order also avoids sorting for a last-seen, path or search change.
    public var cards: [DashboardCard] {
        let cards = WelcomeProjectList.dashboardCards(
            recents: recents.projects, stores: liveStores, aliases: appModel.aliases
        )
        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = byID.mapValues(\.orderKey)
        if keys != cachedOrderKeys {
            dashboardSortCounter?.increment()
            cachedOrder = byID.values.sorted { $0.orderKey.precedes($1.orderKey) }.map(\.id)
            cachedOrderKeys = keys
        }
        return cachedOrder.compactMap { byID[$0] }
    }

    public var visibleCards: [DashboardCard] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return cards }
        return cards.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.tiltfilePath?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// Read in a separate header view. Aggregates cached integers, never rows,
    /// file existence or resource arrays, without subscribing the card list.
    public var overview: (running: Int, failed: Int) {
        var stores: [String: InstanceStore] = [:]
        for store in liveStores {
            stores[store.tiltfilePath ?? "port:\(store.instance.webPort)"] = store
        }
        return (stores.count, stores.values.reduce(0) { $0 + $1.dashboardFailedCount })
    }

    public var allRows: [WelcomeProjectRow] {
        cards.map { $0.row(fileExists: tiltfileExistence.exists(atPath:)) }
    }

    public var rows: [WelcomeProjectRow] {
        WelcomeProjectList.filter(allRows, matching: searchQuery)
    }

    /// The alias currently set for `path`, for the rename sheet's prefill —
    /// mirrors the shared dashboard this replaced (`DashboardModel.alias(forTiltfilePath:)`).
    public func alias(forTiltfilePath path: String) -> String? {
        appModel.aliases.alias(forTiltfilePath: path)
    }

    /// Sets or clears the alias for `path` — mirrors the shared dashboard this
    /// replaced (`DashboardModel.setAlias(_:forTiltfilePath:)`).
    public func setAlias(_ alias: String?, forTiltfilePath path: String) {
        appModel.aliases.setAlias(alias, forTiltfilePath: path)
    }

    /// The outcome of a Relink, so the caller can tell "done" from "nothing
    /// happened" and alert on the latter. Mirrors the shared dashboard this
    /// replaced (`DashboardModel.RelinkOutcome`) exactly, which this cannot
    /// reuse directly even were that type not retired along with it: it was
    /// scoped to a `SidebarItem`, and this window's rows are `WelcomeProjectRow`.
    public enum RelinkOutcome: Equatable, Sendable {
        case relinked
        /// The row is a running instance, whose path comes from its live
        /// apiserver and has no stored entry to rewrite.
        case notARecentEntry
        /// The entry vanished between the row being drawn and the panel
        /// being dismissed.
        case entryNoLongerExists

        public var didChangeAnything: Bool { self == .relinked }

        /// Why nothing happened, for the alert. `nil` on success.
        public var failureMessage: String? {
            switch self {
            case .relinked: nil
            case .notARecentEntry: "Only a stopped project in the Recent list can be relinked."
            case .entryNoLongerExists: "This project is no longer in the Recent list, so its Tiltfile path could not be updated."
            }
        }
    }

    /// Points `row`'s remembered entry at `tiltfilePath`, carrying any
    /// rename across with it — same behaviour as the shared dashboard this
    /// replaced (`DashboardModel.relink(item:toTiltfilePath:)`) had. The
    /// alias move is not incidental: `InstanceAliases` is keyed on the
    /// Tiltfile path — the only identifier stable across a restart — so
    /// rewriting the path without moving the alias would orphan it: the
    /// project silently reverts to its resolved or `tilt-<port>` name and the
    /// user's rename appears to have been thrown away by an unrelated action.
    public func relink(row: WelcomeProjectRow, toTiltfilePath tiltfilePath: String) -> RelinkOutcome {
        guard row.canRelink else { return .notARecentEntry }
        let previousPath = row.tiltfilePath
        guard recents.relink(id: row.id, toTiltfilePath: tiltfilePath) else { return .entryNoLongerExists }

        if let previousPath, previousPath != tiltfilePath,
           let alias = appModel.aliases.alias(forTiltfilePath: previousPath) {
            appModel.aliases.setAlias(alias, forTiltfilePath: tiltfilePath)
            appModel.aliases.setAlias(nil, forTiltfilePath: previousPath)
        }
        // The new path has never been probed, and the old one's cached
        // answer is now attached to a path this entry no longer uses.
        tiltfileExistence.invalidate(tiltfilePath)
        return .relinked
    }

    /// Forgets `row`'s remembered entry, reporting whether the row actually
    /// went away — same behaviour as the shared dashboard this replaced
    /// (`DashboardModel.removeFromRecent(item:)`).
    public func removeFromRecent(row: WelcomeProjectRow) -> Bool {
        guard row.canRemoveFromRecent else { return false }
        return recents.remove(id: row.id)
    }

    /// Records a Tiltfile just scaffolded by `NewTiltfileCommand` (the app
    /// target's `NSOpenPanel` + `TiltfileTemplate.write(to:)` flow) so it
    /// appears in `rows` immediately — otherwise the user creates a project
    /// and it vanishes until something else happens to remember it. The
    /// display name is derived the same way `AppDelegate.restoreProjectWindows()`
    /// derives one for a path `RecentsStore` doesn't already know a real
    /// name for: the Tiltfile's parent directory name, via
    /// `ProjectIdentity.displayName(forTiltfilePath:)`, falling back to the
    /// raw path on the rare directory shape that yields no name.
    ///
    /// Also invalidates `tiltfileExistence`'s cache for `path` — mirrors
    /// `relink(row:toTiltfilePath:)`'s own invalidation, for the same
    /// reason: a path that was never probed, or was probed before the file
    /// existed, must not keep answering a stale "missing" once the file is
    /// actually there.
    public func newTiltfileCreated(atTiltfilePath path: String) {
        let displayName = ProjectIdentity.displayName(forTiltfilePath: path) ?? path
        recents.remember(tiltfilePath: path, displayName: displayName)
        tiltfileExistence.invalidate(path)
    }
}
