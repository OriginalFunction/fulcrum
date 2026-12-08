import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Harness
//
// `IncrementalRowDetector` only ever changes ONE thing about
// `JSONBlock.detect(in:)`'s answer: WHEN it is called and over how much of
// the buffer. Its correctness claim is therefore an EQUIVALENCE claim — at
// every simulated tick, incremental detection must answer exactly what a
// fresh, full `JSONBlock.detect(in:)` over that same tick's buffer snapshot
// would. `assertIncrementalMatchesFullDetectionAtEveryTick` is the one
// assertion every test below is built from.

/// Feeds `batches` into a fresh `LogBuffer` of `capacity`, one batch per
/// simulated refresh tick, and after every tick compares the detector's
/// result against a fresh, full `JSONBlock.detect(in:)` over whatever the
/// buffer currently holds — post-eviction, exactly what `LogPaneModel.lines`
/// would be at that tick. A mismatch at ANY tick fails, not just the final
/// one: a block that is temporarily mis-rendered while still streaming in is
/// exactly the class of bug this type exists to avoid.
private func assertIncrementalMatchesFullDetectionAtEveryTick(
    _ batches: [[LogLine]], capacity: Int = 1_000,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    var buffer = LogBuffer(capacity: capacity)
    var detector = IncrementalRowDetector()

    for (tickIndex, batch) in batches.enumerated() {
        for entry in batch { buffer.append(entry) }
        let currentLines = buffer.lines

        let (incrementalRows, incrementalErrorCount, _) = detector.detect(in: currentLines)
        let groundTruthRows = JSONBlock.detect(in: currentLines).map(ScoredRow.init(scoring:))
        let groundTruthErrorCount = groundTruthRows.reduce(into: 0) { count, row in if row.isFailure { count += 1 } }

        #expect(
            incrementalRows == groundTruthRows,
            "tick \(tickIndex) (buffer holds \(currentLines.count) lines) diverged from full re-detection",
            sourceLocation: sourceLocation
        )
        #expect(
            incrementalErrorCount == groundTruthErrorCount,
            "tick \(tickIndex) error count diverged from full re-detection",
            sourceLocation: sourceLocation
        )
    }
}

// MARK: - A block straddling the tick boundary

