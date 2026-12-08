import Foundation

/// Joins a pane's one-shot `history(instance:scope:tail:)` fetch to the live
/// buffer `LogRouter` has already been accumulating for it,
/// producing the lines that should render BEFORE the live ones.
///
/// The two overlap in time: `history` and the live `--follow` stream are
/// independent fetches of the same underlying log, started moments apart, so
/// the tail of `history` and the head of `live` commonly describe the same
/// lines. Simply concatenating them duplicates that overlap; the naive fix —
/// keep only history lines whose `time` is strictly earlier than the first
/// live line's `time` — is wrong whenever two lines share an instant, which
/// tilt's whole-second timestamps (see `LogLine`'s own doc comment) make
/// common. `merge` identifies the watermark by `time` AND `message` instead,
/// so a tie at the same instant only drops the one line that is genuinely a
/// duplicate, not its neighbour.
public struct BackfillJoin: Sendable {
    /// Lines from `history` that precede the live buffer's watermark, in
    /// order, with the overlap removed.
    ///
    /// The watermark is `live.first` — the earliest line the live stream has
    /// delivered — identified by its `(time, message)` pair, not by `time`
    /// alone. `history` is walked forward for the first line matching that
    /// pair; everything before it survives, that line and everything after
    /// it does not, because the live buffer already carries it and
    /// everything past it forward. A `live` with nothing in it yet (the tab
    /// just opened, before the router's live stream has delivered a line for
    /// it) has no watermark to cut at, so the whole of `history` survives
    /// untouched. A watermark that does not appear anywhere in `history`
    /// (the live stream started before `history`'s replay window began) is
    /// the same case: nothing to cut, so the whole of `history` survives.
    public static func merge(history: [LogLine], live: [LogLine]) -> [LogLine] {
        guard let watermark = live.first else { return history }
        guard let cutoff = history.firstIndex(where: {
            $0.time == watermark.time && $0.message == watermark.message
        }) else {
            return history
        }
        return Array(history[..<cutoff])
    }
}
