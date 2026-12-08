import Foundation

/// Dashboard-only counts. ResourceSummary retains its existing menu/project
/// semantics; here building must never be presented as OK.
public struct DashboardSummary: Sendable, Equatable {
    public private(set) var ok = 0
    public private(set) var building = 0
    public private(set) var pending = 0
    public private(set) var failed = 0
    public private(set) var disabled = 0
    public let failingNames: [String]

    public init(resources: [Resource]) {
        var names: [String] = []
        for resource in resources {
            switch resource.health {
            case .ok: ok += 1
            case .building: building += 1
            case .pending: pending += 1
            case .error:
                failed += 1
                names.append(resource.name)
            case .disabled: disabled += 1
            }
        }
        failingNames = names.sorted()
    }

    public var buildingOrPending: Int { building + pending }
    public var visibleFailingNames: [String] { Array(failingNames.prefix(3)) }
    public var moreFailingCount: Int { max(0, failed - visibleFailingNames.count) }

    /// A single spoken sentence avoids relying on glyphs or colour.
    public var accessibilityLabel: String {
        "\(ok) OK, \(building) building, \(pending) pending, \(failed) failed, \(disabled) disabled resources"
    }
}
