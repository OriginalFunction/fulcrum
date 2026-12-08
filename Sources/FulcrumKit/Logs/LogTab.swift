import Foundation

/// One tab in a project window's log tab strip.
///
/// `TabSet` is the sole mutator of these — every property here is
/// `public private(set)`-equivalent by convention (mutated only through
/// `TabSet`'s methods), except that `Equatable` conformance is by value, so
/// tests can compare tabs read back out of `TabSet.tabs` directly.
///
/// `scope` replaces the old `Subject` enum (`.allLogs` / `.resource(name)`):
/// every tab now shows a `LogScope` — the whole instance when
/// `scope.isWholeInstance`, or the resources named in
/// `scope.resourceNames` otherwise, one name or several. There is no
/// `isClosable` anymore either — every pane, All Logs included, closes the
/// same way. Treating the whole-instance tab as permanently unclosable was
/// the anti-pattern this scope collapses away: it is just another scope now,
/// and `TabSet.close(_:)` no longer special-cases it.
public struct LogTab: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let scope: LogScope
    public var isPreview: Bool
    /// `false` when none of this tab's scope's resources are present in the
    /// project's current resource list. The tab itself never closes because
    /// of this — see `TabSet.reconcile(availableResources:)`. A
    /// whole-instance tab is never unavailable.
    public var isAvailable: Bool

    init(id: UUID = UUID(), scope: LogScope, isPreview: Bool, isAvailable: Bool = true) {
        self.id = id
        self.scope = scope
        self.isPreview = isPreview
        self.isAvailable = isAvailable
    }
}
