import Foundation
import Testing
@testable import FulcrumKit

@Test func terminationClosesPreserveBothProjectsForRestore() {
    let defaults = TestUserDefaults.fresh()
    var persistence = OpenProjectsPersistence()
    let north = "/tmp/northwind/Tiltfile"
    let south = "/tmp/southwind/Tiltfile"
    persistence.save([south, north], to: defaults)

    persistence.prepareForTermination([south, north], to: defaults)
    persistence.save([south], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults) == [north, south])
    // Even a repeated termination callback must keep the original snapshot.
    persistence.prepareForTermination([south], to: defaults)
    persistence.save([], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults) == [north, south])
    #expect(persistence.isTerminating)
}

@Test func userCloseBeforeQuitRestoresOnlyTheRemainingProject() {
    let defaults = TestUserDefaults.fresh()
    var persistence = OpenProjectsPersistence()
    let north = "/tmp/northwind/Tiltfile"
    let south = "/tmp/southwind/Tiltfile"
    persistence.save([north, south], to: defaults)

    persistence.save([south], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults) == [south])
    #expect(!persistence.isTerminating)

    persistence.prepareForTermination([south], to: defaults)
    persistence.save([], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults) == [south])
}

@Test func closingEveryProjectBeforeQuitLeavesNothingToRestore() {
    let defaults = TestUserDefaults.fresh()
    var persistence = OpenProjectsPersistence()
    persistence.save(["/tmp/northwind/Tiltfile", "/tmp/southwind/Tiltfile"], to: defaults)
    persistence.save([], to: defaults)
    persistence.prepareForTermination([], to: defaults)
    #expect(OpenProjectsRecord.load(from: defaults).isEmpty)
}
