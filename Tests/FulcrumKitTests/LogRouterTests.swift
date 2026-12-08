import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Harness
//
// `LogLine.fixture(resource:text:)` does not exist anywhere in this target —
// deliberately not shared with `line(...)` in `LogBufferTests.swift`, per
// this task's brief. Local to this file, and named to match the router's own
// tests' call sites (`.fixture(resource:text:)`, leading-dot).
private extension LogLine {
    static func fixture(resource: String, text: String) -> LogLine {
        LogLine(
            time: Date(timeIntervalSince1970: 0),
            resource: resource,
            level: .info,
            source: .runtime,
            message: text,
            spanID: ""
        )
    }
}

// MARK: - Demultiplexing

// The defect this whole task exists to prevent: with one shared buffer, a
// chatty resource's lines evict a quiet resource's lines entirely, and the
// quiet resource's tab reads as "silent" when the truth is "evicted". Each
// subject must own its OWN `LogBuffer` so a neighbour's volume cannot touch
// it.
@Test @MainActor func aChattyResourceDoesNotEvictAQuietOnesLines() async {
    let router = LogRouter(capacity: 100)
    router.openBuffer(for: LogScope(resources: ["quiet"])!)
    router.openBuffer(for: LogScope(resources: ["chatty"])!)

    router.ingest(.fixture(resource: "quiet", text: "the one line quiet ever said"))
    for i in 0..<500 {
        router.ingest(.fixture(resource: "chatty", text: "chatty line \(i)"))
    }

    // `receive(_:)` only appends to the ring buffer; `rows` only republishes
    // on a tick. Driving the router's OWN tick here — not calling
    // `refreshIfNeeded()` directly — is what proves a router-fed pane
    // actually gets published in the shipped app, not just in a test that
    // reaches around the production gap. See `aRouterFedPanePublishesItsLinesWithoutAnyoneCallingRefresh`.
    await router.tickForTesting()

    let quiet = router.pane(for: LogScope(resources: ["quiet"])!)
    #expect(quiet.rows.count == 1)
    #expect(quiet.rows.first?.lines.first?.line.message.contains("quiet ever said") == true)
}

// The All Logs pane is the whole-instance stream: every line reaches it
// regardless of which resource tabs happen to be open.
@Test @MainActor func theAllLogsBufferReceivesEveryLineRegardlessOfOpenTabs() async {
    let router = LogRouter(capacity: 1_000)
    router.ingest(.fixture(resource: "a", text: "one"))
    router.ingest(.fixture(resource: "b", text: "two"))

    await router.tickForTesting()

    #expect(router.pane(for: .wholeInstance).rows.count == 2)
}

// Each subject's buffer is capped at the router's capacity independently of
// every other buffer — a resource pane fills and evicts on its own terms,
// not as a slice of some larger shared capacity.
@Test @MainActor func eachResourceBufferHoldsItsOwnCapacityIndependently() async {
    let router = LogRouter(capacity: 10)
    router.openBuffer(for: LogScope(resources: ["a"])!)
    for i in 0..<25 { router.ingest(.fixture(resource: "a", text: "a\(i)")) }

    await router.tickForTesting()

    #expect(router.pane(for: LogScope(resources: ["a"])!).rows.count == 10)
}

// MARK: - The tick itself (fact 2 of the brief)

// `LogPaneModel.receive(_:)` (the router's ingest seam) only appends to the
// ring buffer and bumps `pendingLineCount` — `rows` is republished only by
// `refreshIfNeeded()`, which under `follow(_:)` is driven by a flush loop
// installed *inside* `follow(_:)` itself. A router-fed pane never calls
// `follow(_:)` — there is no per-pane stream to follow, only the one
// per-project `tilt logs --follow` this router demultiplexes — so it has no
// session and no flush loop of its own. Without this router driving its own
// tick, `rows` stays empty forever while the buffer fills, which is exactly
// the "the app shows nothing" failure this test exists to catch. The three
// tests above already depend on this fact; this one names it so a
// regression here reports the real cause instead of looking like a routing
// bug.
@Test @MainActor func aRouterFedPanePublishesItsLinesWithoutAnyoneCallingRefresh() async {
    let router = LogRouter(capacity: 100)
    router.openBuffer(for: LogScope(resources: ["a"])!)
    router.ingest(.fixture(resource: "a", text: "hello"))

    // No follow(_:) was ever called on this pane, so it has no session and no
    // flush loop of its own. The router's tick is the only thing that can
    // publish. If this is the line you have to replace with a direct
    // refreshIfNeeded() to make the test pass, the production gap is real.
    await router.tickForTesting()

    #expect(router.pane(for: LogScope(resources: ["a"])!).rows.count == 1)
}

