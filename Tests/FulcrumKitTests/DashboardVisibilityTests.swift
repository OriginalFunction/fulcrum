import Testing
@testable import FulcrumKit

/// Launch shows the Dashboard only when no project window was saved. A
/// non-empty record means the user quit with windows open, and those are
/// what launch restores — the Dashboard stays closed until they ask for it
/// or the last of those windows closes. Inverting the check would show the
/// list on top of the restored windows, which is the launch behaviour this
/// replaces only for the empty case.
@Test func launchShowsTheDashboardWhenNothingWasRestored() {
    #expect(DashboardVisibility.atLaunch(recordedOpenPaths: []) == .show)
}

@Test func launchLeavesTheDashboardClosedWhenAProjectWindowWasSaved() {
    let saved = ["/tmp/northwind/Tiltfile", "/tmp/southwind/Tiltfile"]
    #expect(DashboardVisibility.atLaunch(recordedOpenPaths: saved) == .leaveClosed)
}
