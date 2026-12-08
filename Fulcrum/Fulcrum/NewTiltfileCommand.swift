import AppKit
import FulcrumKit

/// The one place a new Tiltfile is scaffolded from Fulcrum: pick an empty
/// directory, write a starter `Tiltfile` into it (`TiltfileTemplate`,
/// FulcrumKit's AppKit-free half of this feature), reveal it in Finder, and
/// hand it to whatever the user's editor is. A scaffold, not an editor — see
/// `TiltfileTemplate`'s own doc comment for why there is no in-app editing
/// to build toward here.
///
/// Mirrors `OpenTiltfileCommand`'s shape: a directory-chooser `NSOpenPanel`
/// in place of its file panel, `TiltfileTemplate.write(to:)` in place of
/// `TiltLauncher.launch`, and exactly one place a failure becomes an alert.
@MainActor
enum NewTiltfileCommand {
    /// Presents a directory-chooser panel. Returns `nil` if the user
    /// cancelled.
    ///
    /// `.runModal()`, not a sheet — matches `OpenTiltfileCommand.presentOpenPanel()`'s
    /// own reasoning: the welcome window's toolbar button should behave the
    /// same regardless of what else might one day call this.
    static func presentDirectoryPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose a directory for the new Tiltfile"

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    /// Writes a starter Tiltfile into `directory`, reveals it in Finder, and
    /// opens it in the user's default editor for the file — or, if a
    /// Tiltfile is already there, says so rather than clobbering it or
    /// failing silently. Returns the written file's path on success, for
    /// the caller to add to Recent; `nil` if nothing was written.
    @discardableResult
    static func run(in directory: URL) -> String? {
        let path: URL
        do {
            path = try TiltfileTemplate.write(to: directory)
        } catch TiltfileTemplate.WriteError.alreadyExists {
            presentAlreadyExistsAlert(existingFile: directory.appending(path: "Tiltfile"))
            return nil
        } catch {
            presentFailureAlert(message: error.localizedDescription)
            return nil
        }

        NSWorkspace.shared.activateFileViewerSelecting([path])
        NSWorkspace.shared.open(path)
        return path.path
    }

    private static func presentAlreadyExistsAlert(existingFile: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Tiltfile Already Exists"
        alert.informativeText = "“\(existingFile.path.abbreviatedPath)” already exists. Choose an empty directory, or use “Open…” to open it directly."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func presentFailureAlert(message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Couldn't Create Tiltfile"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
