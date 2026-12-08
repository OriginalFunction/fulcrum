import AppKit
import SwiftUI
import FulcrumKit

/// Owns the persistent Dashboard window. AppDelegate shows it at launch when
/// no project was restored, when the last project closes, or on command.
/// Opening a project leaves it open. Appearance follows the shared settings.
@MainActor
final class WelcomeWindowController: NSObject {
    private let model: WelcomeModel
    private let settings: SettingsStore
    private let tiltLauncher: TiltLauncher
    private let onOpenProject: (_ tiltfilePath: String, _ displayName: String) -> Void
    private let focusResourceAction: (_ resourceName: String, _ port: Int) -> Void
    private var window: NSWindow?

    init(
        model: WelcomeModel,
        settings: SettingsStore,
        tiltLauncher: TiltLauncher,
        onOpenProject: @escaping (_ tiltfilePath: String, _ displayName: String) -> Void,
        focusResourceAction: @escaping (_ resourceName: String, _ port: Int) -> Void
    ) {
        self.model = model
        self.settings = settings
        self.tiltLauncher = tiltLauncher
        self.onOpenProject = onOpenProject
        self.focusResourceAction = focusResourceAction
        super.init()
    }

    /// Shows the window, creating it on first use. Subsequent calls focus
    /// the existing one rather than opening a second — see this controller's
    /// own doc comment.
    func show() {
        NSApp.activate(ignoringOtherApps: true)

        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let root = WelcomeWindow(
            model: model, settings: settings, tiltLauncher: tiltLauncher, onOpenProject: onOpenProject,
            onFocusResource: focusResourceAction
        )

        let created = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.title = "Dashboard"
        created.toolbarStyle = .unifiedCompact
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        created.contentViewController = hosting
        created.contentMinSize = NSSize(width: 480, height: 360)
        // Assigning contentViewController discards the init's contentRect —
        // see `DashboardWindowController.show()` for why the size is set
        // again, after, rather than trusted to survive that assignment.
        created.setContentSize(NSSize(width: 780, height: 560))
        created.center()
        created.setFrameAutosaveName("WelcomeWindow")
        // Releasing on close would destroy this controller's only reference
        // and lose the saved frame — same reasoning as every other window
        // controller in this app.
        created.isReleasedWhenClosed = false
        created.tabbingMode = .disallowed
        created.delegate = self

        window = created
        created.makeKeyAndOrderFront(nil)
        observeAppearance()
    }

    /// Keeps the window's chrome in step with the appearance setting.
    /// Re-arms itself because `withObservationTracking` fires once per
    /// registration — see `DashboardWindowController.observeAppearance()`,
    /// the pattern this copies exactly.
    private func observeAppearance() {
        withObservationTracking {
            let appearance = settings.appearance.nsAppearance
            window?.appearance = appearance
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAppearance() }
        }
    }
}

extension WelcomeWindowController: NSWindowDelegate {}
