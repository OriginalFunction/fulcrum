import Foundation

/// Streams a tilt instance's logs by following a `tilt logs … --follow` child
/// process, decoding one `LogLine` per JSON line of its stdout.
///
/// The child is long-lived — it runs for as long as the instance stays
/// selected — which is what separates this from `ProcessCommandRunner`. The
/// lessons that path already learned still apply (stdout and stderr must be
/// drained concurrently or a 64 KB pipe fills and the child blocks forever),
/// but its cancellation story does not transfer: it races a
/// `Task.detached` blocking read against a timeout and abandons the read,
/// which is survivable for a command that was going to finish in seconds and
/// is not survivable here. This spawns no reader tasks at all. Both pipes are
/// drained by `readabilityHandler`, which is event-driven, holds no thread
/// while idle, and is removed the instant its handle reaches EOF.
public struct LogStreamer: LogStreaming {
    /// Builds the child's argv from the instance and the tail bound.
    /// Injectable so tests can drive the whole pipeline — spawn, drain,
    /// decode, cancel — with `/bin/sh` emitting canned JSON Lines instead of
    /// needing a live `tilt up` on the developer's machine.
    public typealias ArgumentBuilder = @Sendable (TiltInstance, Int) -> [String]
    /// Builds the one-shot `history(instance:scope:tail:)` child's argv —
    /// see `tiltLogsHistoryArguments`. A separate typealias from
    /// `ArgumentBuilder`, not a reuse of it, because this path takes a scope
    /// and the streaming path never does — see that builder's own doc
    /// comment for why.
    public typealias HistoryArgumentBuilder = @Sendable (TiltInstance, LogScope, Int) -> [String]

    /// tilt's positional resource filter over-returns rather than under- or
    /// exactly-returning — see `tiltLogsHistoryArguments`'s doc comment for
    /// the full measurement. **The leak is RESOURCE-DEPENDENT, not
    /// name-count-dependent** — a follow-up sample against the developer's
    /// real 49-resource instance, `--tail 120`, no `--follow`:
    ///
    /// ```
    /// ai-api                                120 lines, 120 wanted   clean
    /// nginx-proxy                           120 lines, 120 wanted   clean
    /// compliance-api                        120 lines, 120 wanted   clean
    /// tenant-service (--tail 200)           200 lines, 200 wanted   clean
    /// tenant-service + platform-backend     200 lines, 200 wanted   clean
    /// auth-service                          120 lines, 112 wanted   93%
    /// (Tiltfile)                            120 lines,  86 wanted   72%
    /// ```
    ///
    /// Four resources — including a genuine two-name request — came back
    /// perfectly clean. `auth-service` leaked 8 lines (6 `ai-api`, 2
    /// `video-thumbnail-processor`); `(Tiltfile)` leaked 34 lines across 10
    /// other resources, a 28% contamination rate. The pattern reads as
    /// shared build-log spans: the leaked names on both dirty samples are
    /// resources built around the same time as the requested one, not a
    /// fixed fraction of `--tail`. **A clean sample proves nothing about the
    /// filter being unnecessary** — it is resource luck, not evidence the
    /// mechanism is reliable; `(Tiltfile)` is the pane most likely to matter
    /// when something is broken, and it is also the worst-observed case.
    ///
    /// `historyDiscardsLinesTiltReturnedForOtherResources`'s and
    /// `historyForATwoResourceScopeKeepsBothAndDropsOthers`'s own mutation
    /// step (drop the client-side filter, watch both fail) already proves
    /// the filter is load-bearing; this data shows how bad the real-world
    /// case gets — 28% foreign on `(Tiltfile)`, not the earlier sample's 3%.
    ///
    /// **1.5, chosen to cover the observed worst case with margin, not
    /// merely to reach it.** `(Tiltfile)` yielded 86/120 = ~71.7% wanted;
    /// covering that exactly needs `1 / 0.717 ≈ 1.4`. Sitting right at that
    /// line leaves zero room for the fact this is a SINGLE sample — the next
    /// `(Tiltfile)` fetch could easily land a little worse. 1.5 asks tilt to
    /// serialize 50% more than `tail` and, on the measured worst case,
    /// yields `180 × 0.717 ≈ 129` wanted lines against a `tail` of 120 — real
    /// headroom, not an exact fit. This is a judgement call, not a derived
    /// number: a smaller factor (1.25–1.4) would still usually be enough and
    /// costs less bandwidth on every fetch, clean or not, to protect the
    /// unlucky ones. Chose to pay that cost, because a silent partial
    /// backfill on the pane most likely to be open during an incident is a
    /// worse failure than a slightly larger `tilt logs` call.
    ///
    /// **Applies to every NARROW scope, one resource name or several** — the
    /// two-name sample above came back clean, so leakage is NOT proportional
    /// to how many names are hinted; it tracks the specific resource
    /// requested instead. **Does NOT apply to a whole-instance scope.**
    /// `LogScope.matches(_:)` is unconditionally `true` for whole-instance,
    /// so nothing the client filter below discards — the over-request exists
    /// to compensate for discarding, and there is none to compensate for.
    /// `history` uses `tail` unmodified for that case.
    private static let historyOverRequestFactor = 1.5

