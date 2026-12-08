import Foundation

/// The resources a log pane shows.
///
/// An empty `resourceNames` means the whole instance — that is deliberate,
/// not an oversight: whole-instance replaces the old `LogTab.Subject.allLogs`
/// case, and this type exists so that "all logs" is a value of the same
/// shape as "these specific resources" rather than a separate case a caller
/// could forget to handle.
///
/// That shape has a hazard: an *unintentionally* empty set — a group with no
/// members, a marked selection cleared by a filter — must not silently
/// become "everything". So construction has exactly one door for each
/// meaning: `init()` / `.wholeInstance` for "all of it, on purpose", and
/// `init?(resources:)` for "exactly these", which refuses the empty set
/// rather than quietly reinterpreting it as whole-instance.
public struct LogScope: Hashable, Sendable, Codable {
    public private(set) var resourceNames: Set<String>

    /// `true` when this scope has no named resources — the whole instance
    /// stream, not a pane with nothing in it.
    public var isWholeInstance: Bool { resourceNames.isEmpty }

    /// The whole-instance scope, named for call sites that want to state
    /// their intent rather than call the bare initializer.
    public static let wholeInstance = LogScope()

    /// The whole-instance scope, explicit: this is the only unlabeled way to
    /// construct it, so a caller can never arrive at whole-instance by
    /// passing an empty set to `init?(resources:)`.
    public init() {
        self.resourceNames = []
    }

    /// A scope over exactly `resources`. Fails on an empty set rather than
    /// producing whole-instance — see the type's documentation for why an
    /// accidentally-empty set must not silently widen to "everything".
    public init?(resources: Set<String>) {
        guard !resources.isEmpty else { return nil }
        self.resourceNames = resources
    }

    /// Whether this scope covers `resourceName`: always `true` for
    /// whole-instance, otherwise membership in `resourceNames`.
    public func matches(_ resourceName: String) -> Bool {
        isWholeInstance || resourceNames.contains(resourceName)
    }
}

/// Hand-written `Codable` rather than the synthesized member-wise form, for
/// the same reason as `LogTab.Subject`'s: the encoded form must round-trip
/// both shapes without letting decoding do what construction refuses to —
/// turn an empty resource list into whole-instance, or vice versa. Encoding
/// an explicit `kind` alongside the resource names, rather than just
/// encoding `resourceNames` and inferring the kind from emptiness on decode,
/// keeps decode going through the same two doors as construction: a
/// `.wholeInstance` payload always becomes `LogScope()`, and a `.resources`
/// payload is decoded and then validated the same way `init?(resources:)`
/// validates a caller's set, so corrupted or hand-edited data claiming
/// `.resources` with an empty array fails to decode instead of silently
/// becoming whole-instance.
extension LogScope {
    private enum CodingKeys: String, CodingKey {
        case kind
        case resourceNames
    }

    private enum Kind: String, Codable {
        case wholeInstance
        case resources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .wholeInstance:
            self = .wholeInstance
        case .resources:
            let names = try container.decode(Set<String>.self, forKey: .resourceNames)
            guard let scope = LogScope(resources: names) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .resourceNames,
                    in: container,
                    debugDescription: "A \"resources\" LogScope must not have an empty resourceNames set."
                )
            }
            self = scope
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if isWholeInstance {
            try container.encode(Kind.wholeInstance, forKey: .kind)
        } else {
            try container.encode(Kind.resources, forKey: .kind)
            try container.encode(resourceNames, forKey: .resourceNames)
        }
    }
}
