import Foundation
import Testing
@testable import FulcrumKit

@Test func displayPathsAbbreviateTheCurrentHomeDirectory() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(home.abbreviatedPath == "~")
    #expect("\(home)/Code/contoso/Tiltfile".abbreviatedPath == "~/Code/contoso/Tiltfile")
}

@Test func displayPathsPreservePathsOutsideHome() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect("/Users/Shared/Code/contoso/Tiltfile".abbreviatedPath == "/Users/Shared/Code/contoso/Tiltfile")
    // Sharing a string prefix with home does not make a path a home child.
    #expect("\(home)-other/Tiltfile".abbreviatedPath == "\(home)-other/Tiltfile")
    #expect("Code/contoso/Tiltfile".abbreviatedPath == "Code/contoso/Tiltfile")
}

@Test func launchAlertsAbbreviatePathsWithoutChangingErrorPayloads() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let path = home.appending(path: "Code/contoso/Tiltfile").path
    let missing = TiltLaunchError.tiltfileMissing(path)
    #expect(missing.userFacingMessage == "There is no Tiltfile at ~/Code/contoso/Tiltfile.")
    #expect(missing == .tiltfileMissing(path))

    let binary = home.appending(path: "bin/tilt")
    let spawn = TiltLaunchError.spawnFailed(binary: binary, reason: "permission denied")
    #expect(spawn.userFacingMessage == "Could not launch ~/bin/tilt: permission denied")
    #expect(spawn == .spawnFailed(binary: binary, reason: "permission denied"))
}
