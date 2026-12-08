# macOS 27.0 project-window launch crash

The crash predates `fa219e5`. Both that commit and its parent `d620dc8`
abort on all three controlled launches at the default window size. Removing
every log tab does not prevent it. Replacing the inspector's entire body with
`Color.clear`, with no log tabs, also does not prevent it. Hiding the inspector
does. This isolates the failure to the inspector-visible project-window
layout, rather than requiring either the log filter bar or the inspector's
contents. It does not yet identify the individual constraint or prove an
intrinsic-size feedback mechanism.

No production fix was applied: the task explicitly reserves
`ProjectWindow*.swift` for the agent rewriting the window chrome and requires
stopping if the fix belongs there. The temporary `InspectorView.swift`
diagnostic edit was restored byte for byte. `LogFilterBarView.swift` retains
the narrow-pane improvements from `fa219e5`.

## Environment and build

- macOS 27.0, build 26A425; Xcode 27.2, build 27B52; arm64.
- Branch: `fix/ful-constraints-crash`, originally `b324be2` (only a
  documentation commit beyond `fa219e5`).
- Live Tilt rig: this worktree's `.rig/Tiltfile`, port **10437**.
- Release builds, with no source changes for the two historical comparisons.
  The requested build first failed because the development signing certificate
  was missing. All successful builds used the same ad hoc signing overrides:

  ```sh
  perl -e 'alarm 900; exec @ARGV' xcodebuild \
    -project Fulcrum/Fulcrum.xcodeproj -scheme Fulcrum \
    -configuration Release -destination 'platform=macOS' \
    -derivedDataPath ./.dd CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build
  ```

## Controlled trials

Each trial writes `openProjectTiltfilePaths`, deletes
`NSWindow Frame ProjectWindow.<absolute Tiltfile>`, and writes a fresh
`layout.<absolute Tiltfile>` JSON `Data` value. The default layout has the
inspector visible, sidebar/inspector widths 220, an empty resource filter, and
one pinned whole-instance tab selected at index zero. Clearing only the frame
key is insufficient: the default `ProjectLayout.openTabs` is empty.

Apps were launched as new instances using `NSWorkspace.openApplication`,
equivalent to `open -n`, with `-ApplePersistenceIgnoreState YES`. That argument
only bypasses AppKit's crash-recovery restoration; Fulcrum's own saved-layout
restore still runs. Successful trials ran for 20 seconds before SIGTERM was
sent to that trial's recorded PID. Window bounds were queried using
`CGWindowListCopyWindowInfo`, without capturing images.

| Build and layout | Crash count | PIDs |
| --- | --- | --- |
| `fa219e5`, default 900×600, one All Logs tab, inspector visible | **3/3** | 83327, 84579, 85916 |
| `d620dc8`, same layout | **3/3** | 20083, 21575, 23663 |
| `d620dc8`, default size, **no tabs**, inspector visible | **1/1** | 34258 |
| `d620dc8`, default size, one All Logs tab, **inspector hidden** | **0/1** | 39130 |
| `fa219e5` + temporary blank inspector, default size, **no tabs**, inspector visible | **3/3** | 35531, 35580, 35717 |
| Same blank-inspector build and no tabs, **inspector hidden** | **0/3** | 45809, 51077, 67112 |
| `fa219e5`, one All Logs tab, inspector visible, saved frame **1400×900** | **0/3** | 95319, 9820, 29091 |

The default is `setContentSize(900, 600)` in the controller; AppKit reports a
900×684 outer frame after installing the split view's window chrome. The wide
trials set `ProjectLayout.windowFrame` to `{{100, 100}, {1400, 900}}`; those
outer bounds were observed on all three launches.

All crashing controlled PIDs above were checked against the unified log for
the exact exception:

> The window has been marked as needing another Update Constraints in Window pass

The `.ips` reports show `EXC_CRASH` / `SIGABRT`, termination code 6, and the
AppKit constraint-update backtrace. The new reports contain
`-[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints]`, consistent
with the supplied `Fulcrum-2026-12-07-131023.ips` report.

### Recovery-dialog trap

Before using `ApplePersistenceIgnoreState`, the first `fa219e5` batch produced
two aborts and one process that stayed alive without a project window (PIDs
75360, 75430, 75490). The first `d620dc8` batch produced two such blocked
processes and one abort (93899, 5150, 11574). These are excluded from the
controlled counts above. A sample of PID 93899 showed
`NSPersistentUIRestorer.promptToIgnorePersistentStateWithCrashHistory` →
`NSAlert.runModal`. Counting that dialog as a successful launch would have
given a false result.

## Scope of the conclusion and handoff

