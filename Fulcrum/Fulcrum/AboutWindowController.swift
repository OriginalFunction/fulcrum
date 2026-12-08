import AppKit
import SwiftUI
import FulcrumKit

/// Owns the About window. Mirrors `DashboardWindowController`'s shape —
/// a real `NSWindow` we construct ourselves, not a SwiftUI `Window` scene
/// reached via the undocumented `openWindowWithID:` selector, which this
/// project has already found to return `true` and do nothing (see
/// `MenuBarController.openSettings`'s doc comment on `showSettingsWindow:`
/// for the same failure shape).
@MainActor
final class AboutWindowController: NSObject {
    private var window: NSWindow?

    /// Shows the window, creating it on first use. Subsequent calls focus
    /// the existing one rather than opening a second — same shape as
    /// `DashboardWindowController.show()`.
    func show() {
        NSApp.activate(ignoringOtherApps: true)

        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let created = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = "About Fulcrum"
        created.contentViewController = NSHostingController(rootView: AboutView())
        created.center()
        // Releasing on close would destroy this controller's only reference —
        // same reasoning as `DashboardWindowController`.
        created.isReleasedWhenClosed = false

        window = created
        created.makeKeyAndOrderFront(nil)
    }
}
