import Foundation

/// Which projects had an open window at last quit, so launch can restore
/// them — and *only* them.
///
/// Deliberately a third, narrower thing than both stores it sits beside:
/// `ProjectStore` answers "what's running right now" and `RecentsStore`
/// answers "what has Fulcrum ever seen." Neither answers "which windows did
/// the user actually leave open," which is the one question launch restore
/// needs — a project can be running without ever having been opened (started
/// from a terminal, or from a sibling window's "Start" action), and opening a
/// window for it anyway on every login is exactly the failure this record
/// prevents. Three instances up must not throw three windows at the user on
/// launch just because they happen to be running.
///
/// Reads through `object(forKey:) as? [String]`, not `stringArray(forKey:)` —
/// this codebase's in-memory test double (`TestUserDefaults`) overrides
/// `object(forKey:)` but not `stringArray(forKey:)`, and `ProjectLayout`'s own
/// doc comment already recorded this exact trap for `data(forKey:)`. A future
/// caller reaching for the more specific accessor here would silently read
/// through to a real, disk-backed `UserDefaults` in a test.
public enum OpenProjectsRecord {
    private static let key = "openProjectTiltfilePaths"

    /// The Tiltfile paths open at the last save, or empty if nothing was ever
    /// recorded (first launch) or what's stored can't be read back as
    /// `[String]`.
    public static func load(from defaults: UserDefaults) -> [String] {
        (defaults.object(forKey: key) as? [String]) ?? []
    }

    public static func save(_ tiltfilePaths: [String], to defaults: UserDefaults) {
        defaults.set(tiltfilePaths, forKey: key)
    }
}
