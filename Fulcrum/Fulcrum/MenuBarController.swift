import AppKit
import FulcrumKit
import Observation

/// Owns the status item and rebuilds its menu on demand.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem
    /// Opens or focuses `resourceName`'s project window and moves its
    /// selection to that resource (clearing any filter or collapsed group
    /// that would hide it) — the menu's "fast path that opens or focuses a
    /// project window ... without going through the welcome window" the
    /// design spec calls for. Backs both `.failure` rows and, once an
    /// instance's submenu is built, its individual `.resource` rows. Until
    /// Task 16 this opened the shared dashboard and selected within it
    /// (`DashboardModel.focus(resource:onInstanceWithPort:)`); it now opens
    /// that resource's OWN project window directly
    /// (`ProjectWindowRegistry.focusResource(_:in:)`).
    private let focusResourceAction: @MainActor (_ resourceName: String, _ port: Int) -> Void
    /// Opens or focuses `port`'s project window (no specific resource) — the
    /// same fast path as `focusResourceAction`, one level up. Backs an
    /// `.instance` row when it has no groups to show as a submenu. Until
    /// Task 16 this opened the shared dashboard and selected `port`'s
    /// instance within it; it now opens that instance's project window
    /// directly (`ProjectWindowRegistry.showWindow(for:)`).
    private let selectInstanceAction: @MainActor (_ port: Int) -> Void
    /// Presents the Tiltfile open panel and starts it. Backs `.openTiltfile`
    /// — the status menu is the always-available surface for this, since
    /// Fulcrum's own main menu bar only exists while Fulcrum is the active
    /// app. See `OpenTiltfileCommand`, which this and the app menu's ⌘O both
    /// ultimately call.
    private let openTiltfileAction: @MainActor () -> Void
    /// Shows the Dashboard (the welcome window) and brings it to the front.
    /// The same command as Window → Dashboard. The status menu is where it
    /// has to live as well: the main menu bar is not on screen while another
    /// app is active, which is exactly when someone goes looking for the
    /// list of Tiltfiles. Spliced in next to Open Tiltfile rather than as a
    /// `MenuDescriptor.Item` for the same reason About and Check for Updates
    /// are — it does not depend on any `AppModel` state.
    private let showDashboardAction: @MainActor () -> Void
    /// Shows the About window. See `AboutView`/`AboutWindowController` — the
    /// status menu is this command's only home for the same reason
    /// `openTiltfileAction` lives here: the app's own main menu bar only
    /// exists while the dashboard window is open.
    private let aboutAction: @MainActor () -> Void
    /// Opens the download page — deliberately NOT Sparkle. A real in-app
    /// updater is its own plan with its own signing/notarization story;
    /// shipping a manual "go look at the download page" link is honest about
    /// where the app actually is, which a half-built auto-updater would not
    /// be. This is the interim, until that plan exists.
    private let checkForUpdatesAction: @MainActor () -> Void

    init(
        model: AppModel,
        focusResourceAction: @escaping @MainActor (_ resourceName: String, _ port: Int) -> Void,
        selectInstanceAction: @escaping @MainActor (_ port: Int) -> Void,
        openTiltfileAction: @escaping @MainActor () -> Void,
        showDashboardAction: @escaping @MainActor () -> Void,
        aboutAction: @escaping @MainActor () -> Void,
        checkForUpdatesAction: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.focusResourceAction = focusResourceAction
        self.selectInstanceAction = selectInstanceAction
        self.openTiltfileAction = openTiltfileAction
        self.showDashboardAction = showDashboardAction
        self.aboutAction = aboutAction
        self.checkForUpdatesAction = checkForUpdatesAction
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        observeIcon()
    }

    /// Re-render the icon whenever anything it derives from changes.
    ///
    /// `withObservationTracking`'s `onChange` fires at most once per registration,
    /// so continuous observation requires re-arming inside the handler itself —
    /// this is the standard Observation framework pattern, not accidental
    /// recursion. The re-arm is dispatched via `Task { @MainActor in ... }`
    /// rather than called synchronously, so there is no growing call stack: each
    /// firing is a fresh, independent hop onto the main actor's queue.
    ///
    /// The `[weak self]` capture only needs to cover the outer `onChange`
    /// closure. `self` read inside the nested `Task` closure resolves through
    /// that same weak capture rather than establishing a second, strong one —
    /// verified empirically (see task-14-report.md) by mutating an `@Observable`
    /// model through several re-arm cycles and confirming `deinit` runs
    /// immediately once the last strong reference is dropped, with no further
    /// re-registration occurring afterward.
    private func observeIcon() {
        withObservationTracking {
            if let button = statusItem.button {
                IconRenderer.apply(model.iconState, to: button)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeIcon() }
        }
    }

    // Rebuilt at open time from a snapshot — NSMenu cannot restructure while visible.
    //
    // "Check for Updates…" and "About Fulcrum" are spliced in here, directly
    // ahead of Quit, rather than living in `MenuDescriptor.Item` — unlike
    // every other row in this menu, neither depends on any `AppModel` state
    // (no health, no connection, no tilt-installed check), so there is no
    // decision here for `MenuDescriptor` to own and test; it is pure static
    // rendering, which belongs entirely in this app-target file.
    private var menuFont: NSFont {
        .menuFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize * model.settings.interfaceTextSize.scale)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.font = menuFont
        menu.removeAllItems()
        for item in MenuDescriptor.build(from: model) {
            // Immediately above Open Tiltfile, so the two ways into a
            // project — the list, and picking a Tiltfile — sit together.
            if case .openTiltfile = item {
                menu.addItem(dashboardItem())
            }
            if case .quit = item {
                menu.addItem(.separator())
                menu.addItem(checkForUpdatesItem())
                menu.addItem(aboutItem())
            }
            menu.addItem(makeItem(item))
        }
    }

    /// `instancePort` is threaded through recursive calls so a `.resource`
    /// leaf — which carries no port of its own, see `MenuDescriptor.Item` —
    /// can still route its click to the right instance. Only ever nil at the
    /// top level, where `.resource`/`.group` never appear: `MenuDescriptor.build`
    /// emits them solely inside an `.instance`'s `groups`, and this function
    /// always supplies the enclosing instance's port when it recurses into them.
    private func makeItem(_ item: MenuDescriptor.Item, instancePort: Int? = nil) -> NSMenuItem {
        switch item {
        case .separator:
            return .separator()

        case let .status(text):
            let entry = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            entry.isEnabled = false
            return entry

        case let .failure(instanceName, port, resourceName):
            let entry = NSMenuItem(title: resourceName,
                                   action: #selector(focusResource(_:)),
                                   keyEquivalent: "").targeting(self)
            entry.toolTip = instanceName
            entry.image = dot(for: .error)
            entry.representedObject = MenuFocusTarget(resourceName: resourceName, port: port)
            return entry

        case let .instance(name, port, summary, health, groups):
            let entry = NSMenuItem(title: name,
                                   action: #selector(selectInstance(_:)),
                                   keyEquivalent: "").targeting(self)
            entry.image = dot(for: health)
            entry.toolTip = summary
            entry.representedObject = port
            // A connecting (or perpetually failing) instance has no resources
            // yet; an empty submenu would be a dead end the user can open
            // onto nothing, so it renders as a plain row instead.
            if !groups.isEmpty {
                let submenu = NSMenu()
                submenu.font = menuFont
                for group in groups {
                    submenu.addItem(makeItem(MenuDescriptor.groupItem(for: group), instancePort: port))
                }
                entry.submenu = submenu
            }
            return entry

        case let .group(name, summary, resources):
            let entry = NSMenuItem(title: name ?? "Ungrouped", action: nil, keyEquivalent: "")
            entry.toolTip = groupSummaryText(summary)
            let submenu = NSMenu()
            submenu.font = menuFont
            for resourceItem in MenuDescriptor.resourceItems(for: resources) {
                submenu.addItem(makeItem(resourceItem, instancePort: instancePort))
            }
            entry.submenu = submenu
            return entry

        case let .resource(name, health):
            let entry = NSMenuItem(title: name,
                                   action: #selector(focusResource(_:)),
                                   keyEquivalent: "").targeting(self)
            entry.image = dot(for: health)
            // Defensive only: `makeItem` never reaches this case without an
            // `instancePort` in practice, since `.resource` items only ever
            // come from `resourceItems(for:)` called above with one supplied.
            // Without a port to route to, disable rather than click to nowhere.
            if let instancePort {
                entry.representedObject = MenuFocusTarget(resourceName: name, port: instancePort)
            } else {
                entry.target = nil
                entry.action = nil
            }
            return entry

        case let .openTiltfile(disabledReason):
            // `action: nil` is what actually disables this:
            // `NSMenu.autoenablesItems` recomputes enablement at display time
            // and would re-enable it if only `isEnabled` were set.
            let entry = NSMenuItem(title: "Open Tiltfile…",
                                   action: disabledReason == nil ? #selector(openTiltfile) : nil,
                                   keyEquivalent: "").targeting(self)
            entry.toolTip = disabledReason
            return entry

        case .settings:
            return NSMenuItem(title: "Settings…",
                              action: #selector(openSettings),
                              keyEquivalent: ",").targeting(self)

        case .quit:
            return NSMenuItem(title: "Quit Fulcrum",
                              action: #selector(NSApplication.terminate(_:)),
                              keyEquivalent: "q")
        }
    }

    /// A group row's tooltip, tilt's own header shape (`×2 ⚙2 ⊘1 ✓45/49`) —
    /// error, pending, and disabled counts only when non-zero, rendered from
    /// the same `ResourceSummary` the dashboard's `GroupCounts` view draws, so
    /// the two cannot describe one rollup with two different vocabularies. A
    /// previous review found surfaces diverging over exactly this kind of
    /// per-surface count — see
    /// `theStatusStripAndTheGroupHeadersNeverReportDifferentCounts`.
    ///
    /// The `⊘` term is reachable, and this is where the menu differs from the
    /// dashboard on purpose: `MenuDescriptor` hands this every resource the
    /// instance has, disabled included, whereas the dashboard shows disabled
    /// rows only with *Show disabled* on. `⊘N` is precisely the difference
    /// between the two totals. See `MenuDescriptor.instanceGroups(for:)` for
    /// why the menu reports true totals rather than tracking a per-window
    /// filter it has no way to display — and note that the term shipped dead
    /// once, under a comment much like this one that claimed otherwise;
    /// `theMenusCountsMatchTheDashboardShowingEverything` is what now fails if
    /// it goes dead again.
    private func groupSummaryText(_ summary: ResourceSummary) -> String {
        var parts: [String] = []
        if summary.error > 0 { parts.append("×\(summary.error)") }
        if summary.pending > 0 { parts.append("⚙\(summary.pending)") }
        if summary.disabled > 0 { parts.append("⊘\(summary.disabled)") }
        parts.append("✓\(summary.healthy)/\(summary.total)")
        return parts.joined(separator: " ")
    }

    private func dot(for health: ResourceHealth?) -> NSImage? {
        guard let health else {
            // Not yet assessed — no resources have ever been listed for this
            // instance. Must render distinctly from every real health value,
            // not silently collapse into `.ok`'s green dot.
            return tinted("questionmark.circle", Theme.nsUnknown)
        }
        let symbol = switch health {
        case .error: "exclamationmark.triangle.fill"
        case .building: "circle.lefthalf.filled"
        case .pending: "circle.dashed"
        case .disabled: "circle"
        case .ok: "circle.fill"
        }
        return tinted(symbol, Theme.nsColor(for: health))
    }

    /// An SF Symbol in one of the app's status colours.
    ///
    /// `isTemplate = false` is the whole trick. `NSImage(systemSymbolName:)`
    /// hands back a template image, and AppKit renders those monochrome —
    /// which is mandatory for the status *item*'s own icon in the menu bar, but
    /// not for images inside menu *items*, where colour is allowed and carries
    /// the health at a glance. Leaving it templated is why these rendered as
    /// flat black circles.
    private func tinted(_ symbolName: String, _ color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(paletteColors: [color])
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        return image
    }

    private func aboutItem() -> NSMenuItem {
        NSMenuItem(title: "About Fulcrum", action: #selector(showAbout), keyEquivalent: "").targeting(self)
    }

    private func checkForUpdatesItem() -> NSMenuItem {
        NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").targeting(self)
    }

    /// No key equivalent here. ⇧⌘1 belongs to the Window menu item, which is
    /// the binding that fires while the status menu is closed. Putting the
    /// same equivalent on this item as well would make AppKit treat the two
    /// as rivals for one shortcut.
    private func dashboardItem() -> NSMenuItem {
        NSMenuItem(title: "Dashboard", action: #selector(showDashboard), keyEquivalent: "").targeting(self)
    }

    @objc private func openTiltfile() {
        openTiltfileAction()
    }

    @objc private func showDashboard() {
        showDashboardAction()
    }

    @objc private func showAbout() {
        aboutAction()
    }

    @objc private func checkForUpdates() {
        checkForUpdatesAction()
    }

    @objc private func focusResource(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? MenuFocusTarget else { return }
        focusResourceAction(target.resourceName, target.port)
    }

    @objc private func selectInstance(_ sender: NSMenuItem) {
        guard let port = sender.representedObject as? Int else { return }
        selectInstanceAction(port)
    }

    /// See `SettingsWindowOpener`, which this and the welcome window's
    /// Settings button both call, for why this cannot be `NSApp.sendAction(Selector(("showSettingsWindow:")), …)` —
    /// that returns `true` and silently opens nothing, reproduced with
    /// `LSUIElement` false and after forcing `.regular` activation policy.
    /// Do not "simplify" this back to `sendAction`.
    @objc private func openSettings() {
        SettingsWindowOpener.open()
    }
}

private extension NSMenuItem {
    func targeting(_ target: AnyObject) -> NSMenuItem {
        self.target = target
        return self
    }
}

/// Carried on a `.failure`/`.resource` `NSMenuItem`'s `representedObject` so
/// `focusResource(_:)` has both the resource name and the instance it
/// belongs to without re-parsing either out of a display string.
private struct MenuFocusTarget {
    let resourceName: String
    let port: Int
}
