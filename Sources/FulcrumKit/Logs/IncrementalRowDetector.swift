import Foundation

/// Incrementally derives the log pane's `[ScoredRow]`s from `LogBuffer`'s
/// current snapshot, so a tick's detection cost tracks how many lines are
/// NEW rather than how many the buffer holds.
///
/// ## Why re-deriving the whole buffer every tick was the hang
///
/// `LogPaneModel.detectedRows` used to call `JSONBlock.detect(in: lines)`
/// wholesale every time `linesGeneration` changed — 1,000 brace-scans (and
/// 1,000 `SeverityScanner` scores) for a tick that carried one new line just
/// as much as one that carried 90. `LazyVStack` bounds SwiftUI's own
/// per-tick cost to the visible viewport; nothing bounded this one. See
/// `.superpowers/sdd/2026-08-18-row-churn/attribution.md` for the
/// measurement that pinned this as the dominant cost (6-13x the SwiftUI
/// side).
///
/// ## The one thing that makes "just remember the last result" wrong
///
/// `JSONBlock.detect(in:)` groups RUNS of lines into multi-line JSON blocks
/// by tracking brace depth forward from an opening `{`. A candidate that has
/// not yet closed by the end of the lines it was given falls back to a plain
/// `.line` row for its opener and lets everything after it re-evaluate fresh
/// — see that method's own loop (`scanBlock`'s `guard lineIndex <
/// lines.count`). That fallback is not a bug; it is what lets a truncated
/// snapshot render at all before the rest of a block has streamed in. But it
/// means a row produced from an INCOMPLETE view of a block is not
/// necessarily the row a COMPLETE view would produce: the moment the closing
/// line arrives, that same block should render as one collapsible unit, not
/// as loose lines. A naive per-line cache that remembered "line 47 is a
/// plain row" forever would get exactly this case wrong — see
/// `IncrementalRowDetectorTests.aBlockThatStraddlesTheTickBoundaryStillCollapsesOnceItCloses`.
///
/// ## What makes a row provably final
///
/// `JSONBlock.maxBlockLines` caps how many lines a candidate block scan will
/// walk forward before giving up — a hard, already-shipped invariant, not
/// something this type invents. That means an opener at line index `p` is
/// guaranteed a DEFINITIVE answer (either it closes, or the cap is hit)
/// using only the `maxBlockLines` lines that follow it — it can only still
/// be "waiting for more data" if fewer than `maxBlockLines` lines currently
/// follow it in the buffer. So any row starting more than `maxBlockLines`
/// lines before the buffer's current end is FINAL: no future append can
/// change it, whatever it currently reads as. That is the entire basis for
/// what this type is willing to commit permanently (`committedRows`) versus
/// re-derive every tick (the trailing "replay window").
///
/// Concretely: every tick re-scans at most `maxBlockLines` old lines plus
/// however many lines are genuinely new — bounded, and independent of how
/// large the buffer has grown. See
/// `RowChurnAttributionTests.anIncrementalTickScansNewLinesNotTheWholeBuffer`.
///
/// ## Ring-buffer eviction
///
/// `LogBuffer` evicts oldest-first. A committed row whose lines are all
/// evicted is simply dropped — cheaply, no gap left behind — because
/// everything committed after it is still exactly correct and still starts
/// exactly where the buffer now begins.
///
/// A committed row PARTIALLY evicted (its first line gone, later lines
/// still held) is a harder case: `JSONBlock.detect(in:)` over the buffer's
/// new (shorter) snapshot would see only the surviving lines, starting
/// fresh at depth zero exactly where the buffer now begins, and would very
/// likely NOT reconstruct the same block from a truncated opener. Simply
/// dropping that one row and keeping everything committed after it would
/// leave those surviving lines with nothing to re-derive them — a silent
/// gap, not merely a stale answer. This type instead resets ALL committed
/// state on that (rare) event and lets the ordinary replay path re-derive
/// everything with full forward context; see `reconcileEviction(currentFirstSequence:)`
/// for the full argument, and
/// `IncrementalRowDetectorTests.partialEvictionOfACommittedBlockReDetectsItsSurvivingLinesFromScratch`,
/// which caught an earlier, incorrect attempt at a cheaper local patch.
///
/// ## Equivalence
///
/// `detect(in:)`'s result is asserted, exhaustively, to equal
/// `JSONBlock.detect(in: lines).map(ScoredRow.init(scoring:))` — the
/// unmodified, ground-truth full re-derivation — across many incremental
/// arrival patterns, in `IncrementalRowDetectorTests`. This type never
/// reimplements `JSONBlock`'s scanning rules; it only decides HOW MUCH of
/// `lines` to hand to the real `JSONBlock.detect(in:)` on a given call, and
/// what to keep from the last one.
struct IncrementalRowDetector {
    /// Rows already known to be FINAL, oldest first — see the type's doc
    /// comment for what makes a row eligible.
    private(set) var committedRows: [ScoredRow] = []