    private let binary: URL?
    private let arguments: ArgumentBuilder
    private let historyArguments: HistoryArgumentBuilder
    private let historyRunner: any CommandRunning

    /// - Parameter binary: the `tilt` executable, `nil` when it could not be
    ///   found. Optional rather than a failable init because "tilt isn't
    ///   installed" has to reach the user as a message in the log pane, and a
    ///   `LogStreamer` that could not be constructed has nowhere to say it.
    /// - Parameter historyRunner: how `history(instance:scope:tail:)` runs
    ///   its one-shot child. A separate seam from the streaming path's own
    ///   `LogStreamChild` — that machinery exists to keep a long-lived
    ///   `--follow` child's pipes drained without blocking, which a command
    ///   that exits on its own after printing `tail` lines does not need.
    ///   `CommandRunning` (the same seam `TiltActions` already uses for its
    ///   own one-shot commands) is enough, and lets tests drive `history`
    ///   with `StubCommandRunner` instead of a real `tilt`.
    public init(
        binary: URL? = TiltBinary.locate(),
        arguments: @escaping ArgumentBuilder = LogStreamer.tiltLogsArguments,
        historyArguments: @escaping HistoryArgumentBuilder = LogStreamer.tiltLogsHistoryArguments,
        historyRunner: any CommandRunning = ProcessCommandRunner()
    ) {
        self.binary = binary
        self.arguments = arguments
        self.historyArguments = historyArguments
        self.historyRunner = historyRunner
    }

    /// The real streaming command, verified against live tilt v0.36.3 on
    /// 2026-08-11.
    ///
    /// Two things about it are load-bearing and were established by
    /// measurement, not by reading `--help`:
    ///
    /// - `--tail` is always passed. `--follow` on its own replays the entire
    ///   history before it starts following — 24,128 lines / 5.7 MB in 20
    ///   seconds from one 20-hour-old instance. `--tail 50 --follow` on the
    ///   same instance gave 76 lines in 12 seconds.
    /// - No resource name is EVER passed on this path, unconditionally —
    ///   unlike `tiltLogsHistoryArguments` below, which does pass one or more
    ///   for a narrow scope. Both decisions trace back to the same broken
    ///   positional filter (see that builder's doc comment for the current
    ///   measurement); this path just has no single scope to hint at even if
    ///   the filter were reliable — one `--follow` child feeds every open tab
    ///   (`LogRouter` demultiplexes it), so filtering happens entirely
    ///   client-side, on `LogLine.resource`, in `LogRouter.ingest(_:)`.
    public static let tiltLogsArguments: ArgumentBuilder = { instance, tail in
        ["logs", "--port", "\(instance.webPort)", "--json", "--tail", "\(tail)", "--follow"]
    }

