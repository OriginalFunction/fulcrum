import AppKit
import SwiftUI
import FulcrumKit

/// Every open project window, keyed by `Project.ID` (the Tiltfile path).
///
/// `showWindow(for:)` is open-or-focus: a project already open is brought
/// forward rather than given a second window. The actual open/closed
/// bookkeeping lives in `ProjectWindowPresence` (`FulcrumKit`, unit tested
/// there — this type has no AppKit-free twin of its own to test, because
/// there is nothing left to test once that bookkeeping is factored out;
/// what remains here is real window construction, which only a launch can
/// verify). `controllers` and `presence` are mutated together, in the same
/// two methods below, so the two can never disagree about which ids are
/// open.
@MainActor
final class ProjectWindowRegistry {
    private let store: ProjectStore
    private let settings: SettingsStore
    /// `InspectorView`'s action dependencies (Task 15) — the SAME instances
    /// `AppDelegate` shared with the shared dashboard's own
    /// `ResourceTableView`/`InstanceToolbarView` (both deleted in Task 16
    /// along with the rest of that dashboard), threaded through every
    /// `ProjectWindowController` this registry creates rather than each
    /// window getting its own coordinator. Two coordinators for the same
    /// resource/instance would let two inspectors — or, while the dashboard
    /// still existed, an inspector and a dashboard action — race the same
    /// target with neither one's in-flight guard seeing the other.
    private let actionCoordinator: ResourceActionCoordinator
    private let instanceActionCoordinator: InstanceActionCoordinator
    private let tiltLauncher: TiltLauncher
    private var presence = ProjectWindowPresence()
    private var persistence = OpenProjectsPersistence()
    private var controllers: [Project.ID: ProjectWindowController] = [:]

    /// Shows or focuses the Dashboard when the last project window closes.
    /// The Dashboard also remains available while project windows are open.
    var onLastWindowClosed: (() -> Void)?

    init(
        store: ProjectStore,
        settings: SettingsStore,
        actionCoordinator: ResourceActionCoordinator,
        instanceActionCoordinator: InstanceActionCoordinator,
        tiltLauncher: TiltLauncher
    ) {
        self.store = store
        self.settings = settings
        self.actionCoordinator = actionCoordinator
        self.instanceActionCoordinator = instanceActionCoordinator
        self.tiltLauncher = tiltLauncher
    }

    var openProjectIDs: [Project.ID] { presence.openProjectIDs }

    /// Opens `project`'s window, creating it on first call for that id.
    /// Every later call for the same id focuses the one window already open
    /// rather than creating a second — see `ProjectWindowPresence.windowDidOpen(_:)`.
    func showWindow(for project: Project) {
        controller(for: project).show()
    }

    /// Opens (or focuses) `project`'s window and moves its selection to
    /// `resourceName` — the menu bar's "take me to this resource" route, the
    /// per-project replacement for the shared dashboard's
    /// `DashboardModel.focus(resource:onInstanceWithPort:)` (retired in Task
    /// 16 along with the single window that used to serve every project at
    /// once). `MenuBarController`'s failure rows and individual resource
    /// rows, plus a clicked notification (`AppDelegate.focusResource(named:onInstanceWithPort:)`),
    /// all route through here rather than each assembling its own version —
    /// a second "take me to this resource" concept has already caused a
    /// real bug on this project.
    func focusResource(_ resourceName: String, in project: Project) {
        controller(for: project).focusResource(resourceName)
    }

    /// Whether `id`'s project window is the thing the user is actually
    /// looking at right now — see `ProjectWindowController.isFrontmost`'s
    /// own doc comment for what that means and why all three of its checks
    /// are needed. `false` for a project with no open window at all, which
    /// is correct: an unopened window cannot be what the user is looking at.
    /// The per-project replacement for `DashboardWindowController.isFrontmost`,
    /// retired along with that type in Task 16.
    func isFrontmost(_ id: Project.ID) -> Bool {
        controllers[id]?.isFrontmost ?? false
    }

    func closeWindow(for id: Project.ID) {
        controllers[id]?.close()
    }

    /// The shared body of `showWindow(for:)` and `focusResource(_:in:)`:
    /// creates the controller on first call for `project.id`, reusing the
    /// one already open on every later call — see
    /// `ProjectWindowPresence.windowDidOpen(_:)`. Factored out so both
    /// public entry points get "open-or-focus" for free rather than each
    /// re-deriving it, which is what let an earlier version of this file
    /// call `presence.windowDidOpen(_:)` from only one of the two and risk
    /// the pair disagreeing about which ids are open.
    private func controller(for project: Project) -> ProjectWindowController {
        if presence.windowDidOpen(project.id) {
            let controller = ProjectWindowController(
                project: project,
                store: store,
                settings: settings,
                actionCoordinator: actionCoordinator,
                instanceActionCoordinator: instanceActionCoordinator,
                tiltLauncher: tiltLauncher,
                onClosed: { [weak self] id in self?.handleWindowClosed(id) }
            )
            controllers[project.id] = controller
            persistOpenProjects()
            return controller
        }
        // `presence` and `controllers` are always mutated together (see this
        // type's own doc comment), so `windowDidOpen` reporting "already
        // open" guarantees an entry exists here — this is the one place that
        // invariant is trusted rather than re-checked.
        return controllers[project.id]!
    }

