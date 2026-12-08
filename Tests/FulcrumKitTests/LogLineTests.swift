import Foundation
import Testing
@testable import FulcrumKit

@Test func decodesTheVerifiedLineShape() throws {
    let json = #"{"time":"2026-08-11T18:27:47+08:00","resource":"server","level":"info","message":"tick","spanID":"localserve:1","progressID":"","buildEvent":"","source":"runtime"}"#
    let line = try JSONDecoder().decode(LogLine.self, from: Data(json.utf8))
    #expect(line.resource == "server")
    #expect(line.level == .info)
    #expect(line.source == .runtime)
    #expect(line.message == "tick")
}

@Test func aTiltLevelMessageHasAnEmptyResource() throws {
    // Tilt-level messages such as "Tilt started on http://localhost:10350/"
    // arrive with resource: "" — not attached to any particular resource.
    let json = #"{"time":"2026-08-11T18:27:47+08:00","resource":"","level":"info","message":"Tilt started on http://localhost:10350/","spanID":"","progressID":"","buildEvent":"","source":"runtime"}"#
    let line = try JSONDecoder().decode(LogLine.self, from: Data(json.utf8))
    #expect(line.resource == "")
    #expect(line.message == "Tilt started on http://localhost:10350/")
}

@Test func anUnknownLevelIsPreservedNotDropped() throws {
    // level: "trace" -> .other("trace"), and the line still decodes rather
    // than being dropped by a closed enum.
    let json = #"{"time":"2026-08-11T18:27:47+08:00","resource":"server","level":"trace","message":"x","spanID":"","progressID":"","buildEvent":"","source":"runtime"}"#
    let line = try JSONDecoder().decode(LogLine.self, from: Data(json.utf8))
    #expect(line.level == .other("trace"))
}

@Test func anUnknownSourceIsPreservedNotDropped() throws {
    // source: "exec" -> .other("exec"), and the line still decodes rather
    // than being dropped by a closed enum — same rationale as LogLevel's
    // fallback, mirrored here since the spec required both.
    let json = #"{"time":"2026-08-11T18:27:47+08:00","resource":"server","level":"info","message":"x","spanID":"","progressID":"","buildEvent":"","source":"exec"}"#
    let line = try JSONDecoder().decode(LogLine.self, from: Data(json.utf8))
    #expect(line.source == .other("exec"))
}

@Test func timestampsCarryTheirZoneOffset() throws {
    // "+08:00" is the user's zone; a parser that assumed "Z" would shift
    // every line 8 hours.
    let json = #"{"time":"2026-08-11T18:27:47+08:00","resource":"server","level":"info","message":"tick","spanID":"","progressID":"","buildEvent":"","source":"runtime"}"#
    let line = try JSONDecoder().decode(LogLine.self, from: Data(json.utf8))

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
    let expected = try #require(
        calendar.date(from: DateComponents(year: 2026, month: 8, day: 11, hour: 18, minute: 27, second: 47))
    )

    #expect(line.time == expected)
}

@Test func logLineDecodesFractionalSecondTimestampsWithoutTruncating() throws {
    // tilt's log timestamps have no fractional seconds
    // ("2026-08-11T18:27:47+08:00"); the apiserver's have six ("...:47.168097Z").
    // Foundation's no-fraction parser rejected the second shape up to macOS 15
    // and silently truncates it from macOS 26, so a single parser would drop
    // or round the line depending on the user's OS. Both shapes must decode,
    // and the sub-second part must survive.
    let plainJSON = #"{"time":"2026-08-11T18:27:47+08:00","resource":"","level":"info","message":"x","spanID":"","progressID":"","buildEvent":"","source":"runtime"}"#
    let plain = try JSONDecoder().decode(LogLine.self, from: Data(plainJSON.utf8))
    #expect(plain.time == Date(timeIntervalSince1970: 1_786_444_067))

    let fractionalJSON = #"{"time":"2026-08-11T10:27:47.168097Z","resource":"","level":"info","message":"x","spanID":"","progressID":"","buildEvent":"","source":"runtime"}"#
    let fractional = try JSONDecoder().decode(LogLine.self, from: Data(fractionalJSON.utf8))
    #expect(abs(fractional.time.timeIntervalSince(plain.time) - 0.168097) < 0.000_01)
}