    /// The one-shot history command behind `history(instance:scope:tail:)`.
    /// Same shape as `tiltLogsArguments` but with two differences: no
    /// `--follow` — the child is expected to exit once it has printed `tail`
    /// lines — and, for a NARROW scope, every one of its resource names IS
    /// passed, positionally, sorted for a deterministic argv. A whole-instance
    /// scope passes none, exactly like `tiltLogsArguments`.
    ///
    /// **MEASURED, and it changes the design.** Re-measured 2026-08-17
    /// against a real 49-resource instance on tilt v0.36.3, updating (not
    /// contradicting) `tiltLogsArguments`'s own earlier finding that the
    /// positional filter is broken:
    ///
    /// ```
    /// tilt logs --port 10350 tenant-service --tail 200 --json
    ///   200 lines returned
    ///   194  'tenant-service'
    ///     4  'platform-backend'      <-- not asked for
    ///     2  'platform-frontend'     <-- not asked for
    /// ```
    ///
    /// So a resource name is a YIELD HINT, not a filter: with it, ~97% of the
    /// returned lines are the wanted resource; without any resource name, on
    /// the same instance, `tenant-service` was 39 of 400 lines — under 10%.
    /// Passing it is worth roughly a 10x yield improvement on the same
    /// `--tail`, which is why a narrow scope's `history` call passes every
    /// name it has even though `tiltLogsArguments` never passes one. It does
    /// NOT remove the need for `history` to filter its result with
    /// `LogScope.matches(_:)` afterward — see `historyOverRequestFactor` for
    /// how `history` compensates for what it still discards.
    ///
    /// **Cleanliness is resource-dependent, not name-count-dependent** — see
    /// `historyOverRequestFactor`'s own doc comment for the full follow-up
    /// measurement (`--tail 120`, same instance): four resources including a
    /// genuine two-name request came back perfectly clean, but `auth-service`
    /// leaked 8/120 lines and `(Tiltfile)` leaked 34/120 — 28% foreign. A
    /// clean sample here does not mean the filter is unnecessary; it means
    /// that particular resource got lucky.
    public static let tiltLogsHistoryArguments: HistoryArgumentBuilder = { instance, scope, tail in
        var argv = ["logs", "--port", "\(instance.webPort)", "--json", "--tail", "\(tail)"]
        argv.append(contentsOf: scope.resourceNames.sorted())
        return argv
    }

    public func stream(instance: TiltInstance, tail: Int) -> AsyncThrowingStream<LogLine, any Error> {
        // Unbounded buffering, deliberately. The alternative policies drop
        // lines when a consumer falls behind, and drop them *silently* —
        // which is this project's recurring failure mode. The bound on
        // retained lines belongs downstream in `LogBuffer`, which at least
        // counts what it dropped. Unbounded also means `yield` never blocks
        // the pipe drain, which is what keeps a 5.7 MB replay burst from
        // backing up into the child.
        AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            guard tail > 0 else {
                continuation.finish(throwing: TiltActionError.invalidArgument(
                    "A log stream needs a positive --tail bound, got \(tail)."
                ))
                return
            }
            guard let binary else {
                continuation.finish(throwing: TiltActionError.invalidArgument(
                    "Could not find the tilt executable. Install tilt, or set FULCRUM_TILT_PATH to its full path."
                ))
                return
            }

            let child = LogStreamChild(
                binary: binary,
                arguments: arguments(instance, tail),
                continuation: continuation
            )
            // Set before launching, so there is no window in which the child
            // is running but nothing is registered to kill it.
            continuation.onTermination = { _ in child.stop() }
            child.start()
        }
    }

    /// The real one-shot history fetch. Runs `tiltLogsHistoryArguments`
    /// through `historyRunner`, decodes every complete line it prints, and
    /// discards whatever tilt handed back that `scope` did not ask for —
    /// see that builder's doc comment for the measurement this filter exists
    /// to correct. **Not optional** — see this method's own protocol doc
    /// comment (`LogStreaming.history(instance:scope:tail:)`) for why
    /// skipping it is a visible correctness bug, not a rounding error.
    public func history(instance: TiltInstance, scope: LogScope, tail: Int) async throws -> [LogLine] {
        guard tail > 0 else {
            throw TiltActionError.invalidArgument(
                "A log history fetch needs a positive tail bound, got \(tail)."
            )
        }
        guard let binary else {
            throw TiltActionError.invalidArgument(
                "Could not find the tilt executable. Install tilt, or set FULCRUM_TILT_PATH to its full path."
            )
        }

        // See `historyOverRequestFactor`'s doc comment for why this is not
        // just `tail` for a narrow scope, and why a whole-instance scope
        // (nothing for the client-side filter below to discard) skips the
        // over-request entirely.
        let requestedTail = scope.isWholeInstance
            ? tail
            : Int((Double(tail) * Self.historyOverRequestFactor).rounded(.up))
        let output = try await historyRunner.run(binary, historyArguments(instance, scope, requestedTail))

        let decoder = JSONDecoder()
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw -> LogLine? in
            // Malformed lines are skipped, not fatal — the same policy
            // `LogStreamChild.emit(_:)` uses for the streaming path, and for
            // the same reason: tilt interleaves plain text with its JSON.
            try? decoder.decode(LogLine.self, from: Data(raw.utf8))
        }
        // The client-side filter the doc comments above describe: tilt's own
        // positional filter is a hint, not a guarantee. A whole-instance
        // scope matches every line unconditionally, so this is a no-op for
        // it — nothing was ever discarded for it in the first place.
        return lines.filter { scope.matches($0.resource) }
    }
}


