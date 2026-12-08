import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Harness
//
// Local to this file, per this project's "no shared test fixtures" rule —
// `LogLine.fixture` and `makeInstance` below are not reused from any other
// test file, even though similarly-named helpers exist there too.

private extension LogLine {
    /// A minimal `LogLine`, keyed on the two fields this file's tests care
    /// about: `time` (the watermark identity) and `text` (an alias for
    /// `message`, read below). Every other field is a fixed, uninteresting
    /// value.
    static func fixture(at time: Date = Date(timeIntervalSince1970: 0), resource: String = "server", text: String) -> LogLine {
        LogLine(time: time, resource: resource, level: .info, source: .runtime, message: text, spanID: "")
    }

    /// Reads `merged.map(\.text)` closer to what the assertions are actually
    /// claiming ("these lines, in this order") than `\.message` would.
    var text: String { message }
}

private func makeInstance(port: Int) -> TiltInstance {
    TiltInstance(entry: Kubeconfig.Entry(
        name: "tilt-\(port)",
        port: port,
        server: URL(string: "https://127.0.0.1:\(port + 45000)")!,
        certificateAuthorityPEM: Data(),
        token: "t"
    ))
}

/// tilt's own `--json` timestamp shape (see `LogLine`'s doc comment):
/// RFC3339, no fractional seconds, a real zone offset. `LogLine.Decodable`
/// only accepts this shape, so canned output for `StubHistoryStreaming` has
/// to be formatted with it, not with a default `Date` description.
private let historyTimestampFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

/// One line of tilt's `--json` log output, built FROM a `LogLine` rather than
/// typed out by hand, so `StubHistoryStreaming` can hand a list of `LogLine`
/// values straight to `LogStreamer.history`'s real JSON decoding path.
private func jsonLine(for line: LogLine) -> String {
    #"""
    {"time":"\#(historyTimestampFormat.format(line.time))","resource":"\#(line.resource)","level":"\#(line.level.rawValue)","message":"\#(line.message)","spanID":"\#(line.spanID)","progressID":"","buildEvent":"","source":"\#(line.source.rawValue)"}
    """#
}

/// A `LogStreamer` whose one-shot history child is `StubCommandRunner`,
/// printing `lines` as canned JSON instead of shelling out. Deliberately a
/// thin wrapper around the REAL `LogStreamer`, not a hand-rolled
/// reimplementation of `history`'s filtering — a hand-rolled double would
/// make `historyDiscardsLinesTiltReturnedForOtherResources` below pass no
/// matter what production's own client-side filter did, which is exactly the
/// gap Step 8's mutation is supposed to catch.
private struct StubHistoryStreaming {
    private let streamer: LogStreamer

    init(lines: [LogLine]) {
        let output = lines.map(jsonLine(for:)).joined(separator: "\n")
        streamer = LogStreamer(
            binary: URL(fileURLWithPath: "/usr/bin/true"),
            historyRunner: StubCommandRunner(output: output)
        )
    }

    func history(instance: TiltInstance, scope: LogScope, tail: Int) async throws -> [LogLine] {
        try await streamer.history(instance: instance, scope: scope, tail: tail)
    }
}

// MARK: - BackfillJoin.merge

@Test func anOverlappingBackfillEmitsEachLineExactlyOnce() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let history = (0..<10).map { LogLine.fixture(at: t0.addingTimeInterval(Double($0)), text: "line \($0)") }
    // Live picked up midway: lines 6..9 arrived on the follow stream too.
    let live = (6..<10).map { LogLine.fixture(at: t0.addingTimeInterval(Double($0)), text: "line \($0)") }

    let merged = BackfillJoin.merge(history: history, live: live)

    #expect(merged.map(\.text) == (0..<6).map { "line \($0)" })
}

@Test func twoHistoryLinesSharingTheWatermarkTimestampAreBothKept() {
    let t = Date(timeIntervalSince1970: 2_000)
    let history = [
        LogLine.fixture(at: t, text: "same instant A"),
        LogLine.fixture(at: t, text: "same instant B"),
    ]
    let live = [LogLine.fixture(at: t, text: "same instant B")]

    let merged = BackfillJoin.merge(history: history, live: live)

    #expect(merged.map(\.text) == ["same instant A"])
}

@Test func anEmptyLiveBufferKeepsTheWholeHistory() {
    let history = (0..<5).map { LogLine.fixture(at: Date(timeIntervalSince1970: Double($0)), text: "h\($0)") }
    #expect(BackfillJoin.merge(history: history, live: []).count == 5)
}

// MARK: - LogStreamer.history's client-side filter

@Test func historyDiscardsLinesTiltReturnedForOtherResources() async throws {
    // tilt's positional filter over-returns; measured 194/200 on a real
    // instance, the other 6 belonging to resources never asked for.
    let streaming = StubHistoryStreaming(lines: [
        .fixture(resource: "tenant-service", text: "wanted 1"),
        .fixture(resource: "platform-backend", text: "NOT asked for"),
        .fixture(resource: "tenant-service", text: "wanted 2"),
    ])

    let history = try await streaming.history(
        instance: makeInstance(port: 10350), scope: LogScope(resources: ["tenant-service"])!, tail: 100
    )

    #expect(history.map(\.text) == ["wanted 1", "wanted 2"])
}

// Task 4's own extension: a scope naming SEVERAL resources still only keeps
// lines belonging to one of them, dropping everything else — the same
// contract as the single-resource case above, now exercised with more than
// one requested name. This is Step 1 of task-4-brief.md: it must fail
// against a client-side filter that only checks `first`, or that is missing
// entirely (see Step 6's mutation).
@Test func historyForATwoResourceScopeKeepsBothAndDropsOthers() async throws {
    let streaming = StubHistoryStreaming(lines: [
        .fixture(resource: "tenant-service", text: "wanted from tenant-service"),
        .fixture(resource: "platform-backend", text: "NOT asked for"),
        .fixture(resource: "platform-frontend", text: "wanted from platform-frontend"),
        .fixture(resource: "platform-backend", text: "also NOT asked for"),
    ])

    let history = try await streaming.history(
        instance: makeInstance(port: 10350),
        scope: LogScope(resources: ["tenant-service", "platform-frontend"])!,
        tail: 100
    )

    #expect(history.map(\.text) == ["wanted from tenant-service", "wanted from platform-frontend"])
}

// A whole-instance scope matches every resource (`LogScope.matches(_:)` is
// unconditionally `true` for it), so the client-side filter must be a no-op
// for it — nothing gets dropped just because it belongs to some resource.
@Test func historyForAWholeInstanceScopeKeepsEveryResource() async throws {
    let streaming = StubHistoryStreaming(lines: [
        .fixture(resource: "tenant-service", text: "one"),
        .fixture(resource: "platform-backend", text: "two"),
        .fixture(resource: "(Tiltfile)", text: "three"),
    ])

    let history = try await streaming.history(instance: makeInstance(port: 10350), scope: .wholeInstance, tail: 100)

    #expect(history.map(\.text) == ["one", "two", "three"])
}

@Test func historyRejectsANonPositiveTail() async throws {
    let streaming = StubHistoryStreaming(lines: [.fixture(resource: "tenant-service", text: "never")])

    for tail in [0, -1] {
        await #expect(throws: TiltActionError.self) {
            try await streaming.history(
                instance: makeInstance(port: 10350), scope: LogScope(resources: ["tenant-service"])!, tail: tail
            )
        }
    }
}