// MARK: - Buffer lifecycle

// `openBuffer(for:)` must be idempotent: reopening an already-open subject
// must not discard the lines it already holds.
@Test @MainActor func reopeningAnAlreadyOpenBufferKeepsItsExistingLines() async {
    let router = LogRouter(capacity: 100)
    router.openBuffer(for: LogScope(resources: ["a"])!)
    router.ingest(.fixture(resource: "a", text: "first"))
    router.openBuffer(for: LogScope(resources: ["a"])!)
    router.ingest(.fixture(resource: "a", text: "second"))

    await router.tickForTesting()

    #expect(router.pane(for: LogScope(resources: ["a"])!).rows.count == 2)
}

// MARK: - Reference counting (Task 3)
//
// `openNewPane(_:)` (Task 2) deliberately lets two panes share one scope.
// Buffers are keyed by scope, not by pane, so `closeBuffer(for:)` must not
// discard a scope's buffer while any pane besides the one closing is still
// rendering it — retained by the COUNT of open panes on that scope, released
// only when the last one closes.

// The motivating case this whole task exists for: with the old
// discard-on-any-close behaviour, closing one of two panes on `auth-api`
// would wipe the buffer the other pane is still rendering, and that pane
// would go blank while its tab sat there looking live.
@Test @MainActor func closingOneOfTwoPanesOnTheSameScopeLeavesTheOtherRendering() async throws {
    let router = LogRouter(capacity: 100)
    let scope = try #require(LogScope(resources: ["auth-api"]))
    router.openBuffer(for: scope)
    router.openBuffer(for: scope)                      // a second pane
    router.ingest(.fixture(resource: "auth-api", text: "still here"))

    router.closeBuffer(for: scope)                     // first pane closes
    // `receive(_:)` only appends; `rows` only republishes on a tick — see
    // `aRouterFedPanePublishesItsLinesWithoutAnyoneCallingRefresh` above.
    await router.tickForTesting()

    #expect(router.pane(for: scope).rows.count == 1)   // second still sees it
}

// The other half of the same contract: the count must actually reach zero.
// Closing every pane that opened a scope — not just one of several — must
// still discard its buffer, exactly as a single open/close pair always did.
@Test @MainActor func theLastPaneClosingAScopeActuallyDiscardsItsBuffer() async throws {
    let router = LogRouter(capacity: 100)
    let scope = try #require(LogScope(resources: ["auth-api"]))
    router.openBuffer(for: scope)
    router.openBuffer(for: scope)                      // two panes open
    router.ingest(.fixture(resource: "auth-api", text: "will be discarded"))
    await router.tickForTesting()
    #expect(router.pane(for: scope).rows.count == 1)

    router.closeBuffer(for: scope)                      // first pane closes
    router.closeBuffer(for: scope)                      // second (last) pane closes

    // A reopened scope after the last release starts empty — the buffer was
    // genuinely discarded, not merely decremented and left holding its old
    // lines.
    router.openBuffer(for: scope)
    #expect(router.pane(for: scope).rows.isEmpty)
}

// A multi-resource scope (`{a, b}`) is one buffer serving several resources
// at once — every line naming ANY of its resources must land in it, not just
// the one resource that happens to match its key exactly. This is Task 3's
// scope-aware routing the router's own `ingest(_:)` doc comment deferred to
// this task.
@Test @MainActor func aMultiResourceScopeReceivesLinesFromEveryOneOfItsResources() async throws {
    let router = LogRouter(capacity: 100)
    let scope = try #require(LogScope(resources: ["a", "b"]))
    router.openBuffer(for: scope)

    router.ingest(.fixture(resource: "a", text: "from a"))
    router.ingest(.fixture(resource: "b", text: "from b"))
    router.ingest(.fixture(resource: "c", text: "from c, not in scope"))

    await router.tickForTesting()

    let messages = Set(router.pane(for: scope).rows.flatMap { $0.lines.map(\.line.message) })
    #expect(messages == ["from a", "from b"])
}