/// One running `tilt logs` child and everything attached to it.
///
/// **Locking discipline — read this before changing anything below.**
///
/// All stream state (`partialLine`, the EOF flags, `exitStatus`, `didFinish`,
/// `didStop`) is confined to `queue`, a serial queue, and every line is
/// delivered from there too. Confinement, not a mutex, is what serialises the
/// pipe reads against the post-exit EOF watch. Exactly one datum crosses
/// threads — `readsInFlight` — and its lock is held for an increment and
/// nothing else.
///
/// Two rules make this deadlock-free, and both are load-bearing:
///
/// 1. **Nothing in `stop()` waits.** It is called from the stream's
///    `onTermination`, which the runtime runs while it holds the cancelled
///    task's status record. An earlier version took a mutex there. The stdout
///    handler held that same mutex while calling `continuation.yield`, which
///    needs the task machinery the canceller is holding — a textbook ABBA
///    inversion, and because the canceller was `LogPaneModel.follow(nil)` on
///    the main actor, the symptom was a permanently beachballed app on window
///    close, quit, or switching projects mid-replay. Nothing here may block on
///    anything the delivery path can hold.
///
/// 2. **No lock is ever held across `continuation.yield`.** `yield` re-enters
///    the concurrency runtime; anything held across it can be waited on by a
///    thread that runtime already owns. `emit` is called only from `queue`,
///    holding nothing.
///
/// The handler closures capture `self` **strongly**, on purpose. A weak
/// capture would let this object deallocate while the child was still
/// running, leaving a live process with nothing left to notice its output or
/// its death — precisely the orphan this class exists to prevent. The
/// resulting `self → Pipe → handler → self` cycle is broken by `teardown()`,
/// which every ending path reaches.
private final class LogStreamChild: @unchecked Sendable {
    /// How often, once the child has exited, to check whether its pipes have
    /// anything left in them — see `scheduleEOFWatch(until:)`.
    private static let eofPollInterval: TimeInterval = 0.25

    /// The hard ceiling on how long a stream may outlive its child. Only
    /// reachable if something keeps *writing* to an inherited pipe after the
    /// child is gone; the ordinary case ends within one poll interval.
    private static let maxDrainAfterExit: TimeInterval = 10

    /// How long a terminated child gets to die politely before SIGKILL.
    private static let sigkillGrace: TimeInterval = 2

    /// Only the tail of stderr is kept. It exists to explain a failure, and
    /// an hours-long stream can produce far more of it than any error message
    /// should carry.
    private static let stderrTailLimit = 8 * 1024

    private let binary: URL
    private let arguments: [String]
    private let continuation: AsyncThrowingStream<LogLine, any Error>.Continuation

    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()

    /// The single place stream state is touched and lines are delivered.
    /// Serial, so a delivery and the EOF watch can never interleave.
    private let queue = DispatchQueue(label: "com.fulcrum.log-stream")

    // MARK: State confined to `queue`

    /// Only ever used from `queue`.
    private let decoder = JSONDecoder()
    /// Bytes read from stdout but not yet terminated by a newline. A 5.7 MB
    /// burst does not arrive on line boundaries; this is what makes an object
    /// split across two reads still decode. Its size is bounded by the
    /// producer's longest line, which for `tilt logs --json` is one log line.
    private var partialLine = Data()
    private var capturedStderr = Data()
    private var stdoutAtEOF = false
    private var stderrAtEOF = false
    private var exitStatus: Int32?
    private var didFinish = false
    /// Set by `stop()`. Turns the SIGTERM-shaped ending that follows into a
    /// clean one rather than an error about the signal we sent ourselves.
    private var didStop = false

    // MARK: The one cross-thread datum

    /// Reads taken out of a pipe but not yet delivered.
    ///
    /// Incremented on the readability handler's own thread *before* the read,
    /// decremented on `queue` after the lines are out. The EOF watch consults
    /// it because `poll` cannot: once `availableData` has emptied the pipe,
    /// the kernel has nothing left to report, yet those bytes have not reached
    /// the consumer. Ending the stream in that window is what silently dropped
    /// the last lines of a burst.
    private let inFlightLock = NSLock()
    private var readsInFlight = 0

    init(
        binary: URL,
        arguments: [String],
        continuation: AsyncThrowingStream<LogLine, any Error>.Continuation
    ) {
        self.binary = binary
        self.arguments = arguments
        self.continuation = continuation
    }

