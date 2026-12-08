import Foundation
import Observation

/// Demultiplexes one project's single log stream into per-tab buffers.
///
/// There is exactly ONE `tilt logs --follow` child per project
/// (`LogStreamer.swift:52` takes no resource argument — every resource scope
/// today, and still, is a client-side filter on `LogLine.resource`). A
/// project window's centre is a tab strip: an "All Logs" tab (the empty
/// scope — closable like any other since panes became scope-based)
/// carrying the whole instance stream, plus a tab per resource the user
/// opens (`LogTab`, `TabSet`). This router is what turns that ONE stream
/// into the several independent buffers the tab strip needs — one
/// `ingest(_:)` call per line in, one `receive(_:)` call per matching pane
/// out.
///
/// ## Why per-tab buffers, not one shared buffer with filtered views
///
/// A resource pane's `LogPaneModel` owns its own fixed-capacity `LogBuffer`
/// (see that type's doc comment for why it is a ring, not a growing array).
/// A shared buffer sliced into per-resource views would let a chatty
/// resource's lines evict a quiet resource's out of existence: with one
/// service producing 90% of the traffic, the quiet service's lines are gone
/// twenty seconds after they land, and its tab renders near-empty. That
/// reads as "this service is silent" when the truth is "its lines were
/// evicted" — a plausible-looking wrong answer, worse than a visible
/// failure. Splitting the buffers ON INGEST, one per subject, makes that
/// failure structurally impossible: a quiet resource's tab holds every line
/// it was ever sent, however loud its neighbours are, right up to its OWN
/// capacity. See `LogRouterTests.aChattyResourceDoesNotEvictAQuietOnesLines`.
///
/// ## The one coalescing tick
///
/// `LogPaneModel.receive(_:)` — this router's ingest seam into each pane —
/// only appends to that pane's ring buffer and bumps its `pendingLineCount`.
/// `LogPaneModel.rows` is republished only by `refreshIfNeeded()`, which
/// under `LogPaneModel.follow(_:)` is driven by a flush loop INSTALLED
/// INSIDE `follow(_:)` itself, gated on a `StreamSession` only `follow(_:)`
/// creates. A router-fed pane never calls `follow(_:)` — there is no
/// per-pane stream to follow, only the one per-project stream this router
/// demultiplexes — so it has no session and no flush loop of its own.
/// Without something else driving `refreshIfNeeded()`, such a pane's `rows`
/// would stay empty forever while its buffer quietly filled: the app would
/// run, the buffer would grow, and every pane would render nothing.
///
/// This router is that something else, and it owns exactly ONE ticking loop
/// for every pane it manages — not one per pane. N panes with N independent
/// timers would be N times the wakeups for one stream's worth of lines, for
/// no benefit: every tick, whichever pane it belongs to, does the same job.
/// One shared tick calls `refreshIfNeeded()` on every currently open pane in
/// turn, which keeps each pane's own `adaptRefreshInterval(occupancy:)`
/// policy working exactly as it does under `follow(_:)` — only the SCHEDULE
/// of when a tick fires is shared; each pane still decides its own
/// publication cost from its own occupancy. See
/// `LogRouterTests.aRouterFedPanePublishesItsLinesWithoutAnyoneCallingRefresh`.
@Observable
@MainActor
public final class LogRouter {
    /// How often the router's own tick fires, real-time. Matches
    /// `LogPaneModel.refreshInterval` — the interval every stream (followed
    /// directly or routed through here) starts on — so a trickle of lines
    /// appears at the same cadence regardless of which mechanism is
    /// publishing it.
    static let tickInterval: Duration = .milliseconds(150)

    /// The capacity every pane this router creates is built with — the All
    /// Logs pane at `init`, and every resource pane `pane(for:)` creates on
    /// first access. One capacity for all of them, deliberately: nothing
    /// about this router lets one subject's buffer outgrow another's, which
    /// is what keeps "each buffer gets its own capacity" a claim about
    /// independence, not about size.
    private let capacity: Int

    /// One `LogPaneModel` per scope this router has ever been asked
    /// about — `.wholeInstance`, always (installed at `init`), plus a
    /// resource-scope entry for every scope `openBuffer(for:)` or
    /// `pane(for:)` has registered and `closeBuffer(for:)` has not since
    /// discarded.
    ///
    /// `@ObservationIgnored`: this dictionary is private bookkeeping — no
    /// external read depends on it directly, only on the individual
    /// `LogPaneModel`s it hands out, each of which is independently
    /// `@Observable`. Tracking mutations here would announce a change no
    /// view could possibly be watching for.
    @ObservationIgnored
    private var panes: [LogScope: LogPaneModel] = [:]

