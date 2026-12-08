import Foundation

/// Whether launch should open the Dashboard.
///
/// The Dashboard is the welcome window (`WelcomeWindowController` in the app
/// target). This type does not show it — `FulcrumKit` has no AppKit — it
/// only answers the one decision that can be made from saved state: launch
/// opens the Dashboard when no project window was recorded, and otherwise
/// restores those windows and leaves the Dashboard closed. Asking for it
/// later (the Window menu, the status menu) and the last project window
/// closing both show it regardless; opening a project does not close it.
/// Those three are calls the app makes, not further cases here, because
/// none of them depends on data this layer has.
public enum DashboardVisibility: Sendable, Equatable {
    /// Nothing was saved, so launch opens the Dashboard.
    case show
    /// At least one project window was saved. Launch restores those and
    /// leaves the Dashboard closed.
    case leaveClosed

    /// `recordedOpenPaths` is what `OpenProjectsRecord.load` returns: the
    /// Tiltfile paths whose windows were open at last quit. Empty means a
    /// first launch, or the user quit with every project window closed.
    public static func atLaunch(recordedOpenPaths: [String]) -> DashboardVisibility {
        recordedOpenPaths.isEmpty ? .show : .leaveClosed
    }
}