    func start() {
        process.executableURL = binary
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // Never let a child inherit — and compete for — this process's stdin.
        process.standardInput = FileHandle.nullDevice

        // `availableData` is called here, on the source's own callback, and
        // never on `queue`: it *blocks* when the pipe is empty and a writer is
        // still open, and only this callback carries the guarantee that it is
        // not. Reading it from a queue block would eventually wedge that queue
        // — and with it every stop and every delivery behind it.
        stdoutPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = readIntoFlight(from: handle)
            queue.async { [self] in
                defer { endRead() }
                deliverStdout(data)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = readIntoFlight(from: handle)
            queue.async { [self] in
                defer { endRead() }
                deliverStderr(data)
            }
        }
        process.terminationHandler = { [self] finished in
            let status = finished.terminationStatus
            queue.async { [self] in recordExit(status) }
        }

        do {
            try process.run()
        } catch {
            let reason = error.localizedDescription
            queue.async { [self] in
                guard !didFinish else { return }
                didFinish = true
                continuation.finish(throwing: TiltActionError.launchFailed(binary: binary, reason: reason))
            }
            teardown()
        }
    }

    /// Terminates the child and guarantees it stays terminated.
    ///
    /// Reached from `onTermination`, which fires whether the consumer
    /// cancelled its task, broke out of the loop, or simply released the
    /// stream. SIGTERM first — tilt gets to exit on its own terms — then
    /// SIGKILL if it is still there a moment later, because a child that
    /// ignored SIGTERM would otherwise keep both the process and its pipe
    /// alive for the rest of the session.
    ///
    /// Every line here is non-blocking by design; see rule 1 on the type.
    /// `didStop` is set by a queued block rather than directly, and that block
    /// is enqueued *before* the signal, so it is ordered ahead of the
    /// `recordExit` that the signal will cause.
    func stop() {
        queue.async { [self] in didStop = true }
        if process.isRunning { process.terminate() }
        queue.asyncAfter(deadline: .now() + Self.sigkillGrace) { [self] in
            guard process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }

    // MARK: - Draining

    /// Marks a read as in flight and takes the bytes out of the pipe. Runs on
    /// the readability handler's thread, never on `queue`.
    private func readIntoFlight(from handle: FileHandle) -> Data {
        inFlightLock.withLock { readsInFlight += 1 }
        let data = handle.availableData
        if data.isEmpty {
            // Empty means EOF. The handler must come off now: at EOF the
            // underlying dispatch source stays readable and would spin.
            handle.readabilityHandler = nil
        }
        return data
    }

    private func endRead() {
        inFlightLock.withLock { readsInFlight -= 1 }
    }

    private func deliverStdout(_ data: Data) {
        guard !data.isEmpty else {
            stdoutAtEOF = true
            // Anything left in `partialLine` — a child killed mid-line, or one
            // whose last line simply had no trailing newline — is flushed by
            // `finishIfComplete()`.
            finishIfComplete()
            return
        }
        partialLine.append(data)
        for line in takeCompleteLines() { emit(line) }
    }

    private func deliverStderr(_ data: Data) {
        guard !data.isEmpty else {
            stderrAtEOF = true
            finishIfComplete()
            return
        }
        // Drained even though nothing consumes it live, because not draining
        // it is the 64 KB deadlock: tilt writes plain text here, fills the
        // pipe, blocks on the write, and stops producing stdout entirely.
        capturedStderr.append(data)
        if capturedStderr.count > Self.stderrTailLimit {
            capturedStderr.removeFirst(capturedStderr.count - Self.stderrTailLimit)
        }
    }

    /// Splits every complete line out of `partialLine`, leaving any unfinished
    /// tail behind for the next read.
    ///
    /// Scans once and copies the remainder once, rather than re-slicing the
    /// buffer per line: a single 64 KB read can hold hundreds of lines, and
    /// re-slicing each time makes that quadratic.
    private func takeCompleteLines() -> [Data] {
        var lines: [Data] = []
        var lineStart = partialLine.startIndex
        var index = partialLine.startIndex
        while index < partialLine.endIndex {
            if partialLine[index] == UInt8(ascii: "\n") {
                lines.append(Data(partialLine[lineStart..<index]))
                lineStart = partialLine.index(after: index)
            }
            index = partialLine.index(after: index)
        }
        partialLine = lineStart == partialLine.endIndex ? Data() : Data(partialLine[lineStart...])
        return lines
    }

    /// Decodes one line and hands it to the consumer. An undecodable line is
    /// skipped, not fatal: tilt interleaves plain text with its JSON, and
    /// ending the stream on the first banner line would cost the user every
    /// log that came after it.
    ///
    /// Called only from `queue`, holding no lock — see rule 2 on the type.
    private func emit(_ raw: Data) {
        guard !raw.isEmpty, let line = try? decoder.decode(LogLine.self, from: raw) else { return }
        continuation.yield(line)
    }

    // MARK: - Ending

    private func recordExit(_ status: Int32) {
        exitStatus = status
        finishIfComplete()
        scheduleEOFWatch(until: Date().addingTimeInterval(Self.maxDrainAfterExit))
    }

    /// Ends a stream whose child has exited but whose pipes never reached EOF.
    ///
    /// EOF normally arrives with the exit, because the child held the only
    /// write ends. It does not when the child left something behind holding an
    /// inherited pipe — then "wait for EOF" means "wait for that", possibly
    /// forever, and a log pane still following a process that died is the same
    /// failure as one that ended silently, pointed the other way.
    ///
    /// The wait ends on a *fact*, not a guess: the child is dead, so
    /// everything it ever wrote is already in the pipe or in flight, and with
    /// no read in flight and `poll` reporting nothing readable there is
    /// nothing of the child's left to lose. Only a still-running writer can
    /// extend this, and `maxDrainAfterExit` caps even that so the stream
    /// always ends.
    private func scheduleEOFWatch(until deadline: Date) {
        queue.asyncAfter(deadline: .now() + Self.eofPollInterval) { [self] in
            guard !didFinish else { return }
            let stillArriving = inFlightLock.withLock { readsInFlight > 0 } || !pipesAreDrained()
            guard !stillArriving || Date() >= deadline else {
                scheduleEOFWatch(until: deadline)
                return
            }
            stdoutAtEOF = true
            stderrAtEOF = true
            finishIfComplete()
        }
    }

    /// True when no pipe still being read has anything waiting in it. A handle
    /// that already hit EOF is excluded rather than polled: it stays readable
    /// forever (a zero-length read), which would otherwise read as "still
    /// draining" for as long as the other pipe's writer lived.
    private func pipesAreDrained() -> Bool {
        var descriptors: [pollfd] = []
        if !stdoutAtEOF {
            descriptors.append(pollfd(
                fd: stdoutPipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0
            ))
        }
        if !stderrAtEOF {
            descriptors.append(pollfd(
                fd: stderrPipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0
            ))
        }
        guard !descriptors.isEmpty else { return true }
        return descriptors.withUnsafeMutableBufferPointer { buffer in
            poll(buffer.baseAddress, nfds_t(buffer.count), 0) == 0
        }
    }

    /// Ends the stream once the child has exited *and* its output is fully
    /// delivered — both, because a child can exit while a burst is still in
    /// the pipe, and truncating that would drop real logs.
    ///
    /// The last unterminated line is flushed here, before the finish, and that
    /// placement is load-bearing. It used to be flushed by the stdout EOF
    /// handler, which published `stdoutAtEOF` and only then emitted the
    /// residual; in between, this method — reached from the termination
    /// handler on another thread — saw a complete set of conditions and ended
    /// the stream first, so the residual's `yield` was dropped. Measured at
    /// ~5% of runs under concurrency (19 losses in 400 streams), which as a
    /// once-in-seven full-suite flake looked like a test artifact rather than
    /// the data loss it was. Queue confinement now makes that ordering the
    /// only one available.
    private func finishIfComplete() {
        guard stdoutAtEOF, stderrAtEOF, let status = exitStatus, !didFinish else { return }
        didFinish = true

        let residual = partialLine
        partialLine = Data()
        emit(residual)

        // A child we killed ourselves reports the signal we sent it; that is
        // not a failure to report to anyone.
        if didStop || status == 0 {
            continuation.finish()
        } else {
            // The distinction that matters: a stream that ends because tilt
            // died is not the same as a stream that ends because there was
            // nothing more to say, and only this branch can tell the user
            // which one they are looking at.
            continuation.finish(throwing: TiltActionError.commandFailed(
                exitCode: status, stderr: String(decoding: capturedStderr, as: UTF8.self)
            ))
        }
        teardown()
    }

    /// Releases the handlers, and with them the retain cycle that kept this
    /// object alive while the child was running.
    private func teardown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
    }
}
