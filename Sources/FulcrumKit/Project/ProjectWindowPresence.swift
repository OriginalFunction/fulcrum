import Foundation

/// Tracks which projects currently have an open window, keyed by
/// `Project.ID` (the Tiltfile path).
///
/// This is the open-or-focus decision `ProjectWindowRegistry` (the app
/// target) makes, factored out as pure identity bookkeeping so it can be
/// unit tested here rather than only observed by launching the real app.
/// `FulcrumKit` still touches no AppKit: this type knows nothing about
/// `NSWindow`, has no window content, and does not decide anything about
/// window creation itself — it only answers "have I already recorded this
/// id as open?" Compare `WindowPresence` (removed in Task 8, once the
/// accessory/regular decision it tracked stopped existing): same shape, same
/// reasoning — own the set, don't ask AppKit, and stay testable because of
/// it.
///
/// `ProjectWindowRegistry` uses this as its actual source of truth for
/// `openProjectIDs`, not a shadow copy kept in sync by convention: a
/// `showWindow(for:)`/`closeWindow(for:)` pair mutates this and the registry's
/// `[Project.ID: ProjectWindowController]` dictionary together, in the same
/// method, so the two can never observably disagree about which ids are
/// open.
public struct ProjectWindowPresence: Sendable, Equatable {
    private var openIDs: Set<Project.ID> = []

    public init() {}

    /// Every currently open project id. Order is not meaningful — callers
    /// that need a stable order (persisting to disk, say) should sort it
    /// themselves.
    public var openProjectIDs: [Project.ID] { Array(openIDs) }

    public func isOpen(_ id: Project.ID) -> Bool { openIDs.contains(id) }

    /// Records `id` as open and reports whether this was a NEW open.
    ///
    /// A caller uses `true` to mean "no window exists yet — construct one"
    /// and `false` to mean "one already exists — focus it instead of
    /// creating a second." Idempotent: recording an already-open id changes
    /// nothing and correctly reports `false`, which is exactly what makes
    /// "a window opens or focuses — never a second window for the same
    /// project" a fact this type enforces rather than a convention a caller
    /// has to remember.
    @discardableResult
    public mutating func windowDidOpen(_ id: Project.ID) -> Bool {
        openIDs.insert(id).inserted
    }

    /// Records `id` as no longer open and reports whether it had been open.
    @discardableResult
    public mutating func windowWillClose(_ id: Project.ID) -> Bool {
        openIDs.remove(id) != nil
    }
}
