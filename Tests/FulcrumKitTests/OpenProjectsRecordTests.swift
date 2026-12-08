import Foundation
import Testing
@testable import FulcrumKit

@Test func loadingWithNothingSavedYieldsAnEmptyList() {
    let defaults = TestUserDefaults.fresh()
    #expect(OpenProjectsRecord.load(from: defaults).isEmpty)
}

@Test func savedPathsRoundTrip() {
    let defaults = TestUserDefaults.fresh()
    OpenProjectsRecord.save(["/tmp/northwind/Tiltfile", "/tmp/southwind/Tiltfile"], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults) == ["/tmp/northwind/Tiltfile", "/tmp/southwind/Tiltfile"])
}

/// Saving an empty list must actually clear whatever was there before — a
/// real scenario, not a corner case: it's what happens when the user closes
/// every project window before quitting, and launch must not resurrect
/// windows from a stale, un-overwritten value.
@Test func savingAnEmptyListClearsAPreviouslySavedOne() {
    let defaults = TestUserDefaults.fresh()
    OpenProjectsRecord.save(["/tmp/northwind/Tiltfile"], to: defaults)
    OpenProjectsRecord.save([], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults).isEmpty)
}
