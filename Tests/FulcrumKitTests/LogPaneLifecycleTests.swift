import Foundation
import Testing
@testable import FulcrumKit

// MARK: - Harness
//
// This file used to be `DashboardLogLifecycleTests.swift`, driving every
// scenario through a `DashboardModel` wrapper. Task 16 retired that type —
// but `LogPaneModel.follow(_:)`'s own real-child-process lifecycle discipline
// (kill the child on `follow(nil)`, never deadlock cancelling one mid-flood)
// is `LogPaneModel`'s own guarantee, not something `DashboardModel` added:
// every scenario below constructs a bare `LogPaneModel` with no
// `DashboardModel`/`AppModel` in the loop at all, proving the coverage
// survives its old caller rather than disappearing with it.
//
// What did NOT survive: the DASHBOARD-specific orchestration tests this file
// used to also carry — switching which instance is followed mid-stream
// (`dashboard.selectedSidebarID = ...`), reopening the dashboard window
// (`dashboardWindowDidBecomeVisible()`), and discovery-driven re-pointing
// (`dashboard.followSelectedInstanceLogs()`). Those exercised the shared
// dashboard's OWN "one pane, whichever instance is selected" orchestration,
// which no longer exists — a project window follows only its own project's
// instance, through `ProjectWindowController.refreshLogStream()`/
// `stopLogStream()` (app target, real `LogStreamer` calls, untestable at
// this layer for the same reason `DashboardWindowController` always was).
// Retiring that orchestration is not a coverage hole; there is nothing left
// that does what those tests proved.
//
// Every test here drives a REAL `LogStreamer` against `/bin/sh` (never
// against a live `tilt`, same discipline `LogStreamerTests` uses) and
// verifies a real pid, the way that file's own doc comment insists on:
// asserting only that a stream ended proves nothing about the child still
// running behind it.

private struct TestTimeout: Error, CustomStringConvertible {
    let seconds: Double
    var description: String { "the operation did not finish within \(seconds)s" }
}