// `closeBuffer(for:)` discards that subject's buffer outright: lines ingested
// after a close must not appear if the subject is later reopened as a fresh
// pane.
@Test @MainActor func closingABufferDiscardsItsLinesEntirely() async {
    let router = LogRouter(capacity: 100)
    router.openBuffer(for: LogScope(resources: ["a"])!)
    router.ingest(.fixture(resource: "a", text: "before close"))
    await router.tickForTesting()
    #expect(router.pane(for: LogScope(resources: ["a"])!).rows.count == 1)

    router.closeBuffer(for: LogScope(resources: ["a"])!)
    // `pane(for:)` always returns something, even for a subject with no
    // buffer currently registered — but that something is a FRESH, empty
    // pane, not the one that used to hold "before close".
    #expect(router.pane(for: LogScope(resources: ["a"])!).rows.isEmpty)
}

// Now that every tab is closable (`LogTab.isClosable` is gone), the
// whole-instance buffer is no longer special-cased either: `closeBuffer(for:)`
// discards it exactly like a resource buffer's close does. Only an actual
// tab close should ever reach this — see `closeBuffer(for:)`'s own doc
// comment for why `ProjectWindowController.reconcileTabBuffers()` only
// calls it once no open tab names the scope anymore.
@Test @MainActor func closingTheWholeInstanceBufferDiscardsItsLinesLikeAnyOther() async {
    let router = LogRouter(capacity: 100)
    router.ingest(.fixture(resource: "a", text: "one"))
    await router.tickForTesting()
    #expect(router.pane(for: .wholeInstance).rows.count == 1)

    router.closeBuffer(for: .wholeInstance)

    #expect(router.pane(for: .wholeInstance).rows.isEmpty)
}

// A resource that was never opened receives no lines at all — its buffer
// does not exist to receive them, so nothing accumulates for a tab the user
// never opened.
@Test @MainActor func aNeverOpenedResourceReceivesNoLines() async {
    let router = LogRouter(capacity: 100)
    router.ingest(.fixture(resource: "never-opened", text: "should not land anywhere but all logs"))
    await router.tickForTesting()

    #expect(router.pane(for: LogScope(resources: ["never-opened"])!).rows.isEmpty)
}

// MARK: - Backfill wiring (`claimBackfill(for:)` / `applyBackfill(to:scope:instance:streaming:tail:)`)
//
// `LogStreaming.history(...)` (Task 6) and `BackfillJoin.merge` (Task 6)
// existed before this task but were never wired to anything — this is that
// wiring. `StubLogStreaming` (from `LogPaneModelTests.swift`, not private —
// see its own doc comment) is reused rather than a second hand-rolled
// double, for the same "shared, not private" reason `DashboardModelTests`
// already reuses it.

private func makeInstance(port: Int) -> TiltInstance {
    TiltInstance(entry: Kubeconfig.Entry(
        name: "tilt-\(port)", port: port,
        server: URL(string: "https://127.0.0.1:\(port + 45000)")!,
        certificateAuthorityPEM: Data("pem".utf8), token: "t\(port)"
    ))
}

/// Runs exactly the two-step sequence a real caller must: claim
/// SYNCHRONOUSLY, then `await` the fetch — see `LogRouter.claimBackfill(for:)`'s
/// doc comment for why the claim must never itself be deferred into a
/// `Task`. A no-op (no history call at all) when there is nothing to claim
/// — `.wholeInstance`, or a subject already backfilled.
@MainActor
private func backfill(
    _ router: LogRouter, for scope: LogScope, instance: TiltInstance, streaming: StubLogStreaming, tail: Int
) async {
    guard let pane = router.claimBackfill(for: scope) else { return }
    await router.applyBackfill(to: pane, scope: scope, instance: instance, streaming: streaming, tail: tail)
}