    /// Called before accepting Quit, while all user-open windows still exist.
    /// Later AppKit close callbacks may release controllers, but must neither
    /// overwrite this snapshot nor bring up the Dashboard.
    func beginTermination() {
        persistence.prepareForTermination(presence.openProjectIDs, to: .standard)
    }

    /// Saves layouts and stops streams even if AppKit never closes a window.
    func prepareForTermination() {
        beginTermination()
        for controller in controllers.values {
            controller.prepareForTermination()
        }
    }

    /// `ProjectWindowController.windowWillClose`'s completion — called after
    /// it has already saved its layout and stopped its log stream. Dropping
    /// `controllers[id]` here releases the controller's last strong
    /// reference, which is what actually tears a project window down; see
    /// `ProjectWindowController`'s own doc comment for why that is correct
    /// for N project windows where `DashboardWindowController`'s "keep the
    /// window around after close" would not be.
    private func handleWindowClosed(_ id: Project.ID) {
        presence.windowWillClose(id)
        controllers.removeValue(forKey: id)
        persistOpenProjects()
        if !persistence.isTerminating && presence.openProjectIDs.isEmpty {
            onLastWindowClosed?()
        }
    }

    /// Feeds `OpenProjectsRecord`, which launch restore reads back — see
    /// `AppDelegate.restoreProjectWindows()`. The persistence policy sorts
    /// paths for stable restore order and ignores writes after Quit begins.
    private func persistOpenProjects() {
        persistence.save(presence.openProjectIDs, to: .standard)
    }
}

/// Owns one project's `NSWindow`, its `ProjectModel`, and the single
/// `tilt logs --follow` child (via `LogRouter`) that feeds this project's
/// tab buffers — see `LogRouter`'s own doc comment for why there is exactly
/// one such child per project rather than one per tab.
///
/// Follows `DashboardWindowController`'s established shape — see that type's
/// doc comments for why each piece of it is what it is: `isReleasedWhenClosed
/// = false`, `tabbingMode = .disallowed`, appearance driven by
/// `observeAppearance()`. The one deliberate difference: `DashboardWindowController`
/// is the app's ONE window controller, held for the app's entire lifetime, so
/// its window surviving close is what lets a reopen reuse the same
/// `NSHostingController` cheaply. A project window is not singular — there
/// can be any number, opened and closed freely over a session — so
/// `ProjectWindowRegistry` drops its own reference to a `ProjectWindowController`
/// the moment its window closes (`handleWindowClosed`, above), which is what
/// actually tears this controller down; `isReleasedWhenClosed = false` is set
/// for the same AppKit reason `DashboardWindowController` sets it, not to
/// keep this controller alive past its own close. A later `showWindow(for:)`
/// on the same project therefore builds a fresh controller, restored from the
/// `ProjectLayout` this one saved on its way out — see `savePersistedLayout()`.
@MainActor
final class ProjectWindowController: NSObject {
    private let project: Project
    private let store: ProjectStore
    private let settings: SettingsStore
    private let model: ProjectModel
    private let logRouter: LogRouter
    private let logStreaming: any LogStreaming
    /// `InspectorView`'s action dependencies (Task 15) — forwarded straight
    /// through to `ProjectWindow` in `show()`. See
    /// `ProjectWindowRegistry`'s matching properties for why these are the
    /// app's shared instances rather than one fresh set per window.
    private let actionCoordinator: ResourceActionCoordinator
    private let instanceActionCoordinator: InstanceActionCoordinator
    private let tiltLauncher: TiltLauncher
    private let onClosed: (Project.ID) -> Void

    /// The immutable restore snapshot and this window's live panel state.
    private let initialLayout: ProjectLayout
    private let layout: ProjectWindowLayout

    private var window: NSWindow?
    private var streamTask: Task<Void, Never>?
    private var followedInstanceID: TiltInstance.InstanceID?
    /// Backs ⌘W/⇧⌘W (`installKeyEventMonitor()`) — removed in
    /// `windowWillClose` so a closed window's controller does not keep an
    /// `NSEvent` monitor registered past the window it was scoped to.
    private var keyEventMonitor: Any?

    /// Every tab `reconcileTabBuffers()` has last seen open in
    /// `model.tabs.tabs`, keyed by `LogTab.id` — the baseline it diffs the
    /// CURRENT tab list against to tell a genuine pane open or close from a
    /// no-op (e.g. merely switching which already-open tab is active, which
    /// never adds or removes an entry from `tabs.tabs` — see
    /// `TabSet.activate(_:)`).
    ///
    /// Keyed by TAB, not by scope — `LogRouter.openBuffer(for:)`/
    /// `closeBuffer(for:)` (Task 3) reference-count PANES, so two tabs
    /// sharing one scope (`openNewPane`'s duplicates) must each produce
    /// their own open and their own close, not collapse into one of each
    /// the way a `Set<LogScope>` baseline would. See `reconcileTabBuffers()`'s
    /// own doc comment.
    private var knownTabs: [LogTab.ID: LogScope] = [:]
    /// One in-flight backfill `Task` per resource subject currently being
    /// backfilled — see `startBuffer(for:)`. Cancelled from `stopLogStream()`
    /// so a project window closing (or the app quitting) does not leave a
    /// `tilt logs` child running past the window it was fetching history
    /// for.
    private var backfillTasks: [LogScope: Task<Void, Never>] = [:]
    /// Resource subjects whose buffer is open but have not been backfilled
    /// yet because no instance was attached the last time this controller
    /// tried — see `attemptBackfill(for:)`. Drained by `retryPendingBackfills()`
    /// every time `store.store(for:)` changes, alongside `refreshLogStream()`.
    ///
    /// EXISTS BECAUSE A REAL BUG SHIPPED WITHOUT IT: a project window
    /// restoring its tabs from `ProjectLayout` calls `observeTabs()` from
    /// `show()`, which runs `reconcileTabBuffers()` synchronously as the
    /// window is being constructed — routinely BEFORE `ProjectStore` has
    /// finished attaching an instance to this project (discovery is
    /// asynchronous; see `ProjectStore.sync`'s "stale for one poll cycle"
    /// contract). Every restored resource tab's `startBuffer(for:)` call
    /// therefore found `store.store(for:)?.instance == nil`, took the
    /// no-instance branch, and — before this set existed — was NEVER TRIED
    /// AGAIN: the subject's tab was already in `knownTabs` from that first
    /// pass, so no later re-run of `reconcileTabBuffers()` would count it as
    /// newly opened. Verified live: every restored tab showed "Not following
    /// any instance" indefinitely while `tilt logs` demonstrably had history
    /// for that exact resource waiting to be fetched. This set is what makes
    /// the retry happen instead of silently never trying twice.
    private var pendingBackfillSubjects: Set<LogScope> = []

