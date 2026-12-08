import Foundation
import Observation

/// The tab strip for one project window: zero or more `LogTab`s, each
/// scoped to a `LogScope` (the whole instance, one resource, or several),
/// following VSCode's preview/pinned model — a single-click open reuses one
/// "preview" slot instead of piling up a tab per click, while a pinned open
/// (double-click, explicit pin, or `openNewPane(_:)`) gets a tab of its own.
///
/// `TabSet` starts with one whole-instance tab, but that tab is not special:
/// it closes exactly like any other (`close(_:)` has no case for it), and a
/// closed strip can genuinely end up with zero tabs — see `close(_:)` and
/// `closeAll()`'s doc comments for how `activeID` behaves when that happens.
///
/// This type owns tab collection and lifecycle only. It does not own log
/// content (Task 3's reference-counted buffers) or rendering (the tab
/// strip's view), and it does not reach into `ProjectModel` — that stays the
/// single selection owner, so this remains independently constructible and
/// testable.
@Observable
@MainActor
public final class TabSet {
    public private(set) var tabs: [LogTab]
    /// `nil` exactly when `tabs` is empty — there is nothing to name as
    /// active. Every mutator that can empty `tabs` (`close(_:)` and, through
    /// it, `closeOthers`/`closeToTheRight`/`closeAll`) is responsible for
    /// setting this to `nil` in that case; every other mutator that touches
    /// `tabs` leaves this naming an existing tab.
    public private(set) var activeID: LogTab.ID?

    public init() {
        let initial = LogTab(scope: .wholeInstance, isPreview: false)
        self.tabs = [initial]
        self.activeID = initial.id
    }

    /// Opens `scope`, reusing an existing tab for it if one is already open.
    ///
    /// Resolution order:
    /// 1. An existing tab for `scope` wins outright — pinned in place if
    ///    `pinned` is true, then activated. Never creates a duplicate tab
    ///    for a scope already open. This is what a click on a tree row
    ///    does; for a request that must always produce a new pane even when
    ///    one already exists for `scope`, see `openNewPane(_:)`.
    /// 2. Otherwise, if `pinned`, a new pinned tab is appended.
    /// 3. Otherwise, the current preview tab (if any) is replaced in place
    ///    by a new preview tab for `scope`; if there is no preview tab, one
    ///    is appended. This is what keeps a strip of single-clicks from
    ///    growing per click.
    public func open(_ scope: LogScope, pinned: Bool) {
        if let index = tabs.firstIndex(where: { $0.scope == scope }) {
            if pinned {
                tabs[index].isPreview = false
            }
            activeID = tabs[index].id
            return
        }

        if pinned {
            let tab = LogTab(scope: scope, isPreview: false)
            tabs.append(tab)
            activeID = tab.id
            return
        }

        let tab = LogTab(scope: scope, isPreview: true)
        if let previewIndex = tabs.firstIndex(where: { $0.isPreview }) {
            tabs[previewIndex] = tab
        } else {
            tabs.append(tab)
        }
        activeID = tab.id
    }

    /// Always appends a new, pinned tab for `scope` and activates it — even
    /// when a tab for `scope` is already open. This is the explicit "New Log
    /// Pane" request: unlike `open(_:pinned:)`, it never reuses an existing
    /// tab, so two tabs on the same scope can coexist deliberately. Pinned
    /// from birth, so a pane created this way never occupies the preview
    /// slot the next ordinary click would replace.
    public func openNewPane(_ scope: LogScope) {
        let tab = LogTab(scope: scope, isPreview: false)
        tabs.append(tab)
        activeID = tab.id
    }

    /// Appends a tab exactly as a `TabSnapshot` recorded it — same
    /// always-append shape as `openNewPane(_:)`, but preserving whichever
    /// `isPreview` the snapshot carries rather than forcing pinned.
    ///
    /// Restoring a persisted layout must go through this, not
    /// `open(_:pinned:)`: `open` treats a scope already present among the
    /// tabs restored so far as "already open, reuse it" — exactly the
    /// behaviour that would silently collapse two persisted panes on the
    /// same scope back into one. Each entry in `ProjectLayout.openTabs`
    /// already represents a genuinely distinct pane the user had open, so
    /// restoring it must always add a tab, never merge.
    public func restoreTab(_ scope: LogScope, isPreview: Bool) {
        let tab = LogTab(scope: scope, isPreview: isPreview)
        tabs.append(tab)
        activeID = tab.id
    }

    /// Closes the tab identified by `id`. A no-op for an unknown id. Every
    /// tab is closable, including a whole-instance tab.
    ///
    /// If the closed tab was active, activates its left neighbour (Xcode and
    /// VSCode's convention) — or, if that was the last tab, leaves
    /// `activeID` `nil`: the strip is genuinely empty now, and there is no
    /// neighbour to fall back to. Closing a non-active tab leaves `activeID`
    /// untouched.
    public func close(_ id: LogTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = activeID == id
        tabs.remove(at: index)

        guard wasActive else { return }
        guard !tabs.isEmpty else {
            activeID = nil
            return
        }
        let neighborIndex = max(0, index - 1)
        activeID = tabs[neighborIndex].id
    }