// The seam this whole task is about: a tab opened on a resource that
// already has SOME live lines (arrived on the router's one stream before
// the backfill fetch resolved) ends up with history's lines ahead of them,
// the overlap removed, and — the specific thing the brief calls out — no
// line appearing twice at the seam.
@Test @MainActor func openingABufferBackfillsItsHistoryAheadOfLiveLinesWithNoDuplicateAtTheSeam() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)

    // "live one" arrived on the router's stream before the fetch below
    // resolves. tilt's own history replay commonly overlaps the tail of
    // what it returns with the head of what's already live (see
    // `BackfillJoin`'s own doc comment) — modelled here by history ending
    // with the SAME line, by (time, message), that is already live.
    router.openBuffer(for: LogScope(resources: ["api"])!)
    router.ingest(.fixture(resource: "api", text: "live one"))
    stub.stubHistory(
        [.fixture(resource: "api", text: "history one"), .fixture(resource: "api", text: "live one")],
        for: LogScope(resources: ["api"])!
    )

    await backfill(router, for: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 200)
    await router.tickForTesting()

    let messages = router.pane(for: LogScope(resources: ["api"])!).rows.flatMap { $0.lines.map(\.line.message) }
    #expect(messages == ["history one", "live one"], "history's duplicate of the live line is dropped, not doubled")
}

// Before Task 4, `.wholeInstance` could never be claimed for backfill at
// all — its own `stream(instance:tail:)` replay was assumed to be enough,
// which held only as long as the pane never closed. Task 2 made it
// closable, so `claimBackfill(for:)` must now treat whole-instance exactly
// like a narrow scope: eligible the first time, per the fresh pane
// `LogRouter.init` installs directly (never itself claimed for backfill).
@Test @MainActor func allLogsCanBeClaimedForBackfillOnFirstOpen() {
    let router = LogRouter(capacity: 100)

    #expect(router.claimBackfill(for: .wholeInstance) != nil)
}

// Mirrors `reopeningAnAlreadyBackfilledSubjectDoesNotBackfillTwice` for the
// whole-instance scope: once claimed and backfilled this session, a second
// claim attempt (clicking back to a tab that never closed) must find
// nothing to claim.
@Test @MainActor func allLogsCannotBeClaimedTwiceInTheSameSession() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    stub.stubHistory([.fixture(resource: "api", text: "history one")], for: .wholeInstance)

    await backfill(router, for: .wholeInstance, instance: instance, streaming: stub, tail: 200)

    #expect(router.claimBackfill(for: .wholeInstance) == nil)
}

// THE bonus this task delivers: Task 2 made All Logs closable, which meant
// closing it discarded its scrollback with nothing to repopulate it —
// `claimBackfill(for:)` used to refuse whole-instance outright. Closing then
// reopening it now backfills again, exactly like a resource pane
// (`closingThenReopeningBackfillsAgain` above), so the "sharp edge" Task 2's
// own report flagged is a non-issue: reopening All Logs repopulates from
// `history(...)` instead of starting blank.
@Test @MainActor func closingThenReopeningAllLogsRepopulatesItsScrollback() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    stub.stubHistory(
        [.fixture(resource: "api", text: "before the close"), .fixture(resource: "web", text: "also before")],
        for: .wholeInstance
    )

    await backfill(router, for: .wholeInstance, instance: instance, streaming: stub, tail: 200)
    router.closeBuffer(for: .wholeInstance)
    // Closing discarded the pane and its lines — starting from nothing is
    // the sharp edge this test exists to prove no longer sticks.
    #expect(router.pane(for: .wholeInstance).currentLines.isEmpty)

    await backfill(router, for: .wholeInstance, instance: instance, streaming: stub, tail: 200)
    await router.tickForTesting()

    let messages = router.pane(for: .wholeInstance).rows.flatMap { $0.lines.map(\.line.message) }
    #expect(messages == ["before the close", "also before"])
    #expect(stub.historyCalls.count == 2, "one fetch per open, same as a resource scope")
}

// Reopening a still-open, already-backfilled tab (the common case: clicking
// back to a tab you never closed) must not re-fetch and re-splice its
// history a second time — that would duplicate every surviving history line.
@Test @MainActor func reopeningAnAlreadyBackfilledSubjectDoesNotBackfillTwice() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    stub.stubHistory([.fixture(resource: "api", text: "history one")], for: LogScope(resources: ["api"])!)

    await backfill(router, for: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 200)
    // The second call finds nothing to claim — `claimBackfill(for:)` already
    // returns `nil` — so this proves the guard at the SYNC half, not merely
    // that a second fetch happened to be redundant.
    #expect(router.claimBackfill(for: LogScope(resources: ["api"])!) == nil)

    #expect(stub.historyCalls.count == 1)
    await router.tickForTesting()
    #expect(router.pane(for: LogScope(resources: ["api"])!).rows.count == 1, "not doubled")
}

