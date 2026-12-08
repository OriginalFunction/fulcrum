import AppKit

/// The one place Fulcrum opens its Settings window.
///
/// `NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)` looks
/// like the standard way to open a SwiftUI `Settings` scene, and it even returns
/// `true` — some responder in the chain claims the selector — but in this app no
/// window ever appears. This was reproduced directly (not just suspected): same
/// null result with `LSUIElement` false, with activate-then-send and send-then-activate,
/// with the send deferred a run-loop turn, and after forcing `.regular` activation
/// policy — becoming a regular application (Task 8) does not fix it either. Do not
/// "simplify" this back to `sendAction` — it silently no-ops.
///
/// The menu item SwiftUI actually installs for a `Settings` scene carries the
/// action `menuAction:`, not `showSettingsWindow:`, so the reliable way to trigger
/// it is to find that item in the app menu and invoke it directly.
///
/// Matching by action is tried first because it is the only locale- and
/// version-independent signal: pre-Sonoma macOS titles this item "Preferences…",
/// and a localized build translates it. The title match is a fallback for the
/// case where SwiftUI changes the selector out from under us. If both miss, this
/// does nothing rather than crashing — a dead menu item beats a dead app.
///
/// Shared by `MenuBarController` (the status menu's "Settings…") and
/// `WelcomeWindow` (the welcome window's Settings button) — both call this rather
/// than each carrying its own copy of the workaround, so there is exactly one
/// place this trap can be reintroduced and exactly one place it needs fixing if
/// a future macOS changes the underlying selector again.
@MainActor
enum SettingsWindowOpener {
    static func open() {
        NSApp.activate(ignoringOtherApps: true)
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }

        let settingsAction = Selector(("menuAction:"))
        let index = appMenu.items.firstIndex { $0.action == settingsAction }
            ?? appMenu.items.firstIndex { item in
                item.title.hasPrefix("Settings") || item.title.hasPrefix("Preferences")
            }

        guard let index else { return }
        appMenu.performActionForItem(at: index)
    }
}
