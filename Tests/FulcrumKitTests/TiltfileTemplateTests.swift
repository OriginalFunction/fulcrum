import Foundation
import Testing
@testable import FulcrumKit

private func makeTempDirectory() throws -> URL {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func writingATemplateCreatesATiltfileWithTheExactBody() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let written = try TiltfileTemplate.write(to: dir)

    #expect(written == dir.appending(path: "Tiltfile"))
    #expect(try String(contentsOf: written, encoding: .utf8) == TiltfileTemplate.body)
}

/// The load-bearing behaviour: `write(to:)` refuses to overwrite a Tiltfile
/// already there, and the original content survives byte-for-byte.
///
/// Mutating `write(to:)` to overwrite unconditionally fails both
/// expectations here.
@Test func writingATemplateRefusesToClobberAnExistingTiltfile() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appending(path: "Tiltfile")
    try "existing content".write(to: path, atomically: true, encoding: .utf8)

    #expect(throws: TiltfileTemplate.WriteError.alreadyExists) {
        try TiltfileTemplate.write(to: dir)
    }
    #expect(try String(contentsOf: path, encoding: .utf8) == "existing content")
}

/// The test's own name must be provable against real content, not merely
/// "the file is non-empty" — the brief's own bar for this test. Asserts on
/// the two things the template promises: it names the file it is, and it
/// shows the shape of a Tiltfile via `docker_build`/`k8s_yaml`, both
/// commented out rather than invented as real resources.
@Test func theTemplateBodyNamesTheFileAndShowsExampleDirectivesCommentedOut() {
    let body = TiltfileTemplate.body
    #expect(body.hasPrefix("# Tiltfile"))
    #expect(body.contains("# docker_build("))
    #expect(body.contains("# k8s_yaml("))
    // Every non-comment line is blank — nothing here actually runs, which is
    // the whole point of a scaffold that must not invent a resource.
    let liveLines = body
        .split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
    #expect(liveLines.isEmpty)
}

@Test func theTemplateBodyUsesOnlyLFLineEndings() {
    #expect(!TiltfileTemplate.body.contains("\r"))
}
