import Foundation

/// The title a log pane's tab should show for its `LogScope`, and the full
/// resource list a caller can offer separately (a tooltip) so a shortened
/// title never hides what a pane covers.
///
/// This type does not measure text — `FulcrumKit` cannot import AppKit, so
/// there is no way to ask how wide a string renders. Instead the caller
/// supplies a `budget`: a character count standing in for "how much room is
/// there," which the caller (a SwiftUI view, ultimately Task 7) is free to
/// compute however it likes — a fixed constant, an average-glyph-width
/// estimate, or a live measurement fed back in. A character count is not
/// literally a pixel width, but it is simple, deterministic, and fully
/// testable without a view in sight.
public struct LogScopeTitle: Equatable, Sendable {
    /// The short label for the tab itself.
    ///
    /// - Whole instance: `"All Logs"`.
    /// - Exactly one resource: that resource's name, in full, regardless of
    ///   `budget` — a pane over one resource has nothing to summarize, and
    ///   there is no shorter form of a single name that would not misname
    ///   the resource it is showing.
    /// - Several resources: names sorted and joined with `", "` for as long
    ///   as the result fits `budget`; once it would not, the form becomes
    ///   `"name, name +N"` — as many full names as fit, followed by a count
    ///   of the rest. A name is never truncated mid-word and the count is
    ///   never dropped: a title that trails off with no way to learn what
    ///   else is there is worse than a slightly-too-wide one, so at least
    ///   one full name plus its count is shown even when that alone exceeds
    ///   `budget`.
    public let text: String

    /// Every resource name the scope covers, sorted the same way `text` was
    /// built from. Populated even when `text` already spells everything
    /// out — a caller (a tab's tooltip) does not need to special-case
    /// "was this truncated?" to decide whether to show it. Empty for
    /// whole-instance, where there is no resource list to show.
    public let fullResourceNames: [String]

    public init(scope: LogScope, budget: Int) {
        guard !scope.isWholeInstance else {
            text = "All Logs"
            fullResourceNames = []
            return
        }

        // Sorted, not the set's own (unordered) iteration order: two panes
        // over the same resources must produce the same title on every
        // render, and `Set<String>` makes no ordering guarantee — relying
        // on it would make titles flicker between renders for no reason a
        // user could see.
        let sortedNames = scope.resourceNames.sorted()
        fullResourceNames = sortedNames

        guard sortedNames.count > 1 else {
            text = sortedNames[0]
            return
        }

        text = Self.joinedWithOverflow(sortedNames, budget: budget)
    }

    /// Greedily includes full names, in sorted order, for as long as the
    /// rendered result — the names so far *plus* the `+N` suffix the
    /// remaining names would need — fits `budget`. Each step checks the
    /// whole candidate rendering, not just the next name's own length, so
    /// the suffix is accounted for up front rather than appended afterward
    /// and pushing the result over budget.
    ///
    /// At least one name is always included, even when that single name
    /// (plus its count) alone exceeds `budget`: the alternative would be an
    /// empty title or a truncated name, which is exactly the untrustworthy
    /// shape this type exists to avoid. This is also what keeps one very
    /// long resource name from producing something worse than "long" — the
    /// result is always exactly one full, unmodified name plus a bounded,
    /// informative suffix, never a pile of partial names or a bare ellipsis.
    private static func joinedWithOverflow(_ sortedNames: [String], budget: Int) -> String {
        var included: [String] = []
        for name in sortedNames {
            let candidate = included + [name]
            let rendered = render(candidate, hiddenCount: sortedNames.count - candidate.count)
            guard rendered.count <= budget || included.isEmpty else { break }
            included = candidate
        }
        return render(included, hiddenCount: sortedNames.count - included.count)
    }

    private static func render(_ names: [String], hiddenCount: Int) -> String {
        let joined = names.joined(separator: ", ")
        guard hiddenCount > 0 else { return joined }
        return "\(joined) +\(hiddenCount)"
    }
}
