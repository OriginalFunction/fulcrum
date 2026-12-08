import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Row-churn attribution harness
//
// Measures the hang `docs/superpowers/specs/2026-08-18-fulcrum-log-row-churn.md`
// describes, on the FulcrumKit side only — no SwiftUI, no app, fully
// deterministic and repeatable. The spec names two candidate mechanisms and
// refuses to design a fix until one is shown to dominate:
//
//   (A) SwiftUI view-identity churn — `ForEach(pane.rows)` reconstructing a
//       row's view (and re-running `ANSI.parse` inside `LogLineRow` and the
//       AttributeGraph layout that follows) whenever a row's `LogRow.ID`
//       is new.
//   (B) Model-side re-derivation — `LogPaneModel.detectedRows` walking the
//       buffer through `JSONBlock.detect` and `SeverityScanner` again.
//
// This file answers the specific question the task brief poses about (B):
// does `detectedRows` memoize per LINE (in which case a tick with only a
// few new lines would be cheap), or does it re-walk the WHOLE buffer every
// time its cache invalidates? The answer, established below by counting
// real invocations rather than by reading the source alone: it re-walks the
// whole buffer. There is no per-line result cache anywhere in the chain
// (`JSONBlock.detect(in:)`, `SeverityScanner.scan(_:)`) — the only cache is
// `LogPaneModel.cachedDetection`, keyed on `linesGeneration`, i.e. per TICK,
// not per line.
//
// Counted, never timed — this project's standing rule (see
// `LogPaneModel.rowsRecomputeCount`'s doc comment: eight timing-shaped tests
// already replaced for flaking, and instrumentation placed INSIDE a
// measurement has previously inflated its own results by ~16 points). Every
// assertion below is an operation count or an identity-set count, nothing
// is timed, and the counters used (`JSONBlock.BraceScanCounter`,
// `SeverityScanner.ANSIParseCounter`, `InvocationCounter`) already existed
// for exactly this purpose before this file was added — see
// `InvocationCounter`'s own doc comment.
//
// See `.superpowers/sdd/2026-08-18-row-churn/attribution.md` for how these
// counts combine with the tick cadence (`LogRouter.tickInterval`, fixed at
// 150ms below `floodedOccupancy`) into a per-second cost estimate, and for
// the companion `sample`-profiling evidence this file cannot produce on its
// own (mechanism (A) requires the real SwiftUI view; see that report for
// method and numbers).

/// Builds a plain, non-JSON line matching the shape the hang investigation's
/// firehose actually used to reproduce the hang
/// (`.superpowers/sdd/2026-08-18-fulcrum-log-panes/hang-investigation.md`:
/// `while true; do <50 echoes>; sleep 0.1; done`) — short, ANSI-free, not
/// JSON. `JSONBlock.detect` therefore falls through to a plain `.line` row
/// for every one of them, which measures the CHEAPEST realistic per-line
/// cost, not JSON's extra parsing work — a fair floor for "how much does one
/// full-buffer rescan cost", since real streams also carry plenty of
/// non-JSON lines.
private func firehoseLine(_ n: Int, resource: String = "stress-firehose") -> LogLine {
    line(message: "firehose line \(n)", resource: resource)
}

// MARK: - Does detection memoize per line?

@Test func jsonBlockDetectDoesNotMemoizePerLine_rescansEveryLineOnEveryCall() {
    // Two independent calls over the SAME 1,000-line snapshot (1,000 —
    // `hang-investigation.md`'s stated buffer capacity). If `detect(in:)`
    // remembered anything about a line across calls, the second call's scan
    // count would be lower than the first's for lines it had already seen.
    // It is not: every call re-scans every line it is given, however many
    // times an identical line has already been scanned.
    let lines = buffered((0..<1_000).map { firehoseLine($0) })

    let firstCall = JSONBlock.BraceScanCounter()
    _ = JSONBlock.detect(in: lines, countingBraceScansInto: firstCall)
    #expect(firstCall.count == 1_000, "first call scans every line exactly once")

    let secondCall = JSONBlock.BraceScanCounter()
    _ = JSONBlock.detect(in: lines, countingBraceScansInto: secondCall)
    #expect(
        secondCall.count == 1_000,
        "second call over the IDENTICAL lines re-scans every one of them again — nothing was remembered from the first call"
    )
}

// MARK: - Is a tick's cost driven by occupancy, or by how many lines are new?