    /// Activates the tab identified by `id`. A no-op if `id` is not a
    /// currently open tab.
    public func activate(_ id: LogTab.ID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeID = id
    }

    /// Moves a pane to its final zero-based position without changing its
    /// identity, preview state or selection. Invalid requests are no-ops.
    public func move(_ id: LogTab.ID, to index: Int) {
        guard tabs.indices.contains(index),
              let source = tabs.firstIndex(where: { $0.id == id }),
              source != index else { return }
        let tab = tabs.remove(at: source)
        tabs.insert(tab, at: index)
    }

    /// Closes every tab except `id` — the tab strip's "Close Others". A
    /// no-op for an unknown id.
    ///
    /// Closes through `close(_:)` one at a time, left to right, rather than
    /// reimplementing its "closing the active tab activates its left
    /// neighbour" rule — that keeps `activeID` valid throughout, and at the
    /// end, exactly the same way a chain of individual closes would.
    public func closeOthers(_ id: LogTab.ID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        let idsToClose = tabs.filter { $0.id != id }.map(\.id)
        for closeID in idsToClose { close(closeID) }
    }

    /// Closes every tab positioned after `id` — the tab strip's "Close to
    /// the Right". A no-op for an unknown id or when `id` is already the
    /// rightmost tab.
    ///
    /// Same left-to-right `close(_:)` loop as `closeOthers(_:)`, for the same
    /// reason — see that method's doc comment.
    public func closeToTheRight(_ id: LogTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let idsToClose = tabs[(index + 1)...].map(\.id)
        for closeID in idsToClose { close(closeID) }
    }

    /// Closes every tab — the tab strip's "Close All". Unlike before there
    /// is no permanent tab left standing: this can leave `tabs` completely
    /// empty and `activeID` `nil`, which is a legitimate state a caller must
    /// render deliberately (a legible empty state pointing at the tree's
    /// root row, which opens a fresh whole-instance pane), not a blank void.
    ///
    /// Same left-to-right `close(_:)` loop as `closeOthers(_:)`, for the same
    /// reason — see that method's doc comment.
    /// Replaces the strip with a persisted set of panes, or leaves the
    /// starter tab alone when there is nothing to restore.
    ///
    /// **The empty case is the whole reason this is one method rather than a
    /// `closeAll()` at a call site followed by a loop.** `openTabs` is empty
    /// in two entirely ordinary situations — a brand-new project, and the
    /// decode fallback when a layout written by an older build cannot be
    /// read. A caller that clears first and then restores nothing leaves
    /// `tabs == []` and `activeID == nil`, so the window opens with **no
    /// panes at all**: not "reset to the default pane", which is what the
    /// fallback exists to give, but empty. That shipped once and no test
    /// caught it, because every test seeded snapshots.
    ///
    /// Restoring uses `restoreTab(_:isPreview:)` rather than
    /// `open(_:pinned:)`: `open` reuses a tab already showing that scope,
    /// which would silently collapse two persisted duplicates
    /// (`openNewPane`'s, saved and reloaded) back into one.
    public func restore(from snapshots: [(scope: LogScope, isPreview: Bool)]) {
        guard !snapshots.isEmpty else { return }
        closeAll()
        for snapshot in snapshots {
            restoreTab(snapshot.scope, isPreview: snapshot.isPreview)
        }
    }

    public func closeAll() {
        let idsToClose = tabs.map(\.id)
        for closeID in idsToClose { close(closeID) }
    }

    /// Converts the tab identified by `id` from preview to pinned — the tab
    /// strip's "Keep Open". A true no-op — `tabs` and `activeID` both left
    /// untouched — for an unknown id or a tab that is already pinned
    /// (`isPreview == false`), matching "no-op if already pinned" rather
    /// than merely leaving `isPreview` unchanged while still activating it.
    ///
    /// Delegates to `open(_:pinned:)` rather than duplicating its "pin an
    /// already-open scope in place" branch — which also activates the tab,
    /// the same side effect a fresh pinned `open(_:pinned:)` call has.
    public func pin(_ id: LogTab.ID) {
        guard let tab = tabs.first(where: { $0.id == id }), tab.isPreview else { return }
        open(tab.scope, pinned: true)
    }

    /// Marks every tab's `isAvailable` against the project's current
    /// resource list.
    ///
    /// A whole-instance tab is never touched — it has no named resource to
    /// lose and is always available. A resource-scoped tab is unavailable
    /// only when NONE of its resources are in `availableResources`: a tab
    /// scoped to `{a, b}` where only `b` vanished still has `a` to show, so
    /// it stays available. Only a scope whose every resource is gone goes
    /// inert.
    ///
    /// Never removes, reorders, or otherwise touches a tab: an unavailable
    /// scope's tab stays exactly where it is, at whatever position the user
    /// built, and stays open — the logs explaining why it vanished are the
    /// most valuable thing on screen at exactly that moment. If the
    /// currently active tab's scope loses every resource, it stays active;
    /// nothing here reassigns `activeID`.
    public func reconcile(availableResources: Set<String>) {
        for index in tabs.indices {
            let scope = tabs[index].scope
            guard !scope.isWholeInstance else { continue }
            tabs[index].isAvailable = !scope.resourceNames.isDisjoint(with: availableResources)
        }
    }
}