@Test func aBlockThatStraddlesTheTickBoundaryStillCollapsesOnceItCloses() {
    // The crux the fix's design has to get right: the opener arrives on one
    // tick, the rest — including the closing brace — on a later one. A naive
    // per-line cache that remembered "this opener's line is just a `.line`
    // row" (true of THAT tick's incomplete view) would never revisit it once
    // the closer streamed in.
    let header = line(message: "[09:17:29] Triggering metrics-collection...")
    let batches: [[LogLine]] = [
        [header, line(message: "res: {")],
        [line(message: #"  "statusCode": 200,"#)],
        [line(message: #"  "headers": {}"#), line(message: "}")],
        [line(message: "unrelated line after the block")],
    ]
    assertIncrementalMatchesFullDetectionAtEveryTick(batches)
}

@Test func aBlockSplitAcrossManyTicksOneLineAtATimeStillCollapses() {
    // The extreme version of the above: every single line of a multi-line
    // block arrives on its own tick, so the pending candidate is re-examined
    // on every one of them before it finally closes.
    var batches: [[LogLine]] = [[line(message: "res: {")]]
    for i in 0..<8 {
        batches.append([line(message: #"  "field\#(i)": \#(i),"#)])
    }
    batches.append([line(message: #"  "done": true"#)])
    batches.append([line(message: "}")])
    batches.append([line(message: "unrelated")])
    assertIncrementalMatchesFullDetectionAtEveryTick(batches)
}

@Test func aBlockThatNeverClosesWithinTheCapStraddlingTicksFallsBackPermanently() {
    // A process killed mid-write, streamed in across several ticks rather
    // than all at once. Once the buffer holds more than `maxBlockLines`
    // (200) lines after the opener with no closer, the candidate must fall
    // back to plain rows permanently — not stay "pending" forever, and not
    // retroactively reinterpret the lines that already rendered as ordinary
    // rows while it was still deciding.
    var batches: [[LogLine]] = [[line(message: "{")]]
    for tick in 0..<3 {
        batches.append((0..<80).map { i in line(message: "plain \(tick)-\(i)") })
    }
    assertIncrementalMatchesFullDetectionAtEveryTick(batches, capacity: 2_000)
}

@Test func aResourceBoundaryMidBlockAcrossATickSplitEndsTheBlock() {
    // The interleaving boundary (`JSONBlock.detect(in:)`'s own resource/span
    // check) still applies when the foreign line arrives on a LATER tick than
    // the opener it interrupts.
    let backend = { (message: String) in
        line(message: message, resource: "platform-backend", spanID: "dc:platform-backend")
    }
    let foreign = line(
        message: #"      "url": "/api/session","#,
        resource: "login-bff", spanID: "dc:login-bff"
    )
    let batches: [[LogLine]] = [
        [backend("    request: {"), backend(#"      "method": "GET","#)],
        [foreign, backend(#"      "statusCode": 304"#), backend("    }")],
    ]
    assertIncrementalMatchesFullDetectionAtEveryTick(batches)
}

@Test func manyMixedSmallTicksNeverDivergeFromFullDetection() {
    // Broad coverage: plain lines, compact one-line JSON objects, and
    // multi-line blocks (some split across a tick boundary, some not), over
    // many small ticks, at a capacity small enough to force repeated
    // eviction throughout — the steady-state shape a real fast stream
    // produces.
    var batches: [[LogLine]] = []
    for tick in 0..<40 {
        switch tick % 4 {
        case 0:
            batches.append((0..<3).map { i in line(message: "plain \(tick)-\(i)") })
        case 1:
            batches.append([line(message: #"{"tick":\#(tick),"ok":true}"#)])
        case 2:
            batches.append([line(message: "evt: {"), line(message: #"  "n": \#(tick)"#)])
        default:
            batches.append([line(message: "}"), line(message: "trailing \(tick)")])
        }
    }
    assertIncrementalMatchesFullDetectionAtEveryTick(batches, capacity: 40)
}

// MARK: - Eviction

@Test func fullyEvictedCommittedRowsAreDroppedWithoutAffectingSurvivors() {
    // Ordinary steady-state eviction: single-line rows scroll off the front
    // while later rows are untouched. Covered structurally by every
    // capacity-40 tick above too; this is the minimal, explicit version.
    var batches: [[LogLine]] = []
    for i in 0..<50 { batches.append([line(message: "line \(i)")]) }
    assertIncrementalMatchesFullDetectionAtEveryTick(batches, capacity: 10)
}

@Test func partialEvictionOfACommittedBlockReDetectsItsSurvivingLinesFromScratch() {
    // THE scenario the fix's design doc calls out by name: a multi-line
    // block gets committed (enough trailing lines arrive that
    // `IncrementalRowDetector` is sure of it), and only THEN does ring-buffer
    // eviction reach in and remove the block's first line while its other
    // three lines survive. `JSONBlock.detect(in:)` over the buffer's new,
    // shorter snapshot would see only "statusCode"/"headers"/"}" starting
    // fresh at depth zero — none of which independently reads as JSON — so
    // that is what must come out here too, not a stale reference to a block
    // whose opener no longer exists.
    let capacity = 210
    var buffer = LogBuffer(capacity: capacity)
    var detector = IncrementalRowDetector()

    let blockLines = [
        line(message: "res: {"),
        line(message: #"  "statusCode": 200,"#),
        line(message: #"  "headers": {}"#),
        line(message: "}"),
    ]
    for l in blockLines { buffer.append(l) }
    var (rows, _, _) = detector.detect(in: buffer.lines)
    guard case .block = rows.first?.row, rows.count == 1 else {
        Issue.record("expected the four lines to form one block before padding/eviction")
        return
    }
    let blockID = rows.first!.id

    // Pad well past `maxBlockLines` (200) so the block is definitely
    // COMMITTED (not still sitting in the trailing pending margin) before
    // eviction ever touches it.
    for i in 0..<205 {
        buffer.append(line(message: "padding \(i)"))
    }
    (rows, _, _) = detector.detect(in: buffer.lines)
    #expect(rows.first?.id == blockID, "block should still be intact and committed after padding, before any eviction")

    // Buffer now holds exactly capacity (4 + 205 = 209 < 210) — one more
    // append is still within capacity...
    buffer.append(line(message: "fill"))
    (rows, _, _) = detector.detect(in: buffer.lines)
    #expect(buffer.droppedCount == 0, "capacity not yet exceeded")
    #expect(rows.first?.id == blockID)

    // ...and exactly ONE more evicts "res: {", the block's first line,
    // while its other three lines survive.
    buffer.append(line(message: "tips it over"))
    (rows, _, _) = detector.detect(in: buffer.lines)
    #expect(buffer.droppedCount == 1)

    let groundTruth = JSONBlock.detect(in: buffer.lines).map(ScoredRow.init(scoring:))
    #expect(rows == groundTruth, "post-partial-eviction result must match a full fresh re-detection")

    // Specifically: the surviving three lines are no longer part of any
    // block — each reads as its own plain row.
    #expect(!rows.contains { if case .block = $0.row { true } else { false } })
    guard case let .line(first) = rows.first?.row else {
        Issue.record("expected the surviving `\"statusCode\": 200,` line to be a plain row")
        return
    }
    #expect(first.line.message == #"  "statusCode": 200,"#)
}

// MARK: - Reset

@Test func resetDropsCommittedStateForABuffersOwnNumbering() {
    // `applyBackfill`/`follow(_:)` both hand this detector an entirely new
    // `LogBuffer` with its OWN sequence numbering starting from zero.
    // Without an explicit reset, `lastCommittedSequence` from the old buffer
    // would misalign against the new one's numbers.
    var bufferA = LogBuffer(capacity: 500)
    for i in 0..<300 { bufferA.append(line(message: "a-\(i)")) }
    var detector = IncrementalRowDetector()
    _ = detector.detect(in: bufferA.lines)
    #expect(!detector.committedRows.isEmpty, "300 lines should have committed some rows")

    detector.reset()
    #expect(detector.committedRows.isEmpty)
    #expect(detector.committedErrorCount == 0)

    var bufferB = LogBuffer(capacity: 500)
    for i in 0..<50 { bufferB.append(line(message: "b-\(i)")) }
    let (rows, errorCount, _) = detector.detect(in: bufferB.lines)
    let groundTruth = JSONBlock.detect(in: bufferB.lines).map(ScoredRow.init(scoring:))
    #expect(rows == groundTruth)
    #expect(errorCount == 0)
}

// MARK: - The margin

@Test func anOpenerWithinTheMaxBlockLinesMarginIsNeverCommittedEarly() {
    // A candidate sitting inside the trailing `maxBlockLines` (200) lines
    // must stay uncommitted — and therefore still revisable — until either
    // it closes or the margin has genuinely passed. Verified indirectly: if
    // it had been committed prematurely as a plain `.line` row, appending
    // its closer many ticks later would never turn it back into a block, and
    // the equivalence assertion below would catch exactly that.
    var batches: [[LogLine]] = [[line(message: "res: {")]]
    // 150 lines of padding — comfortably inside the 200-line margin, so the
    // opener must still be reconsidered when its closer finally shows up.
    batches.append((0..<150).map { i in line(message: "pad \(i)") })
    batches.append([line(message: "}")])
    assertIncrementalMatchesFullDetectionAtEveryTick(batches, capacity: 1_000)
}