    /// Matches `LogPaneModel`'s own default tail depth
    /// (`LogPaneModel.swift`) — no per-project reason exists to differ from
    /// the figure already chosen there.
    private static let logTail = 2_000

    init(
        project: Project,
        store: ProjectStore,
        settings: SettingsStore,
        actionCoordinator: ResourceActionCoordinator,
        instanceActionCoordinator: InstanceActionCoordinator,
        tiltLauncher: TiltLauncher,
        logStreaming: any LogStreaming = LogStreamer(),
        onClosed: @escaping (Project.ID) -> Void
    ) {
        self.project = project
        self.store = store
        self.settings = settings
        self.model = ProjectModel(project: project, store: store, settings: settings)
        self.logRouter = LogRouter(capacity: settings.logScrollback.lineCount)
        self.logStreaming = logStreaming
        self.actionCoordinator = actionCoordinator
        self.instanceActionCoordinator = instanceActionCoordinator
        self.tiltLauncher = tiltLauncher
        self.onClosed = onClosed
        self.initialLayout = ProjectLayout.load(tiltfilePath: project.id, from: .standard)
        self.layout = ProjectWindowLayout(initialLayout)
        super.init()
        applyPersistedLayout(initialLayout)
    }

    /// Shows the window, creating it on first use. Subsequent calls (the
    /// registry's "focus" branch) bring the existing window forward instead.
    func show() {
        NSApp.activate(ignoringOtherApps: true)

        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let root = ProjectWindow(
            model: model,
            logRouter: logRouter,
            settings: settings,
            store: store,
            actionCoordinator: actionCoordinator,
            instanceActionCoordinator: instanceActionCoordinator,
            tiltLauncher: tiltLauncher,
            layout: layout
        )

        let created = ProjectWindowNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.toolbarStyle = .unifiedCompact
        let hosting = NSHostingController(rootView: root)
        // The window owns its size. Intrinsic content constraints from nested
        // split/inspector hosts must not resize it during layout restoration.
        hosting.sizingOptions = []
        created.contentViewController = hosting
        // Assigning contentViewController discards the init's contentRect —
        // AppKit resizes to the hosting controller's fitting size, so the
        // size is set again, after, rather than trusted to survive that
        // assignment (the same reasoning the shared dashboard's
        // `DashboardWindowController.show()` recorded, before Task 16
        // retired it).
        created.setContentSize(NSSize(width: 900, height: 600))
        created.center()
        // Sets the floor before frame autosave and the persisted frame.
        // `contentMinSize` alone does not hold it. See `ProjectWindowMetrics`.
        created.adoptInspectorVisibility(layout.isInspectorVisible)
        layout.onInspectorVisibilityChange = { [weak created] visible in
            created?.adoptInspectorVisibility(visible, capGrowth: true)
        }
        // Per-project, not the shared name `DashboardWindowController` uses —
        // every project window would otherwise fight over one saved frame.
        created.setFrameAutosaveName("ProjectWindow.\(project.id)")
        created.isReleasedWhenClosed = false
        // Fulcrum manages its own tab area (`TabStripView`, Task 13);
        // AppKit's own window tabs would nest a second tab bar above it.
        created.tabbingMode = .disallowed
        created.delegate = self

        window = created
        applyPersistedWindowFrame(to: created)
        // Sets the initial title from live data (never from `project.displayName`
        // alone — see this controller's file-level context in Task 9's brief:
        // `ProjectModel.project` is a `let`, so a name that resolves after the
        // window opens would never reach a title cached at open time) and
        // re-arms itself for every later resolution.
        observeProjectTitle()
        created.makeKeyAndOrderFront(nil)
        observeAppearance()
        observeAttachment()
        observeTabs()
        installKeyEventMonitor()
    }

    func close() {
        window?.close()
    }