    /// Which scopes have already had `openBuffer(for:instance:streaming:tail:)`
    /// run a backfill for — see that method's doc comment for why this
    /// exists and `closeBuffer(for:)` for where it is cleared. A
    /// whole-instance scope is never a member: it is never eligible for
    /// backfill in the first place.
    @ObservationIgnored
    private var backfilledSubjects: Set<LogScope> = []

    /// How many open panes currently claim each scope's buffer —
    /// `openBuffer(for:)` increments, `closeBuffer(for:)` decrements, and
    /// only a decrement that reaches zero actually discards the buffer. A
    /// scope with no entry here has a reference count of zero: `pane(for:)`
    /// can still have lazily created a `LogPaneModel` for it (a caller
    /// merely reading a not-yet-opened tab's pane, or the `.wholeInstance`
    /// pane `init` installs directly), but nothing has *claimed* it, so the
    /// very next `closeBuffer(for:)` for that scope discards immediately —
    /// which is exactly what "discard on close" has always meant for a
    /// scope nobody explicitly retained.
    ///
    /// This is what makes `openNewPane`'s duplicate panes on one scope safe:
    /// two panes on `auth-api` means this holds `2` for that scope, and
    /// closing one of them leaves `1` — the buffer the surviving pane is
    /// still rendering stays put. See
    /// `LogRouterTests.closingOneOfTwoPanesOnTheSameScopeLeavesTheOtherRendering`.
    @ObservationIgnored
    private var referenceCounts: [LogScope: Int] = [:]

    /// The router's own coalescing loop, started once at `init` and left
    /// running for this router's lifetime. `[weak self]` inside its body is
    /// what ends it: once this router deallocates, the next wake finds
    /// `self` gone and the loop exits on its own, the same shape
    /// `LogPaneModel.follow(_:)`'s own flush loop uses.
    @ObservationIgnored
    private var tickTask: Task<Void, Never>?

    public init(capacity: Int) {
        self.capacity = capacity
        panes[.wholeInstance] = LogPaneModel(capacity: capacity, scope: .wholeInstance)
        startTicking()
    }

    /// Returns the pane for `subject`, creating and registering an empty one
    /// on first access if nothing has asked for `subject` before (or if a
    /// previous buffer for it was discarded by `closeBuffer(for:)`).
    ///
    /// Never `nil` by design — a caller rendering a tab strip needs SOMETHING
    /// to draw for every subject it lists, open or not-yet-open, and
    /// creating on first access is what lets `openBuffer(for:)` below be a
    /// one-line forward into this same path rather than a second way of
    /// building a `LogPaneModel`.
    public func pane(for scope: LogScope) -> LogPaneModel {
        if let existing = panes[scope] { return existing }
        let created = LogPaneModel(capacity: capacity, scope: scope)
        panes[scope] = created
        return created
    }

    /// Every line reaches the All Logs pane, always — that pane IS the whole
    /// instance stream, unfiltered, by definition. A line also reaches every
    /// currently registered resource pane whose scope MATCHES its resource
    /// (`LogScope.matches(_:)`) — a single-resource scope matching only its
    /// own name, a multi-resource scope (`{a, b}`) matching any one of them.
    /// A resource nobody has opened (or one whose buffer was closed) has no
    /// registered pane to match against, so nothing accumulates for a tab
    /// the user never looked at.
    ///
    /// Only appends — see this type's own doc comment for why nothing here
    /// calls `refreshIfNeeded()`. Publication is the tick's job, not
    /// ingestion's, so that N lines arriving between two ticks cost one
    /// publication per pane instead of N.
    public func ingest(_ line: LogLine) {
        panes[.wholeInstance]?.receive(line)
        for (scope, pane) in panes where !scope.isWholeInstance && scope.matches(line.resource) {
            pane.receive(line)
        }
    }