    /// `isFailure` count across `committedRows` — maintained incrementally
    /// alongside it so `LogPaneModel.errorCount` never has to re-reduce the
    /// whole committed prefix, only the small pending tail.
    private(set) var committedErrorCount = 0

    /// `BufferedLine.sequence` of the last line `committedRows` covers, or
    /// `nil` when nothing is committed yet. Sequence numbers, not indices:
    /// `LogBuffer` stamps them with no gaps even across eviction (see
    /// `BufferedLine`'s doc comment), so the index of "the line right after
    /// this one" in a later snapshot is a subtraction, not a search.
    private var lastCommittedSequence: Int?

    /// Recomputes the full row list for `lines` — the pane's current,
    /// already-evicted-if-necessary snapshot, oldest first — reusing
    /// `committedRows` for everything already final and re-detecting only
    /// what is not.
    ///
    /// `lines` must come from the SAME, monotonically-numbered `LogBuffer`
    /// this detector has been fed from since it was last `reset()`. Handing
    /// it a snapshot from a different buffer (a fresh stream, a backfill
    /// rebuild — both of which restamp sequence numbers from zero) would
    /// make `lastCommittedSequence` compare against the wrong numbering;
    /// callers reset the detector at exactly those two points (see
    /// `LogPaneModel.follow(_:)` and `.applyBackfill(_:)`).
    ///
    /// Returns exactly what `JSONBlock.detect(in: lines).map(ScoredRow.init(scoring:))`
    /// would, plus the total failure count and how many lines this call
    /// actually brace-scanned — `LogPaneModel.detectionLineScanCount`
    /// accumulates the latter so a test can assert a tick scans new lines,
    /// not the whole buffer.
    mutating func detect(in lines: [BufferedLine]) -> (rows: [ScoredRow], errorCount: Int, braceScans: Int) {
        reconcileEviction(currentFirstSequence: lines.first?.sequence)

        let start = replayStartIndex(in: lines)
        guard start < lines.count else {
            return (committedRows, committedErrorCount, 0)
        }
        let replayLines = Array(lines[start...])

        let counter = JSONBlock.BraceScanCounter()
        let freshRows = JSONBlock
            .detect(in: replayLines, countingBraceScansInto: counter)
            .map(ScoredRow.init(scoring:))

        // Any row starting at or after this position might still be waiting
        // on lines that have not arrived yet — see the type's doc comment.
        // Only rows starting strictly before it are safe to commit forever.
        let safeStartBoundary = max(0, lines.count - JSONBlock.maxBlockLines)

        var cursor = start
        var splitIndex = freshRows.count
        for (offset, row) in freshRows.enumerated() {
            guard cursor < safeStartBoundary else {
                splitIndex = offset
                break
            }
            cursor += row.lines.count
        }

        if splitIndex > 0 {
            let toCommit = freshRows[..<splitIndex]
            committedRows.append(contentsOf: toCommit)
            committedErrorCount += toCommit.reduce(into: 0) { count, row in if row.isFailure { count += 1 } }
            lastCommittedSequence = toCommit.last?.lines.last?.sequence
        }

        let pending = freshRows[splitIndex...]
        let pendingErrorCount = pending.reduce(into: 0) { count, row in if row.isFailure { count += 1 } }

        return (committedRows + pending, committedErrorCount + pendingErrorCount, counter.count)
    }

