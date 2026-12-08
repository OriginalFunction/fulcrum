# FUL-23: AppKit layout iterations on macOS 27.0

On `f82ab77`, a fresh project window at 900×600 with the inspector hidden logs AppKit's 300-iteration layout warning on every launch. The same window with the inspector visible does not. The warning is `LogColumnHeaderView`'s `.fixedSize(horizontal: false, vertical: true)` (`Fulcrum/Fulcrum/LogPaneView.swift`). Removing that modifier stops the warning. No production change was applied, and the temporary probes were reverted before this note.

The logged text, category `com.apple.AppKit:Layout`, is always rooted at the window frame:

> Warning: -layoutSubtreeIfNeeded for \<NSThemeFrame\> has continued for 300 iterations because -updateConstraints and/or -layout has kept the layout or constraints dirty. This problem should be fixed. Future iterations will be artificially limited.

One hidden-inspector launch also logged, once, that `-layoutSubtreeIfNeeded` was called on a view already being laid out (`_NSDetectedLayoutRecursion`). There is no crash.

## Trials

Same procedure as `docs/testing/2026-12-07-macos-27-launch-crash.md`: each launch wrote `openProjectTiltfilePaths`, deleted `NSWindow Frame ProjectWindow.<absolute Tiltfile>`, and wrote a fresh `layout.<absolute Tiltfile>` (`sidebarWidth`/`inspectorWidth` 220, empty filter, one pinned whole-instance tab at index 0). The binary was the Release build of this commit, run directly with `-ApplePersistenceIgnoreState YES`, held 20 seconds, then SIGTERM on that PID. Bounds came from `CGWindowListCopyWindowInfo`. The log predicate was `process == "Fulcrum"` at debug level; counts below are lines from that trial's own PID only.

The counted launches used an isolated bundle id, `com.originalfunction.fulcrum.ful23inv`, so they did not write the shared Fulcrum domain. Outer bounds were 900×600 at (510, 120), or 1400×900 at (100, 80) when `windowFrame` was `{{100, 100}, {1400, 900}}`. Every row was alive for the full 20 seconds with the rig attached.

| Layout | Warning |
| --- | --- |
| 900×600, inspector visible, one All Logs tab | **0/5** (54999, 55550, 61135, 70290, 71999) |
| 1400×900, inspector visible, one All Logs tab | **0/3** (72475, 80467, 214) |
| 900×600, inspector hidden, one All Logs tab, unmodified UI | **3/3** (3922, 17226, 17492) |

An earlier unified-log line on this same commit (upgrade-test PID 57077, inspector visible) is the warning once. These fresh visible layouts did not reproduce it. Hiding the inspector is the reliable trigger here. That is the reverse of the pre-redesign constraint abort, which required the inspector to be visible.

## What removal stops it

All of the following are 900×600 with the inspector hidden. "Stops" means 0 warnings across the three launches.

| Probe | Warnings | Result |
| --- | --- | --- |
| No log tabs (`tabs.closeAll()` after restore; an empty `openTabs` array does not do this, because `TabSet.restore` keeps the default tab) | **0/3** (36794, 41615, 45582) | stops |
| `onGeometryChange` removed, so `paneWidth` stays 440 | **3/3** (61346, 70987, 71558) | remains |
| Toolbar tab-strip `.frame(minWidth: 160, idealWidth: 420, maxWidth: 640)` removed | **3/3** (74596, 74885, 77656) | remains |
| Filter bar's `ViewThatFits` replaced by the two-row stack | **3/3** (3858, 9050, 17572) | remains |
| Log list replaced by `Color.clear` | **3/3** (46073, 51327, 55199) | remains |
| Filter bar removed as well | **3/3** (78674, 93900, 99370) | remains |
| Only `LogColumnHeaderView` left in the pane | **3/3** (20193, 22536, 22942) | remains |
| That header removed too, pane is an expanding `Color.clear` | **0/3** (65661, 66267, 73683) | stops |
| Header restored, its `.frame(maxWidth: .infinity)` removed, `.fixedSize` kept | **3/3** (98013, 98406, 98778) | remains |
| Header restored including the expanding frame, `.fixedSize(horizontal: false, vertical: true)` removed | **0/3** (378, 1104, 1798) | stops |

`paneWidth` feedback, the tab-strip frame, `ViewThatFits`, the log rows, the filter bar, and the header's expanding frame all still warn. The two edits that go quiet are unmounting the log pane, and leaving the pane mounted but deleting the header's vertical `fixedSize`. The filter bar's own `.fixedSize()` calls (both axes) are still in the tree for the "remains" rows above, and removing the whole filter bar does not clear the warning.

## Which view keeps laying out

The warning names `NSThemeFrame` because that is the view passed to `-layoutSubtreeIfNeeded`. The 300 passes are inside that one call. A `DYLD_INSERT` count of `-layout`, `-updateConstraints`, and `-layoutSubtreeIfNeeded`, on the reduced UI that still warns (header present, list and filter bar absent, inspector hidden, PID 44826), shows who actually runs:

| View | `-layout` | Superview chain sampled mid-run |
| --- | --- | --- |
| `NSSplitView` | 766 | inside SwiftUI's `SystemSplitView` (the inspector column split) |
| `NSView` | 345 | inside `NavigationSplitRepresentable` |
| `_NSSplitViewItemViewWrapper` | 312 | directly inside that inspector `NSSplitView` |
| `NSThemeFrame` | 5 | the window root (30 subtree entries, not 300) |

The same reduced UI with only `.fixedSize(horizontal: false, vertical: true)` deleted (PID 43636) lays that `NSSplitView` class out 14 times and logs no warning. Selectable log text is not required: this trace had no log rows, and `AppKitTextInteractionView` was not in the hot set. The final settled frames are ordinary in both launches (sidebar 220, window 900×600). The failure is the passes, not a stuck window size.

`.fixedSize(horizontal: false, vertical: true)` sizes the header's height from the width the split view proposes. With the inspector hidden, that inner split view is still mounted and does not settle, so `-layout` dirties constraints again. `hosting.sizingOptions = []` already stops the hosting view from resizing the window; it does not stop this inner loop.

## Proposed fix

Delete `.fixedSize(horizontal: false, vertical: true)` on `LogColumnHeaderView` (line 454). That is the smallest edit that matches the probe which went from 3/3 to 0/3 while the header, its column frames, and its `.frame(maxWidth: .infinity)` stayed.

The comment immediately above that line says `BorderColumnSpacer` (`Color.clear.frame(width: 3, height: 0)`) is what keeps the header at label height and what fixes the baseline. The `fixedSize` is described as a leftover guard from when a clear color in the header claimed ~400pt. The launches with the guard deleted settled without a ~400pt AppKit view; the header's own SwiftUI height was not measured separately. Whoever applies the fix should look at the column-header band once, at 900×600 with the inspector hidden and with it shown. If a clamp is still wanted, a constant height does not depend on the width the split view proposes. That alternative was not trialled. This investigation did not change the app.