    /// Registers `subject` as open, so `ingest(_:)` starts routing its
    /// matching lines into a buffer of its own from this call forward, and
    /// retains it — see `referenceCounts`'s own doc comment. Call this once
    /// per PANE opened on `scope`, not once per distinct scope: two panes
    /// on `auth-api` (`openNewPane`'s duplicates) must each call this, so
    /// that one of them closing (`closeBuffer(for:)`) does not discard the
    /// buffer the other is still rendering.
    ///
    /// Reopening an already-open scope (the common case: a resource's tab
    /// already exists and the user just clicks back to it) keeps whatever
    /// the buffer already holds — `pane(for:)` already has exactly this
    /// get-or-create shape, so this forwards to it before bumping the
    /// count — and simply adds one more claim on it.
    public func openBuffer(for scope: LogScope) {
        _ = pane(for: scope)
        referenceCounts[scope, default: 0] += 1
    }

    /// `openBuffer(for:)` plus the one-shot backfill `LogStreaming.history(...)`
    /// and `BackfillJoin.merge(...)` were built for (Tasks 6 and 5
    /// respectively) but never wired together until now — this method's SYNC
    /// half, paired with `applyBackfill(to:subject:instance:streaming:tail:)`'s
    /// async half below.
    ///
    /// Opens `subject` exactly like `openBuffer(for:)` — idempotent, keeps
    /// whatever the buffer already holds. For a subject that has not already
    /// been claimed for backfill this session — narrow OR whole-instance,
    /// both eligible — additionally marks it claimed (`backfilledSubjects`)
    /// and returns its pane — the caller must fetch that scope's history and
    /// pass the pane straight to
    /// `applyBackfill(to:scope:instance:streaming:tail:)`. Returns `nil`
    /// only for a scope already claimed — nothing for the caller to do
    /// beyond the plain open above.
    ///
    /// Whole-instance is eligible for exactly the same reason a resource
    /// scope is: `pane(for:)` hands out a FRESH, empty `LogPaneModel` on
    /// first access after a close (`closeBuffer(for:)` discards it and
    /// clears `backfilledSubjects` for it), and that fresh pane has no lines
    /// until either the live stream delivers new ones or a backfill fetch
    /// fills it in. Before this task, only `stream(instance:tail:)`'s own
    /// `--tail` replay covered whole-instance — which was sufficient IF the
    /// pane never closed, but Task 2 made it closable, so reopening one is
    /// now the same "fresh, empty pane with real history behind it" case a
    /// resource pane has always had. Without claiming it here, a reopened
    /// All Logs pane would sit blank until new lines happened to arrive,
    /// having silently lost every line from before the close.
    ///
    /// ## Why this is split into a sync half and an async half at all
    ///
    /// The obvious shape — one `async` method doing open, fetch, and splice
    /// — has a real race: `Task { await router.openThenBackfill(...) }`'s
    /// closure does not start running the instant it is created. A `Task` is
    /// merely enqueued; ordinary synchronous code after the `Task { }`
    /// expression keeps running FIRST. A `closeBuffer(for:)` issued in that
    /// window (entirely plausible — a second pass reconciling open tabs
    /// against `TabSet`, running before the first `Task`'s body was ever
    /// scheduled) would then run before that combined method's own
    /// `pane(for:)` call, so the pane it eventually creates would be a fresh
    /// one NOBODY asked for anymore, immediately fed stale history — a
    /// buffer resurrected from a tab that was already closed, invisible to
    /// any tab in the strip. Splitting the "claim" out as its own
    /// synchronous, non-`async` method removes the `Task` indirection from
    /// the one step that must not be deferred: call THIS method directly,
    /// synchronously, at the exact moment `subject` is known to have opened
    /// — never as the first line inside a `Task { }` closure — and only wrap
    /// the async fetch in a `Task`.
    public func claimBackfill(for scope: LogScope) -> LogPaneModel? {
        let pane = pane(for: scope)
        guard !backfilledSubjects.contains(scope) else { return nil }
        backfilledSubjects.insert(scope)
        return pane
    }

