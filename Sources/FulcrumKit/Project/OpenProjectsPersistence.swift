import Foundation

/// Persists user window changes until Quit snapshots the restore set.
/// AppKit can still close windows afterward; those closes are cleanup,
/// not a request to forget the projects for the next launch.
public struct OpenProjectsPersistence {
    public private(set) var isTerminating = false

    public init() {}

    public func save(_ tiltfilePaths: [String], to defaults: UserDefaults) {
        guard !isTerminating else { return }
        OpenProjectsRecord.save(tiltfilePaths.sorted(), to: defaults)
    }

    /// Idempotent so a later termination callback cannot replace the
    /// snapshot with a partially closed set of windows.
    public mutating func prepareForTermination(_ tiltfilePaths: [String], to defaults: UserDefaults) {
        guard !isTerminating else { return }
        save(tiltfilePaths, to: defaults)
        isTerminating = true
    }
}