    /// Makes ⌘W close this window's active tab and ⇧⌘W close the window
    /// itself — Cursor/VSCode/Xcode's convention, and what the tab strip's
    /// context menu (`TabStripView`) advertises on its "Close" item.
    ///
    /// An `NSEvent` local monitor rather than a SwiftUI `.commands` entry:
    /// this project's windows (`show()`, above) are plain `NSWindow`s built
    /// by hand, not SwiftUI `Scene`-managed ones, so there is no per-window
    /// `Scene` for a `.commands` shortcut to bind to — one global command
    /// would have to separately track "which project window is frontmost"
    /// to know which `ProjectModel` to act on. A monitor scoped to THIS
    /// controller's own window sidesteps that entirely: it only ever sees
    /// events for `window`, so it never needs to ask.
    ///
    /// Registered in `show()`, after `window` exists (a local monitor over a
    /// nil window would have nothing to compare `event.window` against), and
    /// removed in `windowWillClose` — see `keyEventMonitor`'s own doc
    /// comment for why.
    ///
    /// Returns `nil` for a handled ⌘W/⇧⌘W to swallow the event before
    /// AppKit's own key-equivalent matching ever sees it — otherwise the
    /// standard main menu's default "Close" item (bound to `performClose:`,
    /// also ⌘W) would additionally fire and close the window on a plain
    /// ⌘W, which is exactly the behaviour this method exists to replace.
    /// Every other key event passes through unchanged.
    private func installKeyEventMonitor() {
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            guard event.charactersIgnoringModifiers?.lowercased() == "w" else { return event }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command {
                // `activeID` is `nil` exactly when the strip is already
                // empty (`TabSet.closeAll()`, or the last tab closed one at
                // a time) — nothing for ⌘W to do then, so this is a no-op
                // rather than closing some other tab.
                if let activeID = self.model.tabs.activeID {
                    self.model.closeTab(activeID)
                }
                return nil
            }
            if flags == [.command, .shift] {
                self.close()
                return nil
            }
            return event
        }
    }

    /// Brings this project's window into view with `name` selected — the
    /// per-window half of `ProjectWindowRegistry.focusResource(_:in:)`.
    /// Clears any active filter and expands `name`'s group if collapsed,
    /// same as the shared dashboard this replaced did
    /// (`DashboardModel.focus(resource:onInstanceWithPort:)`, retired in
    /// Task 16) — without both, focusing a resource one of them currently
    /// hides would land the user on a tree with nothing in it. Reveals a
    /// disabled target the same way. Always selects rather than toggling
    /// (`model.select(resource:pinned:)`, never `ResourceTreeView`'s own
    /// click-to-toggle affordance): a menu-bar jump should land on the
    /// target even if it happened to already be selected.
    func focusResource(_ name: String) {
        model.filter.query = ""
        if let resource = store.store(for: project.id)?.resources.first(where: { $0.name == name }) {
            model.ensureGroupExpanded(resource.group)
            if resource.isDisabled { model.filter.showDisabled = true }
        }
        model.select(resource: name, pinned: false)
        show()
    }

    /// App-quit cleanup — see `ProjectWindowRegistry.prepareForTermination()`.
    /// Same two actions `windowWillClose` takes, minus telling the registry:
    /// the app is exiting regardless, and `onClosed` would mark this project
    /// no-longer-open, which is wrong here.
    func prepareForTermination() {
        savePersistedLayout()
        stopLogStream()
    }

    /// Whether this project's window is what the user is actually looking
    /// at. Mirrors `DashboardWindowController.isFrontmost`'s reasoning — all
    /// three checks are needed, since `window` survives its own close
    /// (`isReleasedWhenClosed = false`) for the brief window between
    /// `windowWillClose` running and `ProjectWindowRegistry` dropping this
    /// controller.
    var isFrontmost: Bool {
        guard let window else { return false }
        return NSApp.isActive && window.isVisible && window.isKeyWindow
    }

    // MARK: - Persisted layout

    private func applyPersistedLayout(_ layout: ProjectLayout) {
        // Restore only the per-project search query; `showDisabled` and
        // `alertsOnTop` are app-wide preferences owned by `SettingsStore` and
        // must never be overwritten by a per-project saved layout.
        model.filter.query = layout.filter.query
        // `layout.collapsedGroups` already holds the opaque keys
        // `ProjectModel.collapsedGroups` itself stores (this controller is
        // what wrote them, in `savePersistedLayout()`, straight from that
        // same property) — feeding a non-nil key back through
        // `toggleCollapse(_:)` re-inserts it unchanged, because
        // `ProjectModel`'s internal key transform only substitutes for a
        // `nil` group name. No FulcrumKit change was needed to round-trip
        // this.
        for key in layout.collapsedGroups {
            model.toggleCollapse(key)
        }
        // `TabSet.init()` always seeds one whole-instance tab (see its own
        // doc comment) — that default has to go before restoring, now that
        // `openTabs` is the true record of every pane the user had open,
        // whole-instance included: leaving it in place would mean a saved
        // layout with zero whole-instance panes gets one back anyway, and a
        // saved layout with two gets a phantom third.
        //
        // Restoring through `restoreTab(_:isPreview:)`, not
        // `open(_:pinned:)`: `open` reuses an existing tab for a scope
        // already restored, which would silently collapse two persisted
        // panes on the same scope (`openNewPane`'s duplicates, saved and
        // reloaded) into one. Each `TabSnapshot` here is a distinct pane the
        // user actually had open — restoring it must always add a tab.
        model.tabs.restore(from: layout.openTabs.map { ($0.scope, $0.isPreview) })
        // By position, not by scope: two panes may share a scope, so matching
        // on scope would always reactivate the first duplicate. Bounds-checked
        // because `openTabs` can shrink between the write and the read.
        if let index = layout.activeTabIndex, model.tabs.tabs.indices.contains(index) {
            model.tabs.activate(model.tabs.tabs[index].id)
        }
    }

    private func applyPersistedWindowFrame(to window: NSWindow) {
        guard let frameString = initialLayout.windowFrame else { return }
        let rect = NSRectFromString(frameString)
        guard rect != .zero else { return }
        window.setFrame(rect, display: false)
    }

    /// Snapshots the live panels alongside tabs and filters before closing.
    private func savePersistedLayout() {
        guard let window else { return }
        // Persists every open tab, whole-instance included. A whole-instance
        // tab used to be permanent and `TabSet.init()` always recreated
        // exactly one, so filtering it out of `openTabs` here was harmless —
        // it is not permanent any more (Task 2 made it closable, and
        // `openNewPane(.wholeInstance)` can create several), so filtering it
        // unconditionally would drop every All Logs pane the user actually
        // had open and, for a session that had none, silently hand one back
        // on restart. `applyPersistedLayout(_:)` clears `TabSet`'s default
        // starter tab before restoring for exactly this reason.
        let openTabs = model.tabs.tabs
            .map { TabSnapshot(scope: $0.scope, isPreview: $0.isPreview) }

        let layout = ProjectLayout(
            windowFrame: NSStringFromRect(window.frame),
            sidebarWidth: ProjectWindowLayout.clampedSidebarWidth(self.layout.sidebarWidth),
            inspectorWidth: ProjectWindowLayout.clampedInspectorWidth(self.layout.inspectorWidth),
            isInspectorVisible: layout.isInspectorVisible,
            collapsedGroups: Array(model.collapsedGroups),
            filter: model.filter,
            openTabs: openTabs,
            activeTabIndex: model.tabs.tabs.firstIndex { $0.id == model.tabs.activeID }
        )
        layout.save(tiltfilePath: project.id, to: .standard)
    }

    // MARK: - Live observation

    /// Keeps the window's chrome in step with the appearance setting.
    /// Re-arms itself because `withObservationTracking` fires once per
    /// registration — the same pattern the shared dashboard's
    /// `DashboardWindowController.observeAppearance()` used, before Task 16
    /// retired it, copied here exactly.
    private func observeAppearance() {
        withObservationTracking {
            let appearance = settings.appearance.nsAppearance
            window?.appearance = appearance
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAppearance() }
        }
    }

    /// Keeps the window's title in step with `ProjectStore`'s resolved
    /// name. `ProjectModel.project.displayName` is a `let`, fixed at
    /// construction — a name that resolves from the tilt API after this
    /// window opened would never reach it. Reading `store.projects` fresh
    /// here, instead, is what lets the title move from `tilt-10350` to the
    /// project's real name the moment `ProjectStore.sync` resolves it.
    private func observeProjectTitle() {
        withObservationTracking {
            let name = store.projects.first(where: { $0.id == project.id })?.displayName
                ?? project.displayName
            window?.title = name
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeProjectTitle() }
        }
    }

    /// Keeps `refreshLogStream()` in step with which instance (if any)
    /// `ProjectStore` currently has attached to this project — the
    /// self-healing side of the "stale store for one poll cycle" contract
    /// `ProjectStore.sync`'s doc comment describes: if `refreshLogStream()`
    /// is called while the store is (unknowably, at that moment) still
    /// pointing at a dying instance, this fires again on the very next
    /// `ProjectStore.sync` that changes the attached instance, which is
    /// exactly when the stale entry has been replaced. This controller does
    /// not need to detect staleness itself; it only needs to keep noticing
    /// when the answer changes.
    private func observeAttachment() {
        withObservationTracking {
            refreshLogStream()
            retryPendingBackfills()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAttachment() }
        }
    }

    // MARK: - Log stream

    /// (Re)points this project's log stream at whatever instance
    /// `ProjectStore` currently has attached, if that has actually changed —
    /// a no-op otherwise, the same "unchanged is a no-op" shape
    /// `LogPaneModel.follow(_:)` uses. Tolerates `store.store(for:)`
    /// returning nil (no instance attached — nothing to follow) and
    /// tolerates the stream itself failing (a `tilt logs` child spawned
    /// against an instance that turns out to already be dying, the "stale
    /// store" case): either way this ends the attempt without retrying in a
    /// loop, and leaves re-attempting to `observeAttachment()` firing again
    /// once `ProjectStore` actually changes.
    private func refreshLogStream() {
        let currentInstanceID = store.store(for: project.id)?.instance.id
        guard currentInstanceID != followedInstanceID else { return }

        stopLogStream()
        followedInstanceID = currentInstanceID

        guard let instance = store.store(for: project.id)?.instance else { return }

        let router = logRouter
        let streaming = logStreaming
        let tail = ProjectWindowController.logTail
        streamTask = Task { [weak self] in
            do {
                for try await line in streaming.stream(instance: instance, tail: tail) {
                    guard !Task.isCancelled else { return }
                    router.ingest(line)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                NSLog("Fulcrum: log stream for \(self.project.id) ended: \(error)")
            }
        }
    }

    private func stopLogStream() {
        streamTask?.cancel()
        streamTask = nil
        for task in backfillTasks.values { task.cancel() }
        backfillTasks.removeAll()
    }

    // MARK: - Tab buffers (Task 14)

    /// Keeps this project's `LogRouter` buffers in step with which tabs are
    /// actually open in `model.tabs.tabs` — the wiring `LogRouter.openBuffer(for:)`/
    /// `closeBuffer(for:)` and the backfill seam (`claimBackfill(for:)` /
    /// `applyBackfill(to:subject:instance:streaming:tail:)`) needed but never
    /// got before this task.
    ///
    /// Re-arms itself on every change, the same `withObservationTracking`
    /// shape every other `observe*` method here already uses.
    /// `reconcileTabBuffers()`'s first run — from THIS call, in `show()` —
    /// sees every tab `applyPersistedLayout(_:)` already restored before the
    /// window was ever shown, since `knownTabs` starts empty: a restored
    /// resource tab backfills exactly like one the user opens by hand, which
    /// is the correct behaviour — its logs did not stop existing because the
    /// window was closed and reopened.
    private func observeTabs() {
        withObservationTracking {
            reconcileTabBuffers()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeTabs() }
        }
    }

    /// Diffs `model.tabs.tabs` against `knownTabs`, BY TAB ID — not by
    /// scope. A tab id appearing that was not known before is a genuine pane
    /// open (`TabSet.open(_:pinned:)`/`openNewPane(_:)` are the only things
    /// that add one). A tab id disappearing is an ACTUAL pane close
    /// (`TabSet.close(_:)` is the only thing that removes one —
    /// `TabSet.reconcile(availableResources:)` never does, which is why an
    /// unavailable tab's buffer correctly survives: see
    /// `LogRouter.closeBuffer(for:)`'s own doc comment). Merely switching
    /// which already-open tab is ACTIVE (`TabSet.activate(_:)`) changes
    /// neither set, so it triggers neither an open nor a close here.
    ///
    /// PER-TAB, deliberately, not per-scope: `LogRouter.openBuffer(for:)`/
    /// `closeBuffer(for:)` (Task 3) reference-count panes, so this must call
    /// each once per pane opened or closed for the router's count to mean
    /// anything. Collapsing two tabs on one scope (`openNewPane`'s
    /// duplicates) into a single open/close pair — as an earlier,
    /// interim version of this method did, diffing `Set<LogScope>` instead
    /// — would leave the router's count pinned at 1 forever, never
    /// exercising the reference count a second pane is supposed to add.
    /// This way, two tabs on `auth-api` really do produce two
    /// `openBuffer(for:)` calls, and closing one produces exactly one
    /// `closeBuffer(for:)` — leaving the survivor's buffer retained, per
    /// `LogRouter`'s own contract, not merely because this diff happened to
    /// skip it.
    private func reconcileTabBuffers() {
        let currentTabs = model.tabs.tabs
        let currentScopeByID = Dictionary(uniqueKeysWithValues: currentTabs.map { ($0.id, $0.scope) })
        let currentScopes = Set(currentScopeByID.values)
        let openedIDs = Set(currentScopeByID.keys).subtracting(knownTabs.keys)
        let closedIDs = Set(knownTabs.keys).subtracting(currentScopeByID.keys)

        for id in closedIDs {
            guard let scope = knownTabs[id] else { continue }
            logRouter.closeBuffer(for: scope)
            // The backfill task and pending-retry bookkeeping are keyed by
            // SCOPE, not by tab — one in-flight fetch (or one queued retry)
            // serves every pane on that scope at once (`claimBackfill(for:)`
            // is itself idempotent per scope). Tearing that down here would
            // be correct for the last pane on `scope` but would orphan a
            // sibling pane's still-open tab if `scope` survives via another
            // tab — so only run it once `scope` has genuinely left every
            // currently open tab, not merely this one.
            guard !currentScopes.contains(scope) else { continue }
            backfillTasks[scope]?.cancel()
            backfillTasks[scope] = nil
            pendingBackfillSubjects.remove(scope)
        }
        for id in openedIDs {
            guard let scope = currentScopeByID[id] else { continue }
            startBuffer(for: scope)
        }

        knownTabs = currentScopeByID
    }

    /// Opens `subject`'s buffer immediately — unconditionally, regardless of
    /// whether an instance is attached yet — so live routing starts
    /// collecting its lines the moment the stream itself comes up, then
    /// hands off to `attemptBackfill(for:)` for the history half.
    private func startBuffer(for scope: LogScope) {
        logRouter.openBuffer(for: scope)
        attemptBackfill(for: scope)
    }

    /// The backfill half of opening a tab — tried once from `startBuffer(for:)`
    /// and, if there is no instance attached YET, tried again every time
    /// `store.store(for:)` changes (`observeAttachment()`'s
    /// `retryPendingBackfills()`). A whole-instance scope IS eligible, same
    /// as any resource scope — see `LogRouter.claimBackfill(for:)`'s doc
    /// comment for why: it is what lets a reopened All Logs pane repopulate
    /// its scrollback instead of starting blank, now that Task 2 made it
    /// closable.
    ///
    /// `store.store(for:)` returning `nil` — "no instance attached (yet)" —
    /// is routine, not exceptional, the same tolerance `refreshLogStream()`
    /// applies: this records `scope` in `pendingBackfillSubjects` and
    /// returns rather than treating it as a failure. See that property's own
    /// doc comment for the real bug this retry path exists to fix — a
    /// resource tab restored from `ProjectLayout` before the project's
    /// instance had attached used to never get backfilled at all.
    ///
    /// `LogRouter.claimBackfill(for:)` is called HERE, synchronously, before
    /// any `Task` exists — never inside one — per that method's own doc
    /// comment on why the claim must not be deferred. Only the fetch
    /// (`applyBackfill(to:scope:instance:streaming:tail:)`) runs inside
    /// the `Task` this method spawns and records in `backfillTasks`.
    private func attemptBackfill(for scope: LogScope) {
        guard let instance = store.store(for: project.id)?.instance else {
            pendingBackfillSubjects.insert(scope)
            return
        }
        pendingBackfillSubjects.remove(scope)

        guard let pane = logRouter.claimBackfill(for: scope) else {
            // Already backfilled, or this scope's buffer was closed
            // between being queued and this call — nothing left to do.
            return
        }

        let router = logRouter
        let streaming = logStreaming
        let tail = ProjectWindowController.logTail
        backfillTasks[scope] = Task { [weak self] in
            let succeeded = await router.applyBackfill(
                to: pane, scope: scope, instance: instance, streaming: streaming, tail: tail
            )
            guard let self else { return }
            self.backfillTasks[scope] = nil
            // `applyBackfill` returning `false` means `LogRouter` already
            // un-claimed `scope` (see its own doc comment) — the instance
            // this attempt used was stale or dying, exactly the "one poll
            // cycle" case `ProjectStore.sync` documents. Re-queuing here,
            // rather than treating this as done, is what lets
            // `retryPendingBackfills()` try again once `ProjectStore`
            // attaches the replacement instance — without this, the tab is
            // stranded on live-only lines until the user closes and reopens
            // it, since `claimBackfill(for:)` would otherwise still refuse a
            // fresh claim forever. Only re-queues if `scope` still names an
            // open tab — `reconcileTabBuffers()` already removes it from
            // `pendingBackfillSubjects` once the LAST tab on `scope` closes,
            // and closing is the one case this must NOT resurrect.
            if !succeeded, self.knownTabs.values.contains(scope) {
                self.pendingBackfillSubjects.insert(scope)
            }
        }
    }

    /// Retries `attemptBackfill(for:)` for every scope still waiting on an
    /// instance — called alongside `refreshLogStream()` inside
    /// `observeAttachment()`'s tracked closure, so both react to the same
    /// `store.store(for:)` change. A no-op when nothing is pending, which is
    /// the common case (every tab opened after the instance was already
    /// attached gets backfilled on the spot, in `attemptBackfill(for:)`
    /// itself, and never enters this set at all).
    private func retryPendingBackfills() {
        guard !pendingBackfillSubjects.isEmpty else { return }
        for scope in pendingBackfillSubjects {
            attemptBackfill(for: scope)
        }
    }
}