// A genuine close-then-reopen gets a brand new, empty `LogPaneModel` — see
// `LogRouter.closeBuffer(for:)` — and that fresh pane is eligible for
// backfill again, not permanently excluded because the OLD one was already
// backfilled.
@Test @MainActor func closingThenReopeningBackfillsAgain() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    stub.stubHistory([.fixture(resource: "api", text: "history one")], for: LogScope(resources: ["api"])!)

    await backfill(router, for: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 200)
    router.closeBuffer(for: LogScope(resources: ["api"])!)
    await backfill(router, for: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 200)

    #expect(stub.historyCalls.count == 2)
}

// The race this test exists for: a tab is closed WHILE its backfill fetch is
// still in flight — after the SYNCHRONOUS claim (proving the claim itself
// already happened and cannot be what saves this), but before the fetch
// resolves. The fetch must not resurrect the closed buffer when it finally
// does — `pane(for:)` after a close returns a FRESH, empty pane (see
// `closingABufferDiscardsItsLinesEntirely` above), and that fresh pane must
// stay empty, not silently gain the stale history.
@Test @MainActor func closingWhileBackfillIsInFlightDoesNotResurrectTheClosedBuffer() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    stub.stubHistory([.fixture(resource: "api", text: "stale history")], for: LogScope(resources: ["api"])!)
    stub.gateHistory(for: LogScope(resources: ["api"])!)

    guard let claimedPane = router.claimBackfill(for: LogScope(resources: ["api"])!) else {
        Issue.record("expected a fresh resource subject to be claimable"); return
    }
    let inFlight = Task {
        await router.applyBackfill(to: claimedPane, scope: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 200)
    }

    // Closed while `history(...)` is still gated — provably in flight, not
    // merely "probably before it returns".
    router.closeBuffer(for: LogScope(resources: ["api"])!)
    stub.releaseHistory(for: LogScope(resources: ["api"])!)
    await inFlight.value
    await router.tickForTesting()

    #expect(router.pane(for: LogScope(resources: ["api"])!).rows.isEmpty, "the stale backfill must not have landed")
}

// A resource whose backfill fetch fails leaves the pane exactly as good as
// before the call — its live lines, untouched, rather than crashing or
// losing what had already arrived. Models the "stale store for one poll
// cycle" contract (`ProjectStore.sync`'s doc comment): a `history(...)`
// against a dead server is a routine failure this must tolerate, not an
// exceptional one.
@Test @MainActor func aFailingHistoryFetchLeavesLiveLinesIntact() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    // No `stubHistory` armed and `tail: 0` forces `StubLogStreaming.history`
    // to throw, modelling a fetch that fails outright.

    router.openBuffer(for: LogScope(resources: ["api"])!)
    router.ingest(.fixture(resource: "api", text: "live one"))

    await backfill(router, for: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 0)
    await router.tickForTesting()

    #expect(router.pane(for: LogScope(resources: ["api"])!).rows.count == 1)
}

// The bug this task's Finding 2 is about: `claimBackfill(for:)` marks
// `backfilledSubjects` synchronously, before the async `history(...)` fetch
// even starts. If that fetch fails — routine, not exceptional, per the
// "stale store for one poll cycle" contract `ProjectStore.sync` documents —
// nothing used to un-claim the subject, so `claimBackfill(for:)` refused
// every later attempt forever and the tab was stranded showing live lines
// only, with no way back short of closing and reopening it. Bites a version
// that only clears `backfilledSubjects` in `closeBuffer(for:)` (i.e. exactly
// the code this task inherited): that version leaves `claimBackfill(for:)`
// returning `nil` here, failing this assertion — confirmed by temporarily
// reverting `LogRouter.applyBackfill` and re-running this test alone.
@Test @MainActor func aFailingHistoryFetchAllowsTheSubjectToBeReclaimedForBackfill() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    // No `stubHistory` armed and `tail: 0` forces the fetch to throw, same
    // as `aFailingHistoryFetchLeavesLiveLinesIntact` above.

    guard let firstClaim = router.claimBackfill(for: LogScope(resources: ["api"])!) else {
        Issue.record("expected a fresh resource subject to be claimable"); return
    }
    await router.applyBackfill(to: firstClaim, scope: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 0)

    #expect(
        router.claimBackfill(for: LogScope(resources: ["api"])!) != nil,
        "a failed backfill must be reclaimable, not permanently latched"
    )
}

