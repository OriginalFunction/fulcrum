import Foundation

/// The persisted form of one `LogTab`.
///
/// A tab's runtime `id` is a fresh `UUID` and its `isAvailable` is derived
/// from the live resource set on every reconcile — neither means anything
/// once read back from a previous run, so neither is here. Only what the
/// user actually chose is: which scope the tab is open on, and whether it
/// was a preview tab or a pinned one.
public struct TabSnapshot: Codable, Sendable, Equatable {
    public var scope: LogScope
    public var isPreview: Bool

    public init(scope: LogScope, isPreview: Bool) {
        self.scope = scope
        self.isPreview = isPreview
    }
}

/// One project window's remembered layout — window frame, side panel
/// widths and visibility, collapsed groups, the resource filter, which
/// tabs were open (and which were pinned), and which tab was active.
///
/// Keyed on the project's Tiltfile path, the one identifier `Project`
/// itself uses (see its doc comment) that survives tilt restarting, the
/// instance landing on a new port, and the app relaunching — a project IS a
/// Tiltfile, not a running process.
///
/// `openTabs` holds every open tab, whole-instance panes included — a
/// whole-instance tab used to be permanent, so persisting it would have been
/// redundant with `TabSet`'s own initializer always creating one, but it is
/// closable now (and `openNewPane(.wholeInstance)` can create several), so
/// it is a pane like any other here. Applying a decoded `ProjectLayout` to a
/// freshly constructed `TabSet` — clearing that constructor's default
/// starter tab first, so a restored empty `openTabs` genuinely leaves the
/// strip empty — is `ProjectWindowController.applyPersistedLayout(_:)`'s
/// job, outside this package; this type's job ends at round-tripping itself
/// faithfully.
public struct ProjectLayout: Codable, Sendable, Equatable {
    public var windowFrame: String?
    public var sidebarWidth: Double
    public var inspectorWidth: Double
    public var isInspectorVisible: Bool
    public var collapsedGroups: [String]
    public var filter: ResourceFilter
    public var openTabs: [TabSnapshot]
    /// Which pane was active, as an INDEX into `openTabs` — not a scope.
    ///
    /// A scope no longer identifies a pane. `openNewPane` deliberately allows
    /// two panes on one scope, so matching by scope on restore always
    /// reactivates the FIRST duplicate regardless of which the user left
    /// active: a restored layout that silently does not match what was saved.
    /// `openTabs` order is preserved through the round trip, so a position
    /// names exactly one pane.
    ///
    /// Out-of-range or `nil` means "no stored preference" and the restore
    /// leaves whatever `TabSet` activates by default — an index must never be
    /// trusted blindly, since `openTabs` can shrink between writes.
    public var activeTabIndex: Int?

    public init(
        windowFrame: String? = nil,
        sidebarWidth: Double = ProjectLayout.defaultSidebarWidth,
        inspectorWidth: Double = ProjectLayout.defaultInspectorWidth,
        isInspectorVisible: Bool = true,
        collapsedGroups: [String] = [],
        filter: ResourceFilter = ResourceFilter(),
        openTabs: [TabSnapshot] = [],
        activeTabIndex: Int? = nil
    ) {
        self.windowFrame = windowFrame
        self.sidebarWidth = sidebarWidth
        self.inspectorWidth = inspectorWidth
        self.isInspectorVisible = isInspectorVisible
        self.collapsedGroups = collapsedGroups
        self.filter = filter
        self.openTabs = openTabs
        self.activeTabIndex = activeTabIndex
    }

    /// A first launch's sidebar width, before the user has ever dragged it —
    /// matches Task 9's `.navigationSplitViewColumnWidth(min: 180, ideal:
    /// 220, max: 320)`, so the remembered default and the split view's own
    /// starting point agree.
    public static let defaultSidebarWidth: Double = 220

    /// A first launch's inspector width. No measured figure exists for this
    /// yet — the inspector itself is Task 15's — so this simply matches
    /// `defaultSidebarWidth` for a balanced first-run window rather than
    /// asserting a number nothing has measured.
    public static let defaultInspectorWidth: Double = 220

    private static func key(forTiltfilePath path: String) -> String {
        "layout.\(path)"
    }

    /// Loads the layout stored for `tiltfilePath`, or `ProjectLayout()` if
    /// nothing has been saved yet, or if what's stored can't be decoded.
    ///
    /// `filter.alertsOnTop` and `filter.showDisabled` are always populated
    /// from the app-wide keys in `defaults` (`SettingsStore`), never from the
    /// per-project JSON payload: a stale saved `false` (or `true`, or an
    /// unsaved layout's default `false`) must not overwrite the user's
    /// app-wide preference when `ProjectWindowController` restores `layout`.
    /// Only `filter.query` belongs to the per-project layout.
    ///
    /// A corrupt or truncated stored value, and equally a well-formed but
    /// OLDER stored value missing a key this type now expects, both yield
    /// plain defaults rather than a crash or a partially-applied layout: a
    /// user whose project window won't open because a preference failed to
    /// decode is a far worse outcome than one whose panel width reset.
    ///
    /// Reads through `object(forKey:)` rather than `data(forKey:)` — both
    /// return the same `Data` from a real `UserDefaults`, but only the
    /// former is one of the accessors this repo's in-memory test double
    /// (`TestUserDefaults`) overrides, so a future caller that swaps in that
    /// double for a `ProjectLayout`-backed test does not silently fall
    /// through to a real, disk-backed `UserDefaults`.
    public static func load(tiltfilePath: String, from defaults: UserDefaults) -> ProjectLayout {
        var layout: ProjectLayout
        if let data = defaults.object(forKey: key(forTiltfilePath: tiltfilePath)) as? Data,
           let decoded = try? JSONDecoder().decode(ProjectLayout.self, from: data) {
            layout = decoded
        } else {
            layout = ProjectLayout()
        }
        layout.filter.alertsOnTop = defaults.bool(forKey: SettingsStore.alertsOnTopKey)
        layout.filter.showDisabled = defaults.bool(forKey: SettingsStore.showDisabledKey)
        return layout
    }

    /// Persists this layout under `tiltfilePath`'s key. Encoding a value type
    /// built entirely of `Codable` fields cannot practically fail, but the
    /// fallback matches `load`'s "never crash the caller" stance rather than
    /// force-unwrapping through it.
    public func save(tiltfilePath: String, to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(forTiltfilePath: tiltfilePath))
    }
}