/// Content floor for a project window.
///
/// `contentMinSize` does not hold that floor. The header on `minSize` says
/// it is ignored when the window uses Auto Layout. Accessibility `AXSize`
/// calls `setFrame`, which AppKit does not clamp to `contentMinSize` and
/// which never asks `windowWillResize`; the frame is then only grown back
/// to the split view's own required minimum (440×284 before the layout-loop
/// fix, 440×120 once the detail column's minimum height is zero). A native
/// bottom-right drag does not stop there either: with that minimum at zero
/// the pointer can set the frame to the size it asked for (102×102) and the
/// content overflows it. `sizingOptions = []` keeps the hosting view from
/// resizing the window during restoration. It does not floor these paths.
///
/// With the inspector shown, 620 is still too narrow. At the default 220pt
/// column widths the split holds 660, and a live resize below that —
/// origin/main crashed at 655×445, the 620 floor crashed at 634×434 —
/// exceeds AppKit's "Update Constraints in Window" limit. A widened column
/// holds its current width, not its minimum, and the detail column holds
/// the sidebar's width, so the crash line is twice the sidebar plus the
/// inspector. Lowering the holding priority, the minimum thickness, or the
/// compression resistance during the resize does not move that line: SwiftUI
/// puts it back before the constraint solve. The shown floor is therefore
/// the constant worst case, sidebar max plus that same width for the detail
/// plus inspector max. Those maximums are 260 and 340 so the floor is 860
/// rather than the 1040 the previous 320 and 400 would require. It is not
/// read from the live or saved column widths.
///
/// Persisted frames and `setFrameAutosaveName` go through
/// `setFrame(_:display:)`, which does not call the three-argument method,
/// so both methods clamp.
enum ProjectWindowMetrics {
    static let minimumContentSize = NSSize(width: 620, height: 380)