@Test func perTickDetectionCostDependsOnlyOnOccupancyNeverOnHowManyLinesAreNew() {
    // A fixed-capacity ring buffer holds the same COUNT of lines regardless
    // of arrival rate — 1,000 lines whether 1 of them arrived this tick
    // (≈4 lines/sec's ~0.6/tick average) or 90 did (≈600 lines/sec's
    // 90/tick, the spec's own figure). `detect(in:)` takes only the
    // resulting snapshot, with no way to know — or ask — which of those
    // 1,000 lines are new since the last tick. So if the cost that produces
    // `rows` scales with OCCUPANCY rather than with arrival rate, two
    // snapshots of the same size must cost the same to rescan. They do.
    let occupancy = 1_000
    let lowChurnTickSnapshot = buffered((0..<occupancy).map { firehoseLine($0) })
    let highChurnTickSnapshot = buffered((0..<occupancy).map { firehoseLine($0, resource: "different-content-\($0)") })

    let lowChurnCounter = JSONBlock.BraceScanCounter()
    _ = JSONBlock.detect(in: lowChurnTickSnapshot, countingBraceScansInto: lowChurnCounter)

    let highChurnCounter = JSONBlock.BraceScanCounter()
    _ = JSONBlock.detect(in: highChurnTickSnapshot, countingBraceScansInto: highChurnCounter)

    #expect(lowChurnCounter.count == occupancy)
    #expect(highChurnCounter.count == occupancy)
    #expect(
        lowChurnCounter.count == highChurnCounter.count,
        "one tick's detection cost is a pure function of buffer OCCUPANCY (1,000 either way) — arrival rate never enters it"
    )
}

@Test func severityScanningCostIsAlsoOccupancyBound_notChurnBound() {
    // Same claim as above, for the OTHER half of `detectedRows` — scoring.
    // `SeverityScanner.scan` makes exactly one `ANSI.parse` call per `.line`
    // row (its own doc comment's "Cost" section states this), so scoring a
    // 1,000-row snapshot costs 1,000 parses every tick that snapshot is
    // rescanned — whether the tick that invalidated the cache carried 1 new
    // line or 90.
    let occupancy = 1_000
    let snapshot = buffered((0..<occupancy).map { firehoseLine($0) })
    let rows = JSONBlock.detect(in: snapshot)
    #expect(rows.count == occupancy, "plain firehose lines never form JSON blocks, so row count equals line count here")

    let counter = SeverityScanner.ANSIParseCounter()
    for row in rows { _ = SeverityScanner.scan(row, countingANSIParsesInto: counter) }
    #expect(
        counter.count == occupancy,
        "scoring a 1,000-row snapshot is 1,000 ANSI.parse calls, regardless of how many of those rows are new this tick"
    )
}

// MARK: - Confirmed at the model level: one recompute per non-empty tick

@Test @MainActor func paneRecomputesDetectionExactlyOncePerNonEmptyTick_regardlessOfHowManyLinesArrived() {
    // Grounds the two static-cost tests above in `LogPaneModel`'s actual
    // runtime behaviour: `detectionRecomputeCount` — the existing test seam
    // for "how many times `JSONBlock.detect` + `SeverityScanner` actually
    // ran" (see its doc comment) — advances by exactly 1 per tick that had
    // ANY new lines and was then READ, never by more for a tick with more
    // lines, and by 0 for a tick with none (the `pendingLineCount == 0`
    // early return in `refreshIfNeeded()`). The recompute is lazy — it only
    // happens on a `rows`/`errorCount` read, exactly like the real pane:
    // `refreshIfNeeded()` only bumps `linesGeneration`, and `LogPaneView`'s
    // `body` is what reads `pane.rows` every render, so `_ = pane.rows`
    // below stands in for that render.
    let pane = LogPaneModel(streaming: StubLogStreaming(), capacity: 1_000)
    for i in 0..<1_000 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    _ = pane.rows
    let baseline = pane.detectionRecomputeCount

    // One new line this tick — ≈4 lines/sec's average (0.6/tick).
    pane.receive(firehoseLine(1_000))
    pane.refreshIfNeeded()
    _ = pane.rows
    #expect(pane.detectionRecomputeCount == baseline + 1)

    // Ninety new lines this tick — ≈600 lines/sec's, the spec's own figure.
    for i in 1_001...1_090 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    _ = pane.rows
    #expect(
        pane.detectionRecomputeCount == baseline + 2,
        "one recompute for the whole tick, whether it carried 1 line or 90 — the cache invalidates per TICK, not per line"
    )

    // Zero new lines this tick: no recompute at all.
    pane.refreshIfNeeded()
    _ = pane.rows
    #expect(pane.detectionRecomputeCount == baseline + 2, "a tick with nothing new costs nothing")
}

// MARK: - The fix: a tick's SCAN cost tracks new lines, not buffer occupancy
//
// Everything above this point measures the DEFECT. This is the fix's own
// deliverable, per the fix task's brief: "A test asserting that a tick scans
// ~90 lines rather than ~1,000." `detectionLineScanCount` is the same
// counting seam as `detectionRecomputeCount` above, extended one level
// deeper — it accumulates however many lines `IncrementalRowDetector`
// actually handed to `JSONBlock.detect(in:countingBraceScansInto:)` on each
// recompute, which is no longer the whole buffer.

