import Foundation

/// A Dashboard card for a discovered instance or a stopped recent project.
public struct WelcomeProjectRow: Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let tiltfilePath: String?
    public let isRunning: Bool
    /// Worst health across the attached instance's resources, or `nil` when
    /// not running — "no health", never "unhealthy".
    public let health: ResourceHealth?
    public let linkState: TiltfileLinkState
    public let summary: DashboardSummary?
    public let port: Int?
    public let startedAt: Date?
    public let lastSeen: Date?

    public init(
        id: String,
        title: String,
        tiltfilePath: String?,
        isRunning: Bool,
        health: ResourceHealth?,
        linkState: TiltfileLinkState,
        summary: DashboardSummary? = nil,
        port: Int? = nil,
        startedAt: Date? = nil,
        lastSeen: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.tiltfilePath = tiltfilePath
        self.isRunning = isRunning
        self.health = health
        self.linkState = linkState
        self.summary = summary
        self.port = port
        self.startedAt = startedAt
        self.lastSeen = lastSeen
    }

    /// Whether to show the broken-Tiltfile indicator. `false` for
    /// `.unlinked` — see `TiltfileLinkState`.
    public var isBroken: Bool { linkState.isBroken }

    /// The broken indicator's tooltip, `nil` when there is no indicator.
    public var brokenReason: String? { linkState.brokenReason }

    /// Why "Start" is disabled, or `nil` if it isn't. Reuses
    /// `TiltfileLinkState.unlinkedReason` rather than a second copy of that
    /// sentence, so this and any other unlinked-row surface can never drift.
    public var restartUnavailableReason: String? {
        if isRunning { return "This project is already running." }
        switch linkState {
        case .linked: return nil
        case .unlinked: return TiltfileLinkState.unlinkedReason
        case .broken: return linkState.brokenReason
        }
    }

    public var canRestart: Bool { restartUnavailableReason == nil }

    /// Why "Relink…" is disabled, or `nil` if it isn't. A running project's
    /// path comes from its live apiserver, so there is nothing here for a
    /// relink to write to.
    public var relinkUnavailableReason: String? {
        isRunning ? "This project is running — its Tiltfile path comes from the running instance." : nil
    }

    public var canRelink: Bool { relinkUnavailableReason == nil }

    /// Why "Remove from Recent" is disabled, or `nil` if it isn't. A running
    /// project is not a stopped Recent entry to forget.
    public var removeFromRecentUnavailableReason: String? {
        isRunning ? "This project is running — it isn't in the Recent list." : nil
    }

    public var canRemoveFromRecent: Bool { removeFromRecentUnavailableReason == nil }
}

/// Builds and filters the welcome window's project list.
public enum WelcomeProjectList {
    /// Recents, annotated with attachment state from `ProjectStore` — NOT the
    /// other way round.
    ///
    /// `ProjectStore.projects` only contains projects whose Tiltfile path has
    /// resolved from the tilt API, so building from it would silently drop
    /// every project the welcome window must still show: one that has never
    /// run, or is currently stopped. `RecentsStore` is the broader set, so
    /// this iterates it and asks `isAttached`/`health` about each entry,
    /// rather than iterating `ProjectStore.projects` and looking up a
    /// `RecentProject` to match.
    ///
    /// - Parameters:
    ///   - isAttached: whether `ProjectStore` currently has a live instance
    ///     attached to a given Tiltfile path.
    ///   - health: that instance's worst resource health, if attached.
    ///   - fileExists: whether a recorded Tiltfile path still resolves on
    ///     disk — see `TiltfileLinkState.resolve`.
    public static func build(
        recents: [RecentProject],
        aliases: InstanceAliases,
        isAttached: (String) -> Bool,
        health: (String) -> ResourceHealth?,
        fileExists: (String) -> Bool
    ) -> [WelcomeProjectRow] {
        recents.map { project in
            let isRunning = project.tiltfilePath.map(isAttached) ?? false
            let title = aliases.displayName(forTiltfilePath: project.tiltfilePath, fallback: project.displayName)
            let linkState = TiltfileLinkState.resolve(tiltfilePath: project.tiltfilePath, fileExists: fileExists)
            // Gated on `isRunning`, not merely on having a path: a stopped
            // project's health must read `nil` ("no health", never "in fact
            // unhealthy") even if a caller's `health` closure would answer
            // something for its path regardless of attachment.
            let rowHealth = isRunning ? project.tiltfilePath.flatMap(health) : nil
            return WelcomeProjectRow(
                id: project.id,
                title: title,
                tiltfilePath: project.tiltfilePath,
                isRunning: isRunning,
                health: rowHealth,
                linkState: linkState, lastSeen: project.lastSeen
            )
        }
    }