    /// Worst case the split will hold with the inspector shown: the sidebar
    /// at its maximum, the detail column at that same width, and the
    /// inspector at its maximum. See `ProjectWindowLayout` for the numbers.
    static let inspectorShownMinimumContentWidth: CGFloat =
        ProjectWindowLayout.maximumSidebarWidth * 2 + ProjectWindowLayout.maximumInspectorWidth

    static func minimumContentSize(inspectorVisible: Bool) -> NSSize {
        NSSize(
            width: inspectorVisible ? inspectorShownMinimumContentWidth : minimumContentSize.width,
            height: minimumContentSize.height
        )
    }

    static func minimumFrameSize(of window: NSWindow, inspectorVisible: Bool) -> NSSize {
        let content = minimumContentSize(inspectorVisible: inspectorVisible)
        return window.frameRect(forContentRect: NSRect(origin: .zero, size: content)).size
    }

    /// Grows `proposed` up to the minimum frame. A left-edge or bottom-edge
    /// change keeps the opposite edge where it was; a right-edge or top-edge
    /// change keeps the origin. That matches a bottom-right drag and an
    /// `AXSize` change, both of which pin the top-left.
    static func clamping(_ proposed: NSRect, toMinimumFrame minimum: NSSize, current: NSRect) -> NSRect {
        var rect = proposed
        if rect.width < minimum.width {
            let extra = minimum.width - rect.width
            if abs(rect.maxX - current.maxX) < 1, abs(rect.minX - current.minX) >= 1 {
                rect.origin.x -= extra
            }
            rect.size.width = minimum.width
        }
        if rect.height < minimum.height {
            let extra = minimum.height - rect.height
            if abs(rect.maxY - current.maxY) < 1, abs(rect.minY - current.minY) >= 1 {
                rect.origin.y -= extra
            }
            rect.size.height = minimum.height
        }
        return rect
    }
}

