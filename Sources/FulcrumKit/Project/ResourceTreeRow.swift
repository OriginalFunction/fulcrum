import Foundation

/// One row of `ResourceTreeView`'s single flat tree: the project root, a
/// group header, or a resource — see `ProjectModel.treeRows`, the only
/// producer of these, and `ResourceTreeView`'s own doc comment for why that
/// view's `List` stays a single flat `ForEach` with no `Section`.
///
/// Pure and `FulcrumKit`-resident (no SwiftUI/AppKit): `depth`, `id`, and the
/// ordering `rows(for:)` builds are exactly the "row-kind model" this
/// feature's tree-root-and-icons work keeps out of the view, so they can be
/// tested without it.
public enum ResourceTreeRow: Identifiable, Sendable, Equatable {
    /// The tree's single top-level row — the project itself. `health` is the
    /// project's worst health (`ProjectModel.worstHealth`), `nil` for a
    /// project with no resources reported yet.
    case root(displayName: String, health: ResourceHealth?)
    case group(ResourceGroup)
    /// `groupKey` is the owning group's name, `nil` for the ungrouped
    /// bucket. Carried alongside `resource` rather than read back off
    /// `resource.group` for `id`/`depth`, matching how the pre-root tree
    /// already qualified resource rows by their owning group.
    case resource(Resource, groupKey: String?)

    /// Stable, order-independent, collision-free across all three cases.
    /// `\u{0}`-prefixed literals (matching `ProjectModel.collapseKey(for:)`'s
    /// own scheme) can never appear in a tilt group label or resource name,
    /// so `.root`'s single fixed literal can never collide with a qualified
    /// group/resource id below — and, being fixed rather than derived from
    /// `displayName`/`health`, it never changes out from under SwiftUI as
    /// the project's name resolves or its health changes. Two resources can
    /// only collide here if they share BOTH a name and a group, the same
    /// residual risk `ResourceHealth.healthMap(from:)` already lives with.
    public var id: String {
        switch self {
        case .root:
            return "\u{0}root"
        case .group(let group):
            return "\u{0}header:" + (group.name ?? "\u{0}ungrouped")
        case .resource(let resource, let groupKey):
            return "\u{0}resource:" + (groupKey ?? "\u{0}ungrouped") + "/" + resource.name
        }
    }

    /// This row's nesting level, for `ResourceTreeView`'s depth-based
    /// indentation. The root sits at 0; a group header — and an ungrouped
    /// resource, which has no group to nest under and so floats at the same
    /// level a group header would — sit at 1; a resource inside a named
    /// group sits at 2, nested one level past its group.
    public var depth: Int {
        switch self {
        case .root: return 0
        case .group: return 1
        case .resource(_, let groupKey): return groupKey == nil ? 1 : 2
        }
    }

    /// `groups`, flattened to one row per group header followed by one row
    /// per (visible) resource in that group, with the ungrouped `nil`-named
    /// bucket moved to the front — tilt's `(Tiltfile)` pseudo-resource,
    /// which is the most important thing this tree can show, so it floats
    /// above every named group rather than sorting alphabetically among
    /// them the way `ResourceGroup.group(_:)` itself orders it (last).
    ///
    /// Emits no header row for that bucket — it is not a group, just tilt's
    /// leftover bucket for resources carrying no group label, so there is no
    /// name to put in a header.
    ///
    /// Does not include the root row — `ProjectModel.treeRows` prepends
    /// that, since only it knows the project's display name and worst
    /// health.
    public static func rows(for groups: [ResourceGroup]) -> [ResourceTreeRow] {
        orderedForDisplay(groups).flatMap { group -> [ResourceTreeRow] in
            let header: [ResourceTreeRow] = group.name == nil ? [] : [.group(group)]
            return header + group.resources.map { .resource($0, groupKey: group.name) }
        }
    }

    private static func orderedForDisplay(_ groups: [ResourceGroup]) -> [ResourceGroup] {
        guard let tiltfileIndex = groups.firstIndex(where: { $0.name == nil }) else { return groups }
        var reordered = groups
        let tiltfile = reordered.remove(at: tiltfileIndex)
        reordered.insert(tiltfile, at: 0)
        return reordered
    }
}