    /// The async half of backfilling — see `claimBackfill(for:)` above for
    /// the sync half and why the two are split. Fetches `subject`'s history
    /// through `streaming` and splices it into `pane` (the value
    /// `claimBackfill(for:)` returned), unless `pane` is no longer
    /// `subject`'s registered buffer by the time the fetch returns.
    ///
    /// ## Sequencing is what makes this correct, not the fetch or the merge
    /// individually
    ///
    /// `live` is read from `pane.currentLines` AFTER `streaming.history(...)`
    /// returns — never before — and the read, the merge, and the splice into
    /// the pane's buffer all happen synchronously on the main actor with no
    /// suspension point between them. A snapshot taken before the `await`
    /// would leave a window in which a live line arrives and is lost from
    /// both sides of the merge: absent from that stale snapshot (too early)
    /// and absent from `history` too (tilt's replay window ends before that
    /// line existed). Reading `live` after the `await`, with nothing
    /// suspending between the read and the splice, closes that window
    /// instead of narrowing it.
    ///
    /// ## Stale backfill cannot resurrect a closed buffer
    ///
    /// This checks `panes[subject] === pane` — object IDENTITY
    /// (`LogPaneModel` is a class), not mere presence — before applying
    /// anything. If the tab was closed while THIS fetch was in flight,
    /// `panes[subject]` is `nil`. If it was closed and reopened (a genuine
    /// new session — `closeBuffer(for:)` clears `backfilledSubjects`, so a
    /// fresh `claimBackfill(for:)` call for the same subject claims a
    /// DIFFERENT, fresh pane), `panes[subject]` is that different pane.
    /// Either way the identity check fails and this returns without
    /// touching anything — never falling back to `pane(for:)`, which would
    /// silently recreate and repopulate a buffer the caller had deliberately
    /// closed.
    ///
    /// ## Failure un-claims rather than latching — the caller must retry
    ///
    /// A resource pane whose backfill fails is left exactly as good as
    /// before this call: its live lines, with no history prefix. But the
    /// SYNCHRONOUS claim `claimBackfill(for:)` already made must not survive
    /// the failure — per the "stale store" contract `ProjectStore.sync`
    /// documents, `instance` can legitimately name a dying instance for
    /// exactly one poll cycle, which makes this fetch fail for a routine,
    /// expected reason, not an exceptional one, and the REPLACEMENT instance
    /// is generally attached moments later. If `backfilledSubjects` kept
    /// `subject` marked claimed after a failure like that, `claimBackfill(for:)`
    /// would refuse every future attempt for `subject` — including the retry
    /// that would otherwise succeed against the replacement instance — and
    /// the tab would show live-only lines forever, until the user closes and
    /// reopens it. Returning `false` here (instead of throwing or swallowing
    /// silently) is what lets `ProjectWindowController.attemptBackfill(for:)`
    /// re-queue `subject` for another attempt the next time an instance
    /// attaches, mirroring the retry it already does for "no instance yet".
    ///
    /// The un-claim itself is guarded by the SAME identity check the success
    /// path uses (`panes[subject] === pane`), for a race the naive
    /// `backfilledSubjects.remove(subject)` (unconditional) would create: if
    /// `subject` was closed and reopened WHILE this fetch was in flight, a
    /// fresh `claimBackfill(for:)` call already ran for the new pane and
    /// re-inserted `subject` into `backfilledSubjects` for that new attempt.
    /// An unconditional removal here, resolving after that, would incorrectly
    /// un-claim the NEW, still-in-flight attempt — inviting a second,
    /// redundant `claimBackfill(for:)` for the same live pane. Checking
    /// identity first means this only ever un-claims the claim IT made.
    ///
    /// `@discardableResult`: most call sites (and every existing test but
    /// the one added for this behaviour) only care about the side effect,
    /// not the outcome — mirroring `claimBackfill(for:)`'s own `LogPaneModel?`
    /// being freely ignorable at call sites that only care it ran.
    @discardableResult
    public func applyBackfill(
        to pane: LogPaneModel,
        scope: LogScope,
        instance: TiltInstance,
        streaming: any LogStreaming,
        tail: Int
    ) async -> Bool {
        do {
            // `scope` carries every one of its resource names (or none, for
            // whole-instance) straight through to `history(...)`, which
            // passes them all positionally and filters the result with
            // `LogScope.matches(_:)` — see `LogStreaming.history(instance:scope:tail:)`
            // and `LogStreamer.tiltLogsHistoryArguments` for why a single
            // request with every name beats fetching and merging each
            // resource separately (one child process and one merge instead
            // of N, and `BackfillJoin.merge` already operates on a scope's
            // combined line set without caring how many resources it spans).
            let history = try await streaming.history(instance: instance, scope: scope, tail: tail)
            guard panes[scope] === pane else { return true }
            let live = pane.currentLines
            pane.applyBackfill(BackfillJoin.merge(history: history, live: live))
            return true
        } catch {
            guard panes[scope] === pane else { return true }
            backfilledSubjects.remove(scope)
            return false
        }
    }