@Test @MainActor func anIncrementalTickScansNewLinesNotTheWholeBuffer() {
    let pane = LogPaneModel(streaming: StubLogStreaming(), capacity: 1_000)
    for i in 0..<1_000 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    _ = pane.rows

    // The very first detection has nothing committed yet to build on, so it
    // is necessarily a full walk — a ONE-TIME cost, not what this test is
    // about. Confirms the harness's own assumption rather than asserting
    // anything about the fix.
    let afterFirstFill = pane.detectionLineScanCount
    #expect(afterFirstFill == 1_000, "the cold first fill has no committed prefix to reuse")

    // 90 new lines this tick — 600 lines/sec's figure, the spec's own stated
    // degradation rate, into what is STILL a 1,000-line-occupancy buffer.
    for i in 1_000..<1_090 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    _ = pane.rows
    let scannedForNinety = pane.detectionLineScanCount - afterFirstFill

    // Bounded by 90 new lines plus `IncrementalRowDetector`'s pending margin
    // (`JSONBlock.maxBlockLines`, 200) — nowhere near the pre-fix buffer-
    // sized ~1,000 the same tick shape cost before this file's first test.
    #expect(
        scannedForNinety < 400,
        "a tick carrying 90 new lines into a 1,000-line buffer scanned \(scannedForNinety) lines — expected well under the buffer's ~1,000 occupancy"
    )
    #expect(scannedForNinety >= 90, "must have looked at least at the 90 genuinely new lines")

    // A SECOND successive tick of the same shape must cost about the same
    // again — proving this is the STEADY STATE, not a one-off warm cache
    // that creeps back toward the buffer size as the buffer keeps growing.
    for i in 1_090..<1_180 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    _ = pane.rows
    let scannedForSecondNinety = pane.detectionLineScanCount - afterFirstFill - scannedForNinety
    #expect(
        scannedForSecondNinety < 400,
        "a second successive 90-new-line tick scanned \(scannedForSecondNinety) — should stay bounded, not creep up with occupancy"
    )
}

@Test @MainActor func anIncrementalTickAtOneLineASecondCostsEvenLess() {
    // The other end of the spec's own two data points (`~4 lines/sec`): a
    // single new line per tick should cost close to 1 brace-scan, not
    // ~1,000 — the pre-fix cost for ANY non-empty tick regardless of size.
    let pane = LogPaneModel(streaming: StubLogStreaming(), capacity: 1_000)
    for i in 0..<1_000 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    _ = pane.rows
    let afterFirstFill = pane.detectionLineScanCount

    pane.receive(firehoseLine(1_000))
    pane.refreshIfNeeded()
    _ = pane.rows
    let scannedForOne = pane.detectionLineScanCount - afterFirstFill

    #expect(scannedForOne >= 1)
    #expect(
        scannedForOne < 210,
        "one new line scanned \(scannedForOne) — bounded by 1 new line plus the pending margin, not by the 1,000-line buffer"
    )
}

// MARK: - Row-identity churn: does it really match the spec's own figures?

@Test @MainActor func rowIdentityChurnPerTickMatchesTheSpecsOwnFigures() {
    // The other half of the attribution: how many row IDENTITIES change per
    // tick — the input to mechanism (A), `ForEach(pane.rows)`'s diff.
    // Measured here via the public `rows`/`receive`/`refreshIfNeeded` API,
    // with no SwiftUI involved — `LogRow.ID` equality is enough.
    let pane = LogPaneModel(streaming: StubLogStreaming(), capacity: 1_000)
    for i in 0..<1_000 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    let idsBeforeLowChurn = Set(pane.rows.map(\.id))

    pane.receive(firehoseLine(1_000))
    pane.refreshIfNeeded()
    let idsAfterLowChurn = Set(pane.rows.map(\.id))
    let lowChurnCount = idsAfterLowChurn.subtracting(idsBeforeLowChurn).count
    #expect(lowChurnCount == 1, "≈4 lines/sec averages 0.6 new lines per 150ms tick — the spec states '~0-1 new identities'")

    for i in 1_001...1_090 { pane.receive(firehoseLine(i)) }
    pane.refreshIfNeeded()
    let idsAfterHighChurn = Set(pane.rows.map(\.id))
    let highChurnCount = idsAfterHighChurn.subtracting(idsAfterLowChurn).count
    #expect(highChurnCount == 90, "600 lines/sec × 150ms tick = 90 — exactly the spec's own figure")
}