    /// Drops `committedRows` this detector can no longer stand behind —
    /// called whenever `LogPaneModel` starts a fresh `LogBuffer` with its own
    /// independent sequence numbering (`follow(_:)`, `applyBackfill(_:)`).
    mutating func reset() {
        committedRows = []
        committedErrorCount = 0
        lastCommittedSequence = nil
    }

    /// Drops (or un-commits) whatever `committedRows` the buffer's current
    /// oldest surviving line — `currentFirstSequence` — no longer supports.
    private mutating func reconcileEviction(currentFirstSequence: Int?) {
        guard let survivingFirstSeq = currentFirstSequence else {
            // The buffer holds nothing at all right now.
            reset()
            return
        }
        guard !committedRows.isEmpty else { return }

        var dropCount = 0
        while dropCount < committedRows.count,
              let lastSeq = committedRows[dropCount].lines.last?.sequence,
              lastSeq < survivingFirstSeq {
            dropCount += 1
        }
        if dropCount > 0 {
            let dropped = committedRows[..<dropCount]
            committedErrorCount -= dropped.reduce(into: 0) { count, row in if row.isFailure { count += 1 } }
            committedRows.removeFirst(dropCount)
        }
        guard !committedRows.isEmpty else {
            lastCommittedSequence = nil
            return
        }

        // The new front row, if any, straddles the eviction boundary — its
        // first line is gone, its later lines still held. Dropping it alone
        // and leaving everything after it committed would leave a GAP: its
        // surviving lines belong BEFORE those later committed rows in
        // sequence order, but nothing would ever re-derive them, and they
        // would silently vanish from `rows` entirely — this is exactly the
        // bug an earlier version of this method had (see
        // `IncrementalRowDetectorTests.partialEvictionOfACommittedBlockReDetectsItsSurvivingLinesFromScratch`,
        // which caught it).
        //
        // A bounded, local patch is not safe either: re-detecting only the
        // surviving fragment in isolation could starve a genuinely new
        // candidate at its start of lookahead a real re-derivation would
        // have (past lines that are still, correctly, sitting in
        // `committedRows`). So this resets committed state ENTIRELY and lets
        // this tick's normal replay path — which always sees every
        // currently-held line, all the way to the buffer's true end — rebuild
        // it. That costs this one tick O(buffer), same as before the fix,
        // but the event is rare and self-limiting: only a MULTI-LINE block
        // sitting at the buffer's front can trigger it at all, and once its
        // surviving lines are re-derived (almost always as separate `.line`
        // rows — see `JSONBlock.detect(in:)`'s own fallback), every
        // subsequent eviction of them is a plain, cheap, whole-row eviction,
        // never another partial one.
        if let firstSeq = committedRows[0].lines.first?.sequence, firstSeq < survivingFirstSeq {
            reset()
        }
    }

    /// The index into `lines` of the first line not yet covered by
    /// `committedRows` — an O(1) subtraction, not a search, because
    /// surviving sequence numbers are always contiguous (see the doc
    /// comment on `lastCommittedSequence`).
    private func replayStartIndex(in lines: [BufferedLine]) -> Int {
        guard let lastCommittedSequence, let firstLineSeq = lines.first?.sequence else { return 0 }
        let index = lastCommittedSequence - firstLineSeq + 1
        return max(0, min(index, lines.count))
    }
}
