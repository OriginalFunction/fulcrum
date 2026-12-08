# FUL-25 accessibility revision

Merged `origin/fix/2.0-release` at `5bc89c8` into this branch as `a5dd3fa`
before editing. The accessibility fix is `6f03092`. Only
`Fulcrum/Fulcrum/TabStripView.swift` was edited for this revision; the other
source changes belong to that requested upstream merge.

## Review fixes

| Item | Change | Check |
| --- | --- | --- |
| HIGH: inactive close buttons missing from AX | Line 241 applies opacity only to the `xmark` image inside the label. The button remains at full opacity with its explicit “Close …” label. | Both 900×600 and 1400×900 ten-tab AX trees contain ten enabled close buttons, including the nine inactive tabs. One-tab trees contain one. |
| MEDIUM: invisible overflow menu reachable by keyboard | Line 122 disables the menu when there is no overflow **or** there are no tabs. The permanent 24×26-point slot, opacity, hit-testing and AX hiding remain unchanged. | One-tab trees expose no All panes menu; ten-tab trees expose one enabled menu. Closing the final tab also leaves no menu and Tab reaches the resource filter. With one tab and Full Keyboard Access, Tab moved from the tab to its close button, then to the log filter without focusing the invisible menu. |
| LOW: close button not keyboard reachable | Line 244 adds `.focusable()` before `.focused($isCloseFocused)`, matching the tab button. | A native click on All Logs followed by Tab produced focused AX element “Close All Logs”. |
| LOW: F10 accepts extra modifiers | Line 224 requires `press.modifiers == .shift`. | Native Command-Shift-F10, Control-Shift-F10 and Option-Shift-F10 left focus on All Logs and displayed no menu. The guard also excludes any other extra modifier. |

Plain Shift-F10 injection still did not display a verifiable menu in the
native automation check, matching the first-pass verification gap. The
existing menu router and dispatch call were not changed. Spoken VoiceOver
was not exercised; AX presence, labels, enabled state and keyboard focus
were inspected directly.

## Build and logic checks

- `perl -e 'alarm 900; exec @ARGV' swift test`: **869 tests passed** in three
  suites after the upstream merge.
- The requested foreground Release build succeeded without signing
  overrides. The only warning was the same pre-existing AppIntents
  metadata warning: “Metadata extraction skipped, no AppIntents.framework
  dependency found”. There were no Swift compiler warnings.
- No measured dimension was introduced into a frame, constraint or toolbar
  size. These changes affect visibility, enabled state, focus and keyboard
  event filtering only.

## Controlled launches and AX trees

Release app, macOS 27.0.1, Xcode 27.2, live local-resource Tilt rig on port
10531. Each new instance used `NSWorkspace.openApplication` with
`-ApplePersistenceIgnoreState YES` and per-process `-AppleKeyboardUIMode 2`.
The harness passed the project/layout snapshot in the argument domain and
restored the three corresponding persistent defaults keys after the app
terminated. It did not change the global keyboard preference.

Each launch had one project window at the requested outer dimensions,
checked through `CGWindowListCopyWindowInfo` filtered to its recorded PID.
The inspector was visible, and side panel widths were seeded to 220/220.

| Trial | PID | Observed frame | Tabs | Labelled close buttons | All panes | Result |
| --- | --- | --- | --- | --- | --- | --- |
| Small, one tab | 16251 | 900×600 | 1 | 1 | Absent | Survived 60+ seconds |
| Small, ten tabs | 17575 | 900×600 | 10 | 10 | Enabled | Survived 20+ seconds |
| Large, one tab | 17868 | 1400×900 | 1 | 1 | Absent | Survived 20+ seconds |
| Large, ten tabs | 18079 | 1400×900 | 10 | 10 | Enabled | Survived 20+ seconds |

The ten-tab tree's labelled close buttons were:

```text
AXButton AXDescription=Close All Logs AXEnabled=1
AXButton AXDescription=Close svc-10 AXEnabled=1
AXButton AXDescription=Close svc-11 AXEnabled=1
AXButton AXDescription=Close svc-12 AXEnabled=1
AXButton AXDescription=Close svc-13 AXEnabled=1
AXButton AXDescription=Close svc-14 AXEnabled=1
AXButton AXDescription=Close svc-15 AXEnabled=1
AXButton AXDescription=Close svc-16 AXEnabled=1
AXButton AXDescription=Close svc-17 AXEnabled=1
AXButton AXDescription=Close svc-18 AXEnabled=1
```

The one-tab tree contained only the first of those close buttons. The
viewport remained 394×26 points in all four trees; no toolbar geometry was
written back by the strip. Raw AX trees and launch/build/test logs are in
the uncommitted `.rig/revision-evidence/` directory.

An additional empty-strip check started PID 44006 with one tab, clicked
“Close All Logs”, and observed “No panes open”. Its final AX tree contained
zero close buttons and zero All panes menus; Tab focused the resource
filter. It survived 40+ seconds. An earlier attempt to restore an empty
snapshot retained the starter tab because the existing `TabSet.restore`
guard ignores empty snapshots; that attempt (PID 18351) is not counted as
a zero-tab verification.

After all app trials, this unified-log query returned only the column
heading, with **no matching events**:

```sh
/usr/bin/log show --style compact --start '2026-12-07 18:04:40' \
  --predicate 'process == "Fulcrum" AND (eventMessage CONTAINS[c] "Update Constraints" OR eventMessage CONTAINS[c] "layoutSubtree")'
```

All six recorded app PIDs were confirmed stopped. The owned rig PID 15177
was stopped and `tilt down --file` was run against this worktree's exact
local-resource Tiltfile. The temporary defaults keys were restored by the
harness, the global keyboard preference was never changed, and **`.dd`
was deleted**. No production process, Docker or Ollama was operated on.

## Shift-F10 function-modifier follow-up

The exact-equality guard in `6f03092` rejected real F10 events carrying the
Function modifier. The follow-up uses the pure `TabContextMenuModifiers`
helper in FulcrumKit: Shift is required, Command/Control/Option are rejected,
and Function/Caps Lock/Numeric Pad are ignored. The SwiftUI caller passes
only the four shortcut modifier flags, so incidental platform flags cannot
veto the shortcut. FulcrumKit has no UI-framework imports.

The new regression test checks all 128 subsets of those seven modifiers
against an explicit eight-entry acceptance table. The old equality predicate
failed seven valid combinations; the corrected predicate passes. Full
`swift test` passed **870 tests**. Live Shift-F10 verification for this
follow-up is reserved for the reviewer's machine.

The follow-up Release build succeeded with only the existing AppIntents
metadata warning and no Swift compiler warnings. `.dd` was deleted after
verification. Build and regression logs remain under the uncommitted
`.rig/shift-f10-evidence/`.
