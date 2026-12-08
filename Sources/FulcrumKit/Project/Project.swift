import Foundation

/// A Fulcrum project — a Tiltfile, not a running tilt instance.
///
/// Identity is the Tiltfile's absolute path. `TiltInstance.InstanceID` is
/// `(server, token)`, which tilt regenerates on every start; keying a
/// project (and, in later tasks, a window) on that would make a restart on
/// the same Tiltfile look like a brand-new project. The Tiltfile path is the
/// one thing that survives a restart, which is exactly what `InstanceAliases`
/// and `RecentProject.tiltfilePath` already key on.
public struct Project: Identifiable, Sendable, Hashable {
    public var id: String { tiltfilePath }
    public let tiltfilePath: String
    public var displayName: String
}

/// Whether a project currently has a live tilt instance behind it.
///
/// A project can exist with no instance at all — remembered from a previous
/// run, or added by the user before ever starting tilt on it — which is why
/// this is not simply an optional `TiltInstance.InstanceID`.
public enum Attachment: Sendable, Equatable {
    case detached
    case attached(TiltInstance.InstanceID)
}