    /// Releases one claim on `scope`'s buffer. Only when the release count
    /// reaches zero — no pane using this scope remains — is the buffer
    /// actually discarded, along with every line it was holding. Call this
    /// once per PANE closed, mirroring `openBuffer(for:)`'s one-call-per-pane
    /// contract: closing one of two panes on `auth-api` decrements from `2`
    /// to `1` and stops there, leaving the survivor's buffer untouched.
    ///
    /// A scope with no recorded claim (nothing has ever called
    /// `openBuffer(for:)` for it — the `.wholeInstance` pane `init` installs
    /// directly, for instance, or a scope a caller only ever read via
    /// `pane(for:)`) discards on this very first call: its count is treated
    /// as already at zero, so releasing it cannot go anywhere but down to
    /// discard. That keeps a bare, unbalanced `closeBuffer(for:)` call
    /// behaving exactly as "discard on close" always has for a scope no one
    /// explicitly retained.
    ///
    /// Only an ACTUAL tab close should ever reach this. A tab going merely
    /// UNAVAILABLE — its resource left the project's current resource list
    /// (`TabSet.reconcile(availableResources:)`, `LogTab.isAvailable`) — is
    /// not a close. That tab stays open in the strip and its buffer must
    /// keep collecting, because the logs explaining why the resource
    /// disappeared are exactly what the user needs if they switch back to
    /// it. Nothing about that state ever calls this method; it is reachable
    /// only from an explicit close (`TabSet.close(_:)`).
    ///
    /// No case is special-cased anymore, whole-instance included: every tab
    /// closes the same way now (`LogTab.isClosable` is gone), so a
    /// whole-instance tab's buffer is discarded exactly like a resource
    /// tab's when the tab that owns it actually closes.
    public func closeBuffer(for scope: LogScope) {
        let remaining = referenceCounts[scope, default: 0] - 1
        guard remaining > 0 else {
            referenceCounts.removeValue(forKey: scope)
            panes.removeValue(forKey: scope)
            // A reopened scope gets a brand new, empty `LogPaneModel` — see
            // `pane(for:)` — so it is eligible for a fresh backfill too.
            // Without clearing this, `openBuffer(for:instance:streaming:tail:)`
            // would treat the new pane as already backfilled and leave it
            // starting empty forever, the exact failure per-tab buffers
            // exist to avoid.
            backfilledSubjects.remove(scope)
            return
        }
        referenceCounts[scope] = remaining
    }

    /// Starts the router's one shared tick loop. Mirrors
    /// `LogPaneModel.follow(_:)`'s own flush-loop shape exactly — a
    /// `Task { [weak self] in while !Task.isCancelled { ... } }` sleeping
    /// between iterations — for the same reason: a non-detached `Task`
    /// created from this `@MainActor` initializer inherits MainActor
    /// isolation, so every `tick()` call below runs on the same actor as
    /// every `LogPaneModel` it touches, with no `await` needed to reach
    /// them.
    private func startTicking() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: LogRouter.tickInterval)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    /// One tick: `refreshIfNeeded()` on every pane this router currently
    /// manages, open or not — an unopened subject has no entry in `panes`
    /// at all (see `ingest(_:)`), so there is nothing here to skip.
    private func tick() {
        for pane in panes.values { pane.refreshIfNeeded() }
    }

    /// Test-only seam: runs exactly what one production tick does —
    /// `refreshIfNeeded()` on every currently registered pane — without
    /// waiting for `tickInterval` to elapse. `internal`, reachable from
    /// `LogRouterTests` via `@testable import`, the same shape as
    /// `LogPaneModel.receive(_:)` being internal for `LogPaneModelTests`.
    ///
    /// Exists so a test can drive the ROUTER's own publication path
    /// deterministically instead of racing a real 150ms timer — and,
    /// pointedly, so a test never has to reach past this router into a
    /// pane's own `refreshIfNeeded()` to get green. A test that did that
    /// would keep passing even if this router's tick loop were deleted
    /// entirely, which is precisely the silent-no-op failure shape this
    /// project keeps hitting: the shipped app would show permanently empty
    /// panes while the test suite stayed green.
    func tickForTesting() async {
        tick()
    }
}