// `applyBackfill(to:scope:instance:streaming:tail:)`'s return value is
// what tells `ProjectWindowController.attemptBackfill(for:)` whether to
// re-queue the subject — this pins the two outcomes precisely, not just
// their side effects, so a version that returns the wrong boolean (even if
// it un-claims/doesn't-un-claim correctly by coincidence) fails here.
@Test @MainActor func applyBackfillReturnsWhetherItSucceeded() async {
    let router = LogRouter(capacity: 100)
    let stub = StubLogStreaming()
    let instance = makeInstance(port: 10350)
    stub.stubHistory([.fixture(resource: "api", text: "history one")], for: LogScope(resources: ["api"])!)

    guard let succeedingPane = router.claimBackfill(for: LogScope(resources: ["api"])!) else {
        Issue.record("expected a fresh resource subject to be claimable"); return
    }
    let succeeded = await router.applyBackfill(
        to: succeedingPane, scope: LogScope(resources: ["api"])!, instance: instance, streaming: stub, tail: 200
    )
    #expect(succeeded == true)

    guard let failingPane = router.claimBackfill(for: LogScope(resources: ["other"])!) else {
        Issue.record("expected a second, distinct fresh resource subject to be claimable"); return
    }
    let failed = await router.applyBackfill(
        to: failingPane, scope: LogScope(resources: ["other"])!, instance: instance, streaming: stub, tail: 0
    )
    #expect(failed == false)
}

// MARK: - Reference counting reached via restore, not via `openNewPane`
//
// Task 8's review flagged this as the one thing still open on the branch:
// `closingOneOfTwoPanesOnTheSameScopeLeavesTheOtherRendering` above proves
// the refcount survives one pane closing on the NORMAL open path
// (`openNewPane(_:)` twice, each producing its own `openBuffer(for:)` call).
// `TabSet.restore(from:)` — the path `applyPersistedLayout` now uses —
// reaches the identical "two panes, one scope" state by a different route:
// both restored tabs are appended to `TabSet.tabs` before anything has told
// the router about either one. Nothing previously proved the count that
// route produces is actually 2 rather than 1.
//
// The real wiring that turns "tabs restored" into "router told" is
// `ProjectWindowController.reconcileTabBuffers()` — it diffs
// `model.tabs.tabs` against a `knownTabs` baseline keyed by TAB ID (not by
// scope, precisely so two tabs on one scope produce two `openBuffer(for:)`
// calls), and that baseline starts empty on its first run, in `show()`,
// which happens well after `applyPersistedLayout(_:)` already restored both
// tabs from `init()`. That method lives in `ProjectWindowController.swift`,
// in the `Fulcrum` app target — `Package.swift` builds only the `FulcrumKit`
// library and its test target, so `reconcileTabBuffers()` itself is
// genuinely unreachable from `swift test`. The closest this suite can get:
// reproduce its from-empty-baseline diff verbatim — one `openBuffer(for:)`
// call per tab id `TabSet` actually produced, read off `tabs.tabs` itself
// rather than asserted by hand — so this test drives the router exactly as
// many times, and for exactly the reason, the real path does.
@Test @MainActor func restoringTwoPanesOnOneScopeLeavesTheSurvivorRenderingAfterOneCloses() async throws {
    let scope = try #require(LogScope(resources: ["auth-api"]))
    let tabs = TabSet()
    tabs.restore(from: [(scope, false), (scope, false)])
    #expect(tabs.tabs.count == 2, "both restored duplicates must survive restore, not collapse into one")

    let router = LogRouter(capacity: 100)
    // `reconcileTabBuffers()`'s from-empty-baseline diff, reproduced: every
    // tab id `TabSet.restore(from:)` just produced is "newly opened", so
    // each gets its own `openBuffer(for:)` call — never one call per
    // distinct scope.
    for tab in tabs.tabs {
        router.openBuffer(for: tab.scope)
    }

    router.ingest(.fixture(resource: "auth-api", text: "still here after a restored duplicate closes"))
    await router.tickForTesting()

    let closingID = try #require(tabs.tabs.first?.id)
    let survivorID = try #require(tabs.tabs.last?.id)
    tabs.close(closingID)
    router.closeBuffer(for: scope)                      // one restored pane closes

    #expect(tabs.tabs.map(\.id) == [survivorID])
    #expect(router.pane(for: scope).rows.count == 1)     // the survivor's buffer is untouched
}