The next investigation belongs at the boundary between the nested
`NavigationSplitView` / `.inspector` layout in `ProjectWindow.swift` and its
`NSHostingController` in `ProjectWindowController.swift`. In particular,
explicit host/window sizing or a revised inspector/split-view topology needs
testing there. Neither is a verified fix yet. A small independent app with a
split view and inspector survived ten seconds, including with ordinary host
sizing; the combination alone is insufficient to reproduce Fulcrum's failure.

`swift test` passed **all 834 tests**. No FulcrumKit imports were changed.
There is no fixed build, so the requested five successful 900×600 launches
have not been achieved. The three wide-window successes describe the
unmodified crashing revision, not a repaired build.

Drag-resize was not verified: `AXIsProcessTrusted()` returned false. The Tilt
rig emitted live logs, but receipt and presentation of that stream in the app
were not independently verified. No screenshots were attempted or saved,
as requested. Raw local evidence and harnesses remain in `.rig/`, including
`evidence/launches.jsonl`, `evidence/crash-summary.json`, copied `.ips`
reports, per-PID exception logs, build logs, and `evidence/swift-test.log`.
Neither `.rig/` nor `.dd/` is committed.

## Against feature/ful-modern-chrome

**Yes: the redesign fixes the reproduced launch crash in these trials.**
On the same macOS 27.0 build 26A425 and Xcode 27.2 build 27B52,
`feature/ful-modern-chrome` at `3ca9f3d` survived all eleven controlled
20-second launches, including five with the inspector visible at the default
900×600. This tests the redesign as a whole; it does not isolate which
individual chrome change removed the failure. No additional fix is proposed
or applied.

The detached worktree `~/Projects/fulcrum-crash-chrome` was built in Release
with the exact foreground build command above, including
`perl -e 'alarm 900; exec @ARGV'`, `-derivedDataPath ./.dd`,
`CODE_SIGN_IDENTITY=-`, and `CODE_SIGNING_REQUIRED=NO`. The build succeeded.
No source files were changed.

The original `.rig/Tiltfile` in `fulcrum-crash-27` was restarted on port
10437. The original harness procedure was reused, changing only the app
path to the redesign's Release product and adding a readback of the saved
layout for evidence. Each launch rewrote `openProjectTiltfilePaths`, deleted
the project's `NSWindow Frame ProjectWindow.<absolute Tiltfile>` key, and
seeded a fresh JSON `Data` layout with one pinned whole-instance (All Logs)
tab selected at index zero, the empty filter, and the requested inspector
visibility/frame. The redesign's saved split widths are the `sidebarWidth`
and `inspectorWidth` fields of `layout.<absolute Tiltfile>`; both were reset
to **220/220 before every trial**. Readback after each trial still showed
220/220; these are saved values, not independent measurements of the rendered
native split widths.

All launches used `NSWorkspace.openApplication` with a new application
instance and `-ApplePersistenceIgnoreState YES`. Each counted PID survived
the full 20 seconds, had its project window observed through
`CGWindowListCopyWindowInfo`, and then received PID-only SIGTERM.

| Build and layout | Crash count | PIDs |
| --- | --- | --- |
| `3ca9f3d`, default 900×600, one All Logs tab, inspector visible, widths 220/220 | **0/5** | 68919, 78699, 79466, 80222, 85225 |
| `3ca9f3d`, default 900×600, one All Logs tab, inspector hidden, widths 220/220 | **0/3** | 91750, 735, 3258 |
| `3ca9f3d`, saved frame 1400×900, one All Logs tab, inspector visible, widths 220/220 | **0/3** | 4255, 4957, 20331 |

The redesign's observed default outer bounds were **900×600**, rather than
the earlier layout's 900×684. Every counted wide-window launch had observed
outer bounds of **1400×900**. All eleven counted launches showed exactly one
project window, avoiding the recovery-dialog false positive described above.
No counted PID produced a crash report, and a unified-log query for all trial
PIDs found no occurrence of the constraint-update exception.

One initial wide run, PID 5679, also survived but showed an extra project
window. The shared open-project defaults had acquired the welcome-menu
rig's path, so that run was excluded and repeated as PID 20331 with a single
project window. A crash report appearing during the excluded run belonged
to unrelated PID 2428: its binary UUID
`16CECB34-95CE-3788-A8CE-00EB41BB3DEE` matched the older
`fulcrum-welcome-menu` build, whereas the tested redesign's UUID was
`46278500-4C8F-3FED-9731-FF247606EF3D`. That crash is not a redesign trial.

Raw local evidence remains under the original `.rig/evidence/`: the
`build-modern-chrome.log`, `trials-modern-chrome-*.log`, appended
`launches.jsonl` records, `modern-chrome-summary.json`, and
`exceptions-modern-chrome.log`. Both worktrees' `.dd` folders were removed,
the port-10437 rig was stopped after `tilt down --file` against its exact
Tiltfile, and the three defaults keys used by the trials were removed.
No screenshots were taken. No source changes or additional fix were needed;
interactive resizing was outside these launch trials.
