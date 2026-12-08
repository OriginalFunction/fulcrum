import Foundation
import Testing
@testable import FulcrumKit

@Test func showingANewProjectReportsANewOpen() {
    var presence = ProjectWindowPresence()
    let didOpen = presence.windowDidOpen("/tmp/northwind/Tiltfile")
    #expect(didOpen)
    #expect(presence.openProjectIDs == ["/tmp/northwind/Tiltfile"])
    #expect(presence.isOpen("/tmp/northwind/Tiltfile"))
}

/// The whole point of `showWindow(for:)` being open-or-focus: asking to show
/// a project that is already open must never register a second entry. If
/// `windowDidOpen` reported `true` here (as it would if it just always
/// returned `true`, or always inserted without checking membership first),
/// the registry above it would construct a second `NSWindow` for the same
/// project.
@Test func showingAnAlreadyOpenProjectReportsNoNewOpen() {
    var presence = ProjectWindowPresence()
    _ = presence.windowDidOpen("/tmp/northwind/Tiltfile")
    let secondCall = presence.windowDidOpen("/tmp/northwind/Tiltfile")
    #expect(!secondCall)
    #expect(presence.openProjectIDs == ["/tmp/northwind/Tiltfile"])
}

@Test func closingAnOpenProjectRemovesItAndReportsTrue() {
    var presence = ProjectWindowPresence()
    _ = presence.windowDidOpen("/tmp/northwind/Tiltfile")
    let didClose = presence.windowWillClose("/tmp/northwind/Tiltfile")
    #expect(didClose)
    #expect(presence.openProjectIDs.isEmpty)
    #expect(!presence.isOpen("/tmp/northwind/Tiltfile"))
}

@Test func closingAProjectThatWasNeverOpenReportsFalseAndChangesNothing() {
    var presence = ProjectWindowPresence()
    _ = presence.windowDidOpen("/tmp/northwind/Tiltfile")
    let didClose = presence.windowWillClose("/tmp/other/Tiltfile")
    #expect(!didClose)
    #expect(presence.openProjectIDs == ["/tmp/northwind/Tiltfile"])
}

/// Two distinct projects are two distinct open windows — this is the case
/// that discriminates "keyed on `Project.ID`" from a scheme that (say)
/// tracked only a single boolean "something is open."
@Test func twoDifferentProjectsAreBothTrackedIndependently() {
    var presence = ProjectWindowPresence()
    _ = presence.windowDidOpen("/tmp/northwind/Tiltfile")
    _ = presence.windowDidOpen("/tmp/southwind/Tiltfile")
    #expect(Set(presence.openProjectIDs) == ["/tmp/northwind/Tiltfile", "/tmp/southwind/Tiltfile"])

    _ = presence.windowWillClose("/tmp/northwind/Tiltfile")
    #expect(presence.openProjectIDs == ["/tmp/southwind/Tiltfile"])
    #expect(presence.isOpen("/tmp/southwind/Tiltfile"))
    #expect(!presence.isOpen("/tmp/northwind/Tiltfile"))
}