    /// Running failures first, then other running projects, then stopped.
    /// Names and IDs break ties deterministically, independent of discovery order.
    public static func ordered(_ rows: [WelcomeProjectRow]) -> [WelcomeProjectRow] {
        rows.sorted { lhs, rhs in
            DashboardCardOrderKey(id: lhs.id, title: lhs.title, isRunning: lhs.isRunning,
                                  isFailing: lhs.isRunning && (lhs.summary?.failed ?? 0) > 0)
                .precedes(DashboardCardOrderKey(id: rhs.id, title: rhs.title, isRunning: rhs.isRunning,
                                               isFailing: rhs.isRunning && (rhs.summary?.failed ?? 0) > 0))
        }
    }

    /// Metadata only. Summary and filesystem reads belong to the individual card.
    @MainActor
    public static func dashboardCards(
        recents: [RecentProject], stores: [InstanceStore], aliases: InstanceAliases
    ) -> [DashboardCard] {
        var live: [String: InstanceStore] = [:]
        for store in stores {
            live[store.tiltfilePath ?? "port:\(store.instance.webPort)"] = store
        }
        let paths = Set(stores.compactMap(\.tiltfilePath))
        let ports = Set(stores.map { $0.instance.webPort })
        let unresolvedPorts = Set(stores.filter { $0.tiltfilePath == nil }.map { $0.instance.webPort })
        let stopped = recents.filter {
            // Before session resolution, the port is the only available match,
            // even when the Recent already remembers this project's path.
            if unresolvedPorts.contains($0.lastPort) { return false }
            if let path = $0.tiltfilePath { return !paths.contains(path) }
            return !ports.contains($0.lastPort)
        }
        let recentCards = stopped.map { project in
            DashboardCard(id: project.id,
                          title: aliases.displayName(forTiltfilePath: project.tiltfilePath, fallback: project.displayName),
                          tiltfilePath: project.tiltfilePath, store: nil, recent: project)
        }
        let running = live.map { key, store in
            DashboardCard(id: "running:\(key)", title: store.displayName(aliases: aliases),
                          tiltfilePath: store.tiltfilePath, store: store, recent: nil)
        }
        return running + recentCards
    }

    /// Snapshot convenience for non-UI callers. The window uses `dashboardCards`
    /// and derives each row inside its own observed view instead.
    @MainActor
    public static func dashboard(
        recents: [RecentProject], stores: [InstanceStore], aliases: InstanceAliases,
        fileExists: (String) -> Bool
    ) -> [WelcomeProjectRow] {
        ordered(dashboardCards(recents: recents, stores: stores, aliases: aliases)
            .map { $0.row(fileExists: fileExists) })
    }

    /// Narrows `rows` to those whose title or Tiltfile path contains `query`,
    /// case-insensitively. An empty (or all-whitespace) query returns every
    /// row unchanged, so a freshly opened welcome window (or a search the
    /// user just cleared) shows everything rather than nothing.
    public static func filter(_ rows: [WelcomeProjectRow], matching query: String) -> [WelcomeProjectRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return rows }
        return rows.filter { row in
            row.title.localizedCaseInsensitiveContains(trimmed)
                || (row.tiltfilePath?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }
}
