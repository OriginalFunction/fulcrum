import Foundation

/// Collapses tilt's two status channels into one displayable state.
///
/// Ordered worst-last so aggregate health is `max()`: this ordering is what the
/// menu bar icon is derived from.
public enum ResourceHealth: Int, Comparable, Sendable, CaseIterable {
    case disabled
    case ok
    case pending
    case building
    case error

    public static func < (lhs: ResourceHealth, rhs: ResourceHealth) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Derives health from tilt's `updateStatus` and `runtimeStatus`.
    ///
    /// Disabled wins outright — a disabled resource's stale error is not something
    /// to alarm anyone about.
    static func derive(update: String?, runtime: String?, isDisabled: Bool) -> ResourceHealth {
        if isDisabled { return .disabled }
        if update == "error" || runtime == "error" { return .error }
        if update == "in_progress" { return .building }
        if update == "pending" || runtime == "pending" { return .pending }

        // "unknown", "none", and an absent status all mean tilt has not assessed
        // this resource yet. Reporting that as healthy would make the menu bar icon
        // claim all-clear about something it has not heard from.
        //
        // "not_applicable" is deliberately NOT in this set: it means the channel
        // genuinely does not apply — a local_resource with no runtime reports
        // runtimeStatus "not_applicable" forever, and treating that as pending
        // would leave the icon permanently amber.
        if update == "none" || runtime == "unknown" || runtime == "none" { return .pending }
        if update == nil && runtime == nil { return .pending }

        return .ok
    }
}

extension ResourceHealth {
    /// Words for a status chip's accessibility label, describing this health
    /// value on its own. Callers that must also describe the "no health value
    /// yet" state wrap this separately — see `ProjectModel.statusStripLabel`,
    /// which is the total mapping including that case (formerly
    /// `SidebarItem.statusLabel`'s job, before that type was retired with
    /// the shared dashboard in Task 16).
    public var label: String {
        switch self {
        case .error: "error"
        case .building: "building"
        case .pending: "pending"
        case .ok: "healthy"
        case .disabled: "disabled"
        }
    }
}

extension ResourceHealth {
    /// A `[String: ResourceHealth]` lookup built from `resources`, keyed by
    /// name — the shape a per-line border colour (`LogPaneView`) and
    /// `ProjectModel.resourceHealthByName` both need.
    ///
    /// Lives here, neutral of any one caller, rather than on a per-project or
    /// per-window model — it is a pure map lookup with no state of its own.
    /// Originally `DashboardModel.healthMap(from:)`; relocated in Task 16
    /// when the shared dashboard that owned it was retired, since
    /// `LogPaneView`'s per-line health lookup (`health(forResourceNamed:in:)`
    /// below) survived that type and needed a home that was not it.
    ///
    /// `reduce(into:)`, never `Dictionary(uniqueKeysWithValues:)` — tilt can
    /// emit duplicate resource names across instances, and the unique-keys
    /// initializer traps on a duplicate instead of picking one.
    public static func healthMap(from resources: [Resource]) -> [String: ResourceHealth] {
        resources.reduce(into: [:]) { map, resource in
            map[resource.name] = resource.health
        }
    }

    /// The health to tint a log line's left-edge border with, or `nil` for
    /// no colour — never a default of `.ok`, which would falsely read as
    /// healthy. Pure: it does no lookup of its own state, only the guard and
    /// subscript against whatever map is passed in — see `healthMap(from:)`'s
    /// doc comment for why callers build that map once and pass it here
    /// rather than each call re-deriving it.
    ///
    /// `nil` for `resourceName == ""` — a tilt-level message, which belongs
    /// to no resource — regardless of what `map` contains; and `nil` for a
    /// name not currently in `map` (evicted, renamed, or a line that arrived
    /// before the resource list did).
    public static func health(forResourceNamed resourceName: String, in map: [String: ResourceHealth]) -> ResourceHealth? {
        guard !resourceName.isEmpty else { return nil }
        return map[resourceName]
    }
}