/// Fails, rather than hangs, when the thing under test stops making
/// progress — same shape and same reasoning as `LogStreamerTests.within`:
/// one test on this project once stalled a run for six minutes under
/// mutation with no diagnosis.
@discardableResult
private func within<T: Sendable>(
    _ seconds: Double = 10,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TestTimeout(seconds: seconds)
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

private func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

/// `ps` output for `pid`, or nil when no such process exists — makes a
/// failure say *what* survived instead of just "still alive".
private func psDescription(_ pid: Int32) async -> String? {
    let runner = ProcessCommandRunner(timeout: 5)
    guard let output = try? await runner.run(
        URL(fileURLWithPath: "/bin/ps"), ["-o", "state=,comm=", "-p", "\(pid)"]
    ) else { return nil }
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// Polls rather than asserting once: termination and reaping are
/// asynchronous, same as `LogStreamerTests`'s own cancellation tests.
private func waitForDeath(_ pid: Int32, timeout: Double = 10) async {
    let deadline = Date().addingTimeInterval(timeout)
    while isAlive(pid) && Date() < deadline {
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
}

private func instance(port: Int) -> TiltInstance {
    TiltInstance(entry: Kubeconfig.Entry(
        name: "tilt-\(port)", port: port,
        server: URL(string: "https://127.0.0.1:\(port + 45000)")!,
        certificateAuthorityPEM: Data("pem".utf8), token: "t\(port)"
    ))
}

/// A directory under `FileManager.default.temporaryDirectory`, unique per
/// test and removed by the caller's `defer` — same pattern
/// `RecentsStoreTests.fileStorageRoundTripsThroughARealFile` uses so a whole
/// directory (not a loose file) is what gets cleaned up.
private func makeScratchDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "fulcrum-log-lifecycle-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// A `LogStreamer` whose "tilt" is `/bin/sh`: each call writes its own pid to
/// a fresh, uniquely-numbered file in `directory` before looping, decoupling
/// pid discovery from the log-delivery channel entirely.
private final class PidFileStreamerFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let directory: URL

    init(directory: URL) { self.directory = directory }

    func makeStreamer() -> LogStreamer {
        LogStreamer(binary: URL(fileURLWithPath: "/bin/sh")) { [self] _, _ in
            let n = lock.withLock { count += 1; return count }
            let pidFile = directory.appendingPathComponent("call-\(n).pid").path
            let script = """
            echo $$ > '\(pidFile)'
            fmt='{"time":"2026-08-11T18:27:47+08:00","resource":"server","level":"info","message":"tick","spanID":"s","progressID":"","buildEvent":"","source":"runtime"}'
            while :; do echo "$fmt"; sleep 0.2; done
            """
            return ["-c", script]
        }
    }

    /// The pid the `n`th `stream(instance:tail:)` call's child reported,
    /// waiting for the file to appear rather than assuming it already has.
    func pid(forCall n: Int) async throws -> Int32 {
        let file = directory.appendingPathComponent("call-\(n).pid")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let contents = try? String(contentsOf: file, encoding: .utf8),
               let pid = Int32(contents.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw TestTimeout(seconds: 10)
    }
}

@MainActor
private func makePane(logStreaming: any LogStreaming) -> LogPaneModel {
    LogPaneModel(streaming: logStreaming, capacity: 5_000)
}

/// `LogPaneModel.follow(nil)` is what every real caller of `follow(_:)` uses
/// to stop a stream on its way out — `ProjectWindowController.stopLogStream()`
/// cancels its own `Task` directly instead (a different call shape, same
/// underlying `LogStreamer`), and the shared dashboard this replaced called
/// exactly this from both `DashboardWindowController.windowWillClose` and
/// `AppDelegate.applicationWillTerminate` before Task 16 retired it. Both of
/// those call sites did nothing but call `follow(nil)` — proving it once,
/// here, covers what proving it twice under two different narrations did.
@Test(.timeLimit(.minutes(1))) @MainActor func followingNilKillsTheRealChildProcess() async throws {
    let watchdog = MainThreadWatchdog("followingNilKillsTheRealChildProcess")
    defer { watchdog.done() }
    let directory = try makeScratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let factory = PidFileStreamerFactory(directory: directory)
    let pane = makePane(logStreaming: factory.makeStreamer())

    pane.follow(instance(port: 10370))
    let pid = try await within { try await factory.pid(forCall: 1) }
    #expect(isAlive(pid), "the child never came up")

    pane.follow(nil)

    try await within { await waitForDeath(pid) }
    let survivor = isAlive(pid) ? await psDescription(pid) : nil
    #expect(survivor == nil, "child pid \(pid) survived follow(nil): \(survivor ?? "")")
    #expect(!pane.isFollowingAnInstance)
}

/// Fails the run loudly when the main thread stops making progress.
///
/// `.timeLimit` cannot do this job, and every test in this file already
/// carries one. It enforces its limit by cancelling the test's `Task`, and a
/// deadlocked main actor never reaches a suspension point to notice — which
/// is exactly how an ABBA inversion between `LogStreamChild`'s mutex and the
/// concurrency runtime's task-status lock stalled a full-suite run for 13
/// minutes with no diagnosis, three times over. This runs on its own
/// `Thread`, outside the concurrency runtime, so it still fires when the main
/// thread is wedged. It cannot unblock a deadlock; it converts one into a
/// fast, named failure, which is the difference between a diagnosis and a
/// beachball.
private final class MainThreadWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    init(_ label: String, seconds: Double = 60) {
        let thread = Thread { [self] in
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
                if lock.withLock({ finished }) { return }
            }
            FileHandle.standardError.write(Data("""

            FATAL: \(label) made no progress for \(Int(seconds))s.
            The main thread is almost certainly deadlocked: check that nothing
            reached from AsyncThrowingStream's onTermination (LogStreamChild.stop)
            blocks on a lock the delivery path holds while calling yield.
            Sample the process to confirm: `sample <pid> 3`.

            """.utf8))
            exit(EXIT_FAILURE)
        }
        thread.stackSize = 512 * 1024
        thread.start()
    }

    func done() { lock.withLock { finished = true } }
}

/// Cancelling a stream whose child is flooding stdout is the exact shape that
/// once deadlocked: the delivery path is mid-`yield` while `follow(nil)`
/// cancels the consuming task on the main actor, so `LogStreamChild.stop`
/// blocked on a mutex held by `readStdout` → `emit` → `yield` →
/// `flagAsAndEnqueueOnExecutor`. The `--tail 2000` replay is precisely this
/// busy period, so the user-facing version was: click another project, close
/// the window, or quit while logs are pouring in, and the app never comes
/// back.
///
/// **What this test does and does not guarantee.** What it checks
/// deterministically is that each of 25 cancellations mid-flood actually
/// kills its child. It is *not* a reliable deadlock detector on its own: run
/// in isolation against the broken implementation it passed 25 and 60
/// iterations without hanging. What does detect the deadlock is the full
/// suite's contention — measured against the broken implementation, 3 of 3
/// full-suite runs hung, this test's watchdog firing in 2 of them and a
/// sibling test's in the third. The guarantee against this bug class comes
/// from the locking discipline documented on `LogStreamChild`; the watchdog
/// only ensures a regression costs 60 seconds and names itself instead of
/// stalling a run for 13 minutes.
///
/// This scenario has no production caller left after Task 16 retired the
/// shared dashboard's `follow(_:)`-driven pane — but `follow(_:)` remains
/// `LogPaneModel`'s own public streaming-control entry point, used as the
/// primary test harness throughout `LogPaneModelTests`/`LogPaneStaleStreamTests`,
/// and the underlying `LogStreamer`/`LogStreamChild` machinery it drives is
/// the same machinery `ProjectWindowController.stopLogStream()` cancels a
/// `Task` against today. Losing this guard would not be losing coverage of
/// dead code; it would be losing the one place this specific deadlock class
/// is proven not to recur under full-suite contention.
@Test(.timeLimit(.minutes(1))) @MainActor func cancellingAFloodingStreamNeverDeadlocks() async throws {
    let watchdog = MainThreadWatchdog("cancellingAFloodingStreamNeverDeadlocks")
    defer { watchdog.done() }

    let directory = try makeScratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let factory = FloodingStreamerFactory(directory: directory)
    let pane = makePane(logStreaming: factory.makeStreamer())

    for i in 1...25 {
        pane.follow(instance(port: 10370))
        // Wait for the child to exist before cancelling it, so cancellation
        // lands on a stream that is genuinely mid-delivery rather than one
        // still being spawned.
        let pid = try await factory.pid(forCall: i)
        try await Task.sleep(nanoseconds: 20_000_000)

        pane.follow(nil)

        await waitForDeath(pid)
        #expect(!isAlive(pid), "iteration \(i): child \(pid) survived cancellation")
    }
}

/// A child that floods stdout with no pause, so the delivery path is almost
/// always mid-yield when cancellation lands. `PidFileStreamerFactory`'s
/// `sleep 0.2` deliberately leaves that window mostly empty; this one removes
/// it, and that difference is what makes the deadlock reproducible.
private final class FloodingStreamerFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let directory: URL

    init(directory: URL) { self.directory = directory }

    func makeStreamer() -> LogStreamer {
        LogStreamer(binary: URL(fileURLWithPath: "/bin/sh")) { [self] _, _ in
            let n = lock.withLock { count += 1; return count }
            let pidFile = directory.appendingPathComponent("call-\(n).pid").path
            let script = """
            echo $$ > '\(pidFile)'
            fmt='{"time":"2026-08-11T18:27:47+08:00","resource":"server","level":"info","message":"flood","spanID":"s","progressID":"","buildEvent":"","source":"runtime"}'
            while :; do echo "$fmt"; done
            """
            return ["-c", script]
        }
    }

    func pid(forCall n: Int) async throws -> Int32 {
        let file = directory.appendingPathComponent("call-\(n).pid")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let contents = try? String(contentsOf: file, encoding: .utf8),
               let pid = Int32(contents.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw TestTimeout(seconds: 10)
    }
}