/// `setFrame` clamp for programmatic resizes, including the persisted frame
/// and frame autosave. Live drags are clamped in `windowWillResize` because
/// that loop does not come through here.
final class ProjectWindowNSWindow: NSWindow {
    /// Shown inspector uses the wider floor. Set before the view presents
    /// the inspector, so layout never sees a window in the crashing gap.
    /// Read by `windowWillResize`. Not a measured size.
    private(set) var inspectorVisible = false

    /// Re-entry with the rect already chosen means AppKit is applying it.
    /// A different rect is a new request and is clamped again. Passing
    /// every re-entry through would let a nested smaller frame bypass the
    /// floor.
    private var frameBeingApplied: NSRect?

    /// While the inspector is being presented, a follow-up `setFrame` must
    /// not grow past the shown floor. The presentation animates for a
    /// fraction of a second after `isInspectorVisible` changes, and those
    /// frames would otherwise add the detail width on top of the floor
    /// (620 grew to 1300). A window that was already wider keeps its width.
    /// Nil outside that presentation. Live drags do not come through
    /// `setFrame`, so the ceiling does not stop a user resize.
    private var growthCeiling: CGFloat?
    private var growthCeilingToken = 0

    func adoptInspectorVisibility(_ visible: Bool, capGrowth: Bool = false) {
        inspectorVisible = visible
        contentMinSize = ProjectWindowMetrics.minimumContentSize(inspectorVisible: visible)
        let minimum = ProjectWindowMetrics.minimumFrameSize(of: self, inspectorVisible: visible)
        if capGrowth, visible {
            growthCeilingToken += 1
            let token = growthCeilingToken
            growthCeiling = max(frame.width, minimum.width)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.growthCeilingToken == token else { return }
                self.growthCeiling = nil
            }
        }
        let next = ProjectWindowMetrics.clamping(frame, toMinimumFrame: minimum, current: frame)
        if !next.equalTo(frame) {
            setFrame(next, display: false)
        }
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool) {
        apply(frameRect, display: displayFlag, animate: false)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        // With `animate` false this method is defined as the two-argument
        // one. Calling super here would re-enter that override.
        if !animateFlag {
            apply(frameRect, display: displayFlag, animate: false)
            return
        }
        apply(frameRect, display: displayFlag, animate: true)
    }

    private func apply(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        if let frameBeingApplied, frameRect.equalTo(frameBeingApplied) {
            if animateFlag {
                super.setFrame(frameRect, display: displayFlag, animate: true)
            } else {
                super.setFrame(frameRect, display: displayFlag)
            }
            return
        }
        var next = clamped(frameRect)
        if let growthCeiling, next.width > growthCeiling + 0.5 {
            next.size.width = growthCeiling
        }
        let previous = frameBeingApplied
        frameBeingApplied = next
        if animateFlag {
            super.setFrame(next, display: displayFlag, animate: true)
        } else {
            super.setFrame(next, display: displayFlag)
        }
        frameBeingApplied = previous
    }

    private func clamped(_ frameRect: NSRect) -> NSRect {
        ProjectWindowMetrics.clamping(
            frameRect,
            toMinimumFrame: ProjectWindowMetrics.minimumFrameSize(of: self, inspectorVisible: inspectorVisible),
            current: frame
        )
    }
}

extension ProjectWindowController: NSWindowDelegate {
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let visible = (sender as? ProjectWindowNSWindow)?.inspectorVisible ?? layout.isInspectorVisible
        let minimum = ProjectWindowMetrics.minimumFrameSize(of: sender, inspectorVisible: visible)
        return NSSize(
            width: max(frameSize.width, minimum.width),
            height: max(frameSize.height, minimum.height)
        )
    }

    /// The shared dashboard's `DashboardWindowController.windowWillClose`
    /// (retired in Task 16) recorded why this is explicit rather than left
    /// to some other cleanup path: whatever survives a close is not
    /// automatically noticed by anything else. Here, nothing survives — see
    /// this controller's own doc comment — so this is
    /// also where everything worth keeping gets written down before that
    /// happens: layout first (needs `window` still valid), then the stream
    /// stopped, then the registry told, in that order.
    func windowWillClose(_ notification: Notification) {
        if let keyEventMonitor {
            NSEvent.removeMonitor(keyEventMonitor)
            self.keyEventMonitor = nil
        }
        savePersistedLayout()
        stopLogStream()
        onClosed(project.id)
    }
}
