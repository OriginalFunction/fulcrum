import SwiftUI
import AppKit
import FulcrumKit

@main
struct FulcrumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            SettingsView(settings: delegate.settings,
                         notificationPresenter: delegate.notificationPresenter,
                         notifications: delegate.notifications)
        }
        // The only `Scene` in this app is `Settings` — there is no
        // `WindowGroup`, so this is the sole place SwiftUI's own command
        // machinery has to attach the app's standard File menu to. Replacing
        // `.newItem` (File > New, normally Cmd+N) rather than adding a fresh
        // `CommandMenu` is what makes a File menu with real content exist at
        // all; an empty `CommandGroup` addition to an unused menu would not
        // surface one. This is a real SwiftUI `Button` action, wired by
        // SwiftUI itself — not `NSApp.sendAction`, which has silently
        // no-op'd on this project before (see `MenuBarController.openSettings`).
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Tiltfile…") {
                    delegate.openTiltfilePanelAndLaunch()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button("Bigger Text") { delegate.settings.logTextSize = delegate.settings.logTextSize.larger }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(delegate.settings.logTextSize == .extraLarge)
                // An unshifted equals key is the conventional zoom-in alias.
                Button("Bigger Text") { delegate.settings.logTextSize = delegate.settings.logTextSize.larger }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(delegate.settings.logTextSize == .extraLarge)
                    .hidden()
                Button("Smaller Text") { delegate.settings.logTextSize = delegate.settings.logTextSize.smaller }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(delegate.settings.logTextSize == .small)
                Button("Actual Size") { delegate.settings.logTextSize = .small }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(delegate.settings.logTextSize == .small)
            }
            // The Window menu already exists (Minimize, Zoom, and the open
            // project windows). Nothing else in it reopens the Dashboard,
            // so while any project window is open there was no way back to
            // the list. ⇧⌘1 shows it and brings it forward; a second press
            // focuses the same window rather than opening another, because
            // `WelcomeWindowController.show()` is open-or-focus.
            // `before: .windowArrangement` does not land above Minimize:
            // SwiftUI still emits Minimize, Zoom, and Bring All to Front
            // first, and this item follows that group, immediately above
            // the window list. The same command lives in the status menu
            // — the main menu bar is gone while Fulcrum is not the active
            // app.
            CommandGroup(before: .windowArrangement) {
                Button("Dashboard") {
                    delegate.showDashboard()
                }
                .keyboardShortcut("1", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = SettingsStore()
    private lazy var model = AppModel(settings: settings)
    let recents = RecentsStore(storage: RecentsStore.defaultStorage())
    /// The stable, per-Tiltfile project list `ProjectWindowRegistry` keys
    /// windows on — see `ProjectStore`'s own doc comment for why this is a
    /// level above `AppModel.stores`. Synced from `model.stores` in
    /// `reconcile(with:)`, right after `model.sync(with:)` itself.
    private let projectStore = ProjectStore()
    /// One `NSWindow` per open project. Created lazily so `settings` (read
    /// at construction, for `logScrollback`) has already been assigned.
    /// `onLastWindowClosed` is wired below, after `welcomeWindow` exists, in
    /// `applicationDidFinishLaunching` — see that wiring for why it isn't
    /// done here in the initializer instead.
    private(set) lazy var projectWindows = ProjectWindowRegistry(
        store: projectStore,
        settings: settings,
        actionCoordinator: actionCoordinator,
        instanceActionCoordinator: instanceActionCoordinator,
        tiltLauncher: tiltLauncher
    )
    /// The Dashboard — today's welcome window. Shown at launch when no
    /// project window was saved (`DashboardVisibility.atLaunch`), again when
    /// the last project window closes, and whenever the user asks (Window →
    /// Dashboard, or the status menu). Opening a project does not close it.
    /// Reads `recents`/`projectStore`/`model.aliases` through `WelcomeModel`
    /// rather than duplicating any of their state. `onOpenProject` is
    /// `openProjectWindow(tiltfilePath:displayName:)`, below — the same
    /// remember-then-show path `restoreProjectWindows()` uses, so a row
    /// click and a restored window open identically.
    private(set) lazy var welcomeWindow = WelcomeWindowController(
        model: WelcomeModel(recents: recents, projectStore: projectStore, appModel: model),
        settings: settings,
        tiltLauncher: tiltLauncher,
        onOpenProject: { [weak self] tiltfilePath, displayName in
            self?.openProjectWindow(tiltfilePath: tiltfilePath, displayName: displayName)
        },
        focusResourceAction: { [weak self] resourceName, port in
            self?.focusResource(named: resourceName, onInstanceWithPort: port)
        }
    )
    /// Located once and shared by both coordinators below — `TiltBinary.locate()`
    /// walks `PATH` and a handful of fallback locations, and there is no reason
    /// to repeat that work (or log "tilt binary not found" twice) for two
    /// coordinators that both need the same answer.
    private lazy var tiltActions = makeTiltActions()
    /// Row actions (trigger, enable/disable) go through this. `TiltActions`
    /// is nil when `TiltBinary.locate()` finds no tilt install — the
    /// coordinator turns that into every action control disabling itself
    /// rather than the app crashing or silently no-oping on click.
    private(set) lazy var actionCoordinator = ResourceActionCoordinator(actions: tiltActions)
    /// Instance-level actions (reload Tiltfile, enable/disable all, Tilt
    /// Down) for each project window's inspector (`InspectorView`'s
    /// `ProjectInspector`).
    private(set) lazy var instanceActionCoordinator = InstanceActionCoordinator(actions: tiltActions)
    /// Starts a new `tilt up`. One instance shared by the status menu's Open
    /// Tiltfile command, the app menu's ⌘O, and the welcome window's "Start"
    /// on a Recent row — there is exactly one launch path, not one per call
    /// site.
    private let tiltLauncher = TiltLauncher()
    /// The `UserNotifications` half of the notification feature — see
    /// `NotificationPresenter`. Held here for the app's whole lifetime
    /// because it owns the `UNUserNotificationCenter` delegate, which that
    /// class holds strongly and the center itself holds only weakly.
    private(set) lazy var notificationPresenter = NotificationPresenter()
    /// Decides what actually gets delivered, when the permission prompt is
    /// allowed to appear, and where a click lands. Fed from
    /// `InstanceSupervisor.onResourcesUpdated` in `reconcile(with:)` — the
    /// app's existing observation path, not a second polling loop.
    private(set) lazy var notifications = NotificationCoordinator(
        settings: settings,
        delivering: notificationPresenter,
        isViewingInstance: { [weak self] port in self?.isViewingInstance(port) ?? false },
        focusResource: { [weak self] resourceName, port in
            self?.focusResource(named: resourceName, onInstanceWithPort: port)
        }
    )
    /// The About window — see `AboutView`/`AboutWindowController`. Created
    /// lazily on first "About Fulcrum" click, same as every other window
    /// this delegate owns.
    private lazy var aboutWindow = AboutWindowController()
    private var menuBar: MenuBarController?
    private var discovery: Discovery?
    private var supervisors: [TiltInstance.InstanceID: InstanceSupervisor] = [:]
    private var discoveryTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Installs the notification-click delegate and READS the current
        // permission. It does not request one — see `NotificationPresenter.start()`
        // and `NotificationCoordinator`'s doc comment on why a prompt at
        // launch is the one thing this feature must never do.
        notificationPresenter.start()
        notificationPresenter.onActivation = { [weak self] target in
            self?.notifications.handleActivation(target)
        }

        // Forces `tiltActions` (lazy) to resolve now, off the one search it
        // already performs — see its own doc comment — rather than this
        // running a second, independent `TiltBinary.locate()`. Feeds the
        // status menu's "tilt not installed" vs "installed, nothing
        // running" distinction; see `AppModel.tiltInstalled`.
        model.tiltInstalled = tiltActions != nil

        menuBar = MenuBarController(
            model: model,
            focusResourceAction: { [weak self] resourceName, port in
                self?.focusResource(named: resourceName, onInstanceWithPort: port)
            },
            selectInstanceAction: { [weak self] port in
                guard let self, let project = self.project(forPort: port) else { return }
                self.projectWindows.showWindow(for: project)
            },
            openTiltfileAction: { [weak self] in
                self?.openTiltfilePanelAndLaunch()
            },
            showDashboardAction: { [weak self] in
                self?.showDashboard()
            },
            aboutAction: { [weak self] in
                self?.aboutWindow.show()
            },
            checkForUpdatesAction: {
                // Deliberately NOT Sparkle — see `MenuBarController`'s doc
                // comment on the "Check for Updates…" item for why.
                NSWorkspace.shared.open(AboutView.downloadPageURL)
            }
        )
        // The welcome window returns once the last open project window
        // closes — see `ProjectWindowRegistry.onLastWindowClosed`'s doc
        // comment. Wired here, rather than where `projectWindows` is
        // constructed, because the closure captures `self` weakly and only
        // needs to exist by the time a window can actually close.
        projectWindows.onLastWindowClosed = { [weak self] in
            self?.showDashboard()
        }
        startDiscovery()
        restoreProjectWindows()
    }

    /// Reopens whatever project windows were open at last quit — and only
    /// those; a project merely running-but-never-opened must not gain a
    /// window just because it happens to be live (three instances up would
    /// otherwise throw three windows at the user on every launch). Each
    /// reopens in whatever state its project is actually in now: still
    /// running, restarted, or gone — `ProjectModel`/`ProjectWindowController`
    /// all tolerate a detached project already.
    ///
    /// Runs independently of `startDiscovery()` above rather than waiting on
    /// it: `ProjectWindowController` follows a project's log stream itself,
    /// reactively, once `projectStore` resolves an attachment for it
    /// (`observeAttachment()`), so restore does not need discovery to have
    /// produced anything yet.
    ///
    /// When restore finds nothing recorded (first launch, or every project
    /// window was closed before the last quit), the Dashboard is shown
    /// instead — never both, and never neither: a launch either lands the
    /// user back where they left off, or gives them the list to choose from.
    /// Which of those two is `DashboardVisibility.atLaunch`, so the rule
    /// lives where a test can reach it.
    private func restoreProjectWindows() {
        let recordedPaths = OpenProjectsRecord.load(from: .standard)
        switch DashboardVisibility.atLaunch(recordedOpenPaths: recordedPaths) {
        case .show:
            showDashboard()
        case .leaveClosed:
            for path in recordedPaths {
                let displayName = recents.projects.first(where: { $0.tiltfilePath == path })?.displayName
                    ?? ProjectIdentity.displayName(forTiltfilePath: path)
                    ?? path
                openProjectWindow(tiltfilePath: path, displayName: displayName)
            }
        }
    }

    /// Shows the Dashboard and brings it to the front, creating it the first
    /// time. The Window menu, the status menu, launch (when nothing was
    /// restored), and the last project window closing all come through here,
    /// so "show the list" has one implementation. Already-open is
    /// `WelcomeWindowController.show()`'s own job: it orders the existing
    /// window front rather than making a second one.
    func showDashboard() {
        welcomeWindow.show()
    }

    /// Opens (or focuses) `tiltfilePath`'s project window, creating a
    /// `Project` for it first if `projectStore` doesn't already have one.
    ///
    /// The one place a Tiltfile path becomes an open project window —
    /// `restoreProjectWindows()`'s loop above and a welcome-window row click
    /// (`welcomeWindow`'s `onOpenProject`) both call this rather than each
    /// re-deriving "remember, look up, show" on its own, so restore and a
    /// manual open behave identically.
    ///
    /// Does not close the Dashboard. It used to, on the theory that the
    /// welcome window was only a launcher and should get out of the way.
    /// It is now a window the developer keeps around, like Activity Monitor:
    /// choosing a project opens or focuses that project and leaves the
    /// Dashboard where it was, including still closed when this call is
    /// restore and launch deliberately did not show it.
    ///
    /// `projectStore.remember(tiltfilePath:displayName:)` is a no-op if the
    /// path is already known (e.g. a fast-starting instance's `sync` beat
    /// this call), so it never overwrites a live, freshly-resolved name with
    /// a possibly-stale one — see that method's own doc comment.
    private func openProjectWindow(tiltfilePath: String, displayName: String) {
        projectStore.remember(tiltfilePath: tiltfilePath, displayName: displayName)
        guard let project = projectStore.projects.first(where: { $0.id == tiltfilePath }) else { return }
        projectWindows.showWindow(for: project)
    }

    /// The app's one and only "take me to this resource" route: open (or
    /// focus) that resource's own project window with its selection moved to
    /// it — see `ProjectWindowRegistry.focusResource(_:in:)` for the
    /// filter-clearing/group-expanding/reveal-if-disabled work that entails.
    /// Both the status menu's failure rows and a clicked notification come
    /// through here, rather than each assembling its own version — a second
    /// selection concept has already caused a real bug on this project.
    ///
    /// Until Task 16 this selected within the single shared dashboard and
    /// brought IT forward (`DashboardModel.focus(resource:onInstanceWithPort:)`
    /// plus `DashboardWindowController.show()`); there is no longer one
    /// window every resource shares, so this opens the resource's OWN
    /// project window instead.
    private func focusResource(named resourceName: String, onInstanceWithPort port: Int) {
        guard let project = project(forPort: port) else { return }
        projectWindows.focusResource(resourceName, in: project)
    }

    /// The project attached to `port`, if any — the app's one "given a
    /// running instance's port, which project does that mean" lookup. Both
    /// `focusResource(named:onInstanceWithPort:)` and
    /// `isViewingInstance(_:)` need this; keeping it in one place is what
    /// stops the two from ever disagreeing about which project a port names.
    /// `nil` when the store's Tiltfile path hasn't resolved yet
    /// (`projectStore.sync(with:)` skips it — see that method's own doc
    /// comment) or, in principle, if `projectStore` and `model.stores` were
    /// ever a reconcile tick apart — neither caller has anything useful to
    /// do in that case beyond declining silently, the same tolerance
    /// `ProjectWindowController.refreshLogStream()` already has for a
    /// momentarily stale store.
    private func project(forPort port: Int) -> Project? {
        guard let path = model.stores.first(where: { $0.instance.webPort == port })?.tiltfilePath else { return nil }
        return projectStore.projects.first(where: { $0.id == path })
    }

    /// Whether the user is, right now, looking at the project running on
    /// `port` — its project window frontmost in an active app.
    /// `NotificationCoordinator` suppresses notifications for it; see its
    /// doc comment for why the bar is this high and not merely "a window is
    /// open somewhere". Until Task 16 this asked the single shared
    /// dashboard (`DashboardWindowController.isFrontmost` plus
    /// `dashboard.selectedInstance`); the per-project replacement is
    /// `ProjectWindowRegistry.isFrontmost(_:)`, asked about whichever
    /// project (if any) is actually attached to `port` right now.
    private func isViewingInstance(_ port: Int) -> Bool {
        guard let project = project(forPort: port) else { return false }
        return projectWindows.isFrontmost(project.id)
    }

    /// Re-reads the notification permission whenever Fulcrum comes forward.
    /// macOS never tells an app that its permission changed, so without this
    /// the Settings pane could keep showing a denial notice the user has just
    /// resolved (or, worse, stay silent about one they just created).
    func applicationDidBecomeActive(_ notification: Notification) {
        notificationPresenter.refreshAuthorization()
    }

    /// Presents the Tiltfile-open panel and, if the user chose one, starts
    /// it — the one entry point both the status menu's "Open Tiltfile…" and
    /// the app menu's ⌘O call, so there is exactly one launch path rather
    /// than each wiring up its own. See `OpenTiltfileCommand`.
    func openTiltfilePanelAndLaunch() {
        guard let url = OpenTiltfileCommand.presentOpenPanel() else { return }
        Task { await OpenTiltfileCommand.launch(tiltfilePath: url.path, using: tiltLauncher) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Freeze restore state before accepting Quit: AppKit's subsequent
        // windowWillClose callbacks are termination cleanup, not user closes.
        projectWindows.beginTermination()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        discoveryTask?.cancel()
        supervisors.values.forEach { $0.stop() }
        // Quitting need not close every window, so save layouts and stop
        // streams for any still open. The restore set was already frozen
        // in applicationShouldTerminate, before any termination closes.
        projectWindows.prepareForTermination()
    }

    /// Locates `tilt` and builds the real, process-shelling `TiltActions`, or
    /// returns nil when no install was found. Logged rather than surfaced as
    /// a UI error at launch — the inspector's row controls are where a user
    /// actually notices and needs to act on this, via
    /// `ResourceActionCoordinator.isAvailable`.
    private func makeTiltActions() -> TiltActions? {
        guard let binary = TiltBinary.locate() else {
            NSLog("Fulcrum: tilt binary not found — resource actions are disabled")
            return nil
        }
        return TiltActions(runner: ProcessCommandRunner(), binary: binary)
    }

    private func startDiscovery() {
        guard let watcher = DispatchSourceConfigWatcher() else {
            NSLog("Fulcrum: cannot watch ~/.tilt-dev — is tilt installed?")
            return
        }
        let discovery = Discovery(watcher: watcher, probe: HTTPLivenessProbe())
        self.discovery = discovery

        // `[weak self]`, with `self` re-derived inside the loop, matching
        // `Discovery.start()` and `InstanceSupervisor.start()`. This task
        // spends nearly all its life suspended on `discovery.stream`, and a
        // strong capture would hold `AppDelegate` alive across every one of
        // those suspensions. Harmless today only because `AppDelegate` is
        // immortal — which is exactly the reasoning that let a retain cycle of
        // this shape ship on this project once already, so the shape does not
        // get to stay just because this instance happens to survive.
        discoveryTask = Task { @MainActor [weak self] in
            await discovery.start()
            let initial = await discovery.instances()
            self?.reconcile(with: initial)
            for await instances in discovery.stream {
                // Re-derived per iteration, not bound once above the loop: a
                // single `guard let self` outside would hold a strong
                // reference for the whole loop and be no better than the
                // strong capture it replaced.
                guard let self else { return }
                self.reconcile(with: instances)
            }
        }
    }

    /// Keeps one supervisor alive per store, started and stopped with it.
    private func reconcile(with instances: [TiltInstance]) {
        // Anything we ever see gets remembered, including projects started from a
        // terminal, so the sidebar's Recent section fills itself.
        instances.forEach(recents.remember)

        model.sync(with: instances)
        // Keeps the per-project list (and, through it, every open
        // `ProjectWindowController`'s `observeAttachment()`) in step with
        // the same reconcile tick `model.sync(with:)` just ran — see
        // `ProjectStore.sync`'s own doc comment for the "stale store for one
        // poll cycle" race this self-heals on the NEXT such call. Each open
        // `ProjectWindowController` reacts to this on its own, reactively,
        // via `observeAttachment()` — unlike the single shared dashboard
        // this replaced, nothing here needs to re-point a log stream by
        // hand: there is no longer one `dashboard.logPane` for this method
        // to keep in step, only N project windows each already watching
        // their own attachment.
        projectStore.sync(with: model.stores)

        let liveIDs = Set(instances.map(\.id))
        for (id, supervisor) in supervisors where !liveIDs.contains(id) {
            supervisor.stop()
            supervisors.removeValue(forKey: id)
        }
        for store in model.stores where supervisors[store.instance.id] == nil {
            let port = store.instance.webPort
            // Mirrors a resolved project name into Recent so a stopped
            // project keeps showing it — there is no live apiserver left to
            // re-ask once the instance is gone.
            let supervisor = InstanceSupervisor(
                store: store,
                // Every applied list and every watch event, straight into the
                // notification decision. The alias-aware display name is used
                // so the banner calls the project what the user calls it.
                onResourcesUpdated: { [weak self] updated in
                    guard let self else { return }
                    notifications.observe(
                        resources: updated.resources,
                        forPort: updated.instance.webPort,
                        instanceName: updated.displayName(aliases: model.aliases)
                    )
                },
                onResolved: { [weak self] path, name in
                    guard let self else { return }
                    recents.updateResolvedName(name, tiltfilePath: path, forPort: port)
                    // `reconcile(with:)`'s own `projectStore.sync(with:)` call
                    // runs once per discovery tick, at a moment when a freshly
                    // discovered instance's `InstanceStore.tiltfilePath` has
                    // not resolved yet (that happens asynchronously, on this
                    // supervisor's own polling loop, well after `reconcile`
                    // returns) — and discovery does not tick again just
                    // because a resolution happened. Without this, an already
                    // stable, long-running instance's project would never get
                    // attached at all: `sync` skips any store whose path is
                    // still nil, and nothing would ever call it again for
                    // this store. `store.setResolvedTiltfile(...)` (which
                    // sets the path this reads) already ran before this
                    // callback fires — see `InstanceSupervisor.runOnce()`.
                    projectStore.sync(with: model.stores)
                }
            )
            supervisors[store.instance.id] = supervisor
            supervisor.start()
        }
    }
}
