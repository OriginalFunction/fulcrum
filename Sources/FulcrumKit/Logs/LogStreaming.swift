import Foundation

/// Streams a tilt instance's logs, line by line, for as long as the caller
/// keeps consuming.
///
/// The seam exists for the same reason `CommandRunning` does: everything
/// behind it spawns a real child process, and the log pane must be testable
/// without one. It differs from `CommandRunning` in the one way that matters
/// most here — the child is **long-lived**. A one-shot `tilt trigger` that
/// leaks a process leaks one process; a leaked `tilt logs --follow` leaks one
/// per instance selection and keeps streaming for the rest of the session.
///
/// Contract every implementation must honour:
///
/// - **The stream ends when the child ends.** A stream that goes quiet
///   because its child died must be distinguishable from one that is merely
///   idle: a clean child exit finishes the stream, and any other ending
///   finishes it *throwing* a `TiltActionError` carrying the child's own
///   stderr.
/// - **A malformed line is skipped, not fatal.** tilt interleaves plain text
///   with its JSON output; one unparseable line must not end the stream.
/// - **Cancellation kills the child.** When the consumer stops consuming —
///   by cancelling its task or simply dropping the stream — the child process
///   must actually be gone, not merely unobserved.
public protocol LogStreaming: Sendable {
    /// Streams `instance`'s logs, replaying at most `tail` historical lines
    /// before following live ones.
    ///
    /// `tail` is not optional and not decorative: `tilt logs --follow` with no
    /// bound replays the instance's *entire* history first — a measured 24,128
    /// lines / 5.7 MB in 20 seconds from a 20-hour-old instance. Implementations
    /// reject a non-positive `tail` rather than quietly running unbounded.
    ///
    /// Errors are `TiltActionError`, so the existing
    /// `tiltActionFailureMessage(for:)` mapping renders them for the UI
    /// without a second error taxonomy.
    func stream(instance: TiltInstance, tail: Int) -> AsyncThrowingStream<LogLine, any Error>

    /// One-shot history for `scope`: replays up to `tail` retained lines and
    /// returns, rather than following. No `--follow` is ever passed for this
    /// path — the child exits on its own once it has printed what it has,
    /// which is what makes this `async throws -> [LogLine]` instead of a
    /// stream.
    ///
    /// A narrow `scope` passes every one of its resource names to the CLI,
    /// positionally; a whole-instance `scope` passes none, the same as
    /// `stream(instance:tail:)` never does.
    ///
    /// **Every returned line is guaranteed to satisfy `scope.matches(_:)`**,
    /// however loose the underlying fetch is. Measured against live tilt
    /// v0.36.3 on a real 49-resource instance: asking for one resource by
    /// name still returned lines for two others never asked for (see
    /// `LogStreamer.tiltLogsHistoryArguments`'s doc comment for the exact
    /// numbers, and for why the same holds when several names are passed at
    /// once). The resource names are a yield hint to the CLI, not a filter —
    /// any conformer must filter its own raw result before returning it.
    /// Skipping that is a visible correctness bug, not a rounding error: a
    /// tab scoped to `{tenant-service}` would render lines from
    /// `platform-backend`.
    ///
    /// `tail` follows `stream(instance:tail:)`'s own rule: not optional, not
    /// decorative, and a non-positive value is rejected rather than run
    /// unbounded.
    ///
    /// A HARD requirement, deliberately with no default implementation. An
    /// earlier version of this protocol shipped one — a throwing stub that
    /// let a test double built before `history` existed keep compiling
    /// without ever implementing it, a landmine that only went off at
    /// runtime, on whichever test happened to be the first to call it. Every
    /// conformer must supply its own implementation now, which turns a
    /// missing one into a build failure instead of a surprise later.
    func history(instance: TiltInstance, scope: LogScope, tail: Int) async throws -> [LogLine]
}
