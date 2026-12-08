import SwiftUI
import AppKit
import FulcrumKit

/// The project window's left zone (`ProjectWindow`'s `resourceTree`): a
/// filter field over a three-level tree — root project, group, resource —
/// replacing the old wide `ResourceTableView` (deleted in Task 16).
///
/// The whole point of a tree over the table it replaces: 49 resources
/// collapse to roughly a dozen scannable group rows, and a group's header
/// keeps reporting whether anything under it is broken even while its rows
/// are hidden — see `GroupRow.health(for:)` below. Expand only the group
/// that needs attention. The root row (added alongside per-depth
/// indentation and per-kind icons) extends that same idea one level up: the
/// whole project collapses to one row, and clicking it opens All Logs.
///
/// ## No `Section` — deliberately
///
/// Task 12's original shape put each group's resources in a `Section`, with
/// `GroupRow` as the section's `header`. On macOS, a `List` containing
/// `Section`s is backed by `NSOutlineView`, and each `Section` header renders
/// as an AppKit "group row" — a distinct code path from an ordinary data
/// row. Task 12 already found ONE way to make that path crash-adjacent
/// (collapse/expand toggled on the SAME group repeatedly left its `ForEach`
/// rendering zero rows forever, patched there with a `.id()` keyed on the
/// empty/non-empty transition) but that patch only ever covered a single
/// group flipping between empty and non-empty in place — it does nothing
/// for the outer `ForEach(orderedGroups, id: \.name)` gaining or losing
/// whole `Section`s, which is exactly what filtering does on every
/// keystroke. Task 14 hit the real crash: `SIGSEGV` inside
/// `OutlineListCoordinator.diffRows` → `NSOutlineView rowForItem:` →
/// `-[NSConcreteMapTable objectForKey:]`, reached through
/// `_shouldShowOutlineCellForGroupRow:` / `_frameOfSourceListGroupOutlineCellRow:`
/// — frames that exist ONLY to compute the frame of an AppKit "group row",
/// i.e. only fire when a `Section` header is present. No frame anywhere in
/// that crash belongs to this app; the entire fault is AppKit's own
/// bookkeeping for group rows losing track of a row that the outline view's
/// row-diffing believes still exists.
///
/// The fix removes the precondition instead of chasing the race: this view
/// has no `Section` at all. Every root, header, and resource row lives in
/// ONE flat `ForEach(model.treeRows)`, each with a stable, order-independent
/// identity (`ResourceTreeRow.id`, `FulcrumKit`). Without a `Section`, a
/// group appearing, disappearing, or shrinking (all three are exactly what a
/// filter query does) goes through the ordinary row insert/delete path
/// rather than the group-row path this crash lived in. A future maintainer:
/// do NOT reintroduce `Section` here to get a "free" sticky/floating header
/// back — that is precisely the trade this rewrite makes on purpose.
/// `ResourceTreeShapeTests` enforces this by reading this file's own source.
///
/// ## No `List` either — a second, later trade
///
/// This view originally rendered its flat `ForEach` inside a `List` (with
/// `.listStyle(.sidebar)`), which is what the `Section` discussion above
/// still refers to. `List` on macOS is backed by `NSTableView`, and
/// `NSTableView` allocates every row ITS OWN frame with spacing BETWEEN
/// frames — spacing that belongs to no row, so nothing a row draws (its
/// `TreeIndentGuides` `.background`/`.overlay` included) can ever reach it.
/// `.environment(\.defaultMinListRowHeight, 1)` shrank that gap but could
/// not remove it, so this feature's indent guides stayed visibly segmented
/// at every row boundary no matter what a single row's own drawing did —
/// confirmed by zooming on a selected row after every other fix (guide
/// colour, guide layered above the selection highlight) had already landed
/// and the segmentation was still there. The fix is categorical, the same
/// shape as the `Section` fix above: stop using the container that owns the
/// gap. `ScrollView` + `LazyVStack(spacing: 0)` gives every row a frame
/// that is exactly its content's frame, with adjacent rows flush against
/// each other by construction — there is no inter-row gap for a guide to
/// fail to reach, so per-row guide segments meet exactly without needing a
/// row-height workaround at all.
struct ResourceTreeView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Bindable var model: ProjectModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6 * interfaceScale) {
                TextField("Filter", text: $model.filter.query)
                    .textFieldStyle(.roundedBorder)

                filterOptionsMenu
            }
            .padding(8)

            // Gated on the FILTERED list, not `model.visibleResources`: a
            // query that matches nothing — or a project that has never
            // reported a resource — otherwise drew an empty scroll area with
            // no rows in it, a blank pane with neither content nor any
            // explanation. The shared dashboard this replaced gated its own
            // table the same way (`ResourceTableView`, deleted in Task 16) —
            // this tree never ported that gate when it replaced that table
            // in Task 12, which was this window's one remaining gap next to
            // it.
            //
            // Gated on `visibleGroups`, not `model.treeRows`: the root row
            // makes `treeRows` non-empty unconditionally, so it cannot be
            // this gate's source without hiding the root along with the
            // empty-state message it would otherwise sit above.
            if model.visibleGroups.isEmpty {
                emptyStateView
            } else {
                // `ScrollView` + `LazyVStack(spacing: 0)`, not `List` — see
                // this view's own "No `List` either" doc comment above for
                // why: `List`/`NSTableView` puts inter-row spacing OUTSIDE
                // every row's own frame, which no per-row `.background`/
                // `.overlay` (`TreeIndentGuides` included) can ever paint
                // into. A `LazyVStack` at `spacing: 0` gives adjacent rows
                // flush, touching frames by construction, so a guide drawn
                // to the edge of one row's frame meets the next row's guide
                // exactly — no workaround needed for continuity, in
                // contrast to `List`, which had none that worked.
                //
                // 49 resources is nowhere near where `LazyVStack` laziness
                // would matter — the performance-sensitive scroll surface in
                // this app is the log pane (thousands of lines), not this
                // tree.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Both hoisted deliberately, and this is not
                        // micro-optimisation. `model.markedResources` is
                        // COMPUTED — `rawMarkedResources` intersected with
                        // the visible names, which derives `treeRows` ->
                        // `visibleGroups` -> `filteredResources` ->
                        // `ResourceFilter.apply` over every resource. Read
                        // per row (as `isMarked` was) that ran the entire
                        // tree derivation once per row: ~50 full derivations
                        // per pass on a 49-resource project, which profiling
                        // on the developer's real instance showed at the top
                        // of the main thread. Computed once here it is one.
                        //
                        // Do NOT inline these back into the loop. The
                        // properties are cheap-looking and are not.
                        let rows = model.treeRows
                        let marked = model.markedResources
                        ForEach(rows) { row in
                            switch row {
                            case .root(let displayName, let health):
                                RootRow(
                                    model: model,
                                    displayName: displayName,
                                    health: health,
                                    isCollapsed: model.rootCollapsed,
                                    isSelected: model.selection == .wholeInstance,
                                    toggle: { model.toggleRootCollapse() },
                                    open: { model.selectAllLogs() }
                                )
                            case .group(let group):
                                GroupRow(
                                    model: model,
                                    group: group,
                                    depth: row.depth,
                                    isCollapsed: group.resources.isEmpty,
                                    toggle: { model.toggleCollapse(group.name) }
                                )
                            case .resource(let resource, _):
                                ResourceRow(
                                    model: model,
                                    resource: resource,
                                    depth: row.depth,
                                    isSelected: model.selection == LogScope(resources: [resource.name])!,
                                    isMarked: marked.contains(resource.name)
                                )
                            }
                        }
                    }
                    // A vertical `ScrollView` already proposes its own full
                    // width to a direct `LazyVStack` child (only the
                    // scrolling axis — height — is unconstrained), and each
                    // row's `HStack` fills that via its trailing `Spacer`,
                    // so this is defensive rather than load-bearing: it
                    // guarantees every row's selection highlight and hit
                    // target span the full pane width even if a future row
                    // kind is added without its own `Spacer`, matching what
                    // `List` gave every row for free before.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        // Accept the split view's proposal even when a long row's ideal
        // width is larger, keeping the Filter field and leading tree columns
        // inside the sidebar instead of centering overflowing content.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .interfaceFont()
        .background(Theme.sidebarBackground)
    }

    private var filterOptionsMenu: some View {
        TreeFilterOptionsMenu(model: model)
            .frame(width: 18 * interfaceScale, height: 22 * interfaceScale)
    }

    /// Copy comes from `ProjectModel.emptyState` rather than being decided
    /// here — which of the four cases applies is logic with edge cases worth
    /// testing, and this view is the untestable half. Mirrors
    /// `LogPaneView.emptyStateView(for:)`'s layout (a title over an optional
    /// detail line, centred in the space the content would otherwise fill)
    /// so every empty pane in this window reads as one convention.
    private var emptyStateView: some View {
        VStack(spacing: 6) {
            if let state = model.emptyState {
                Text(state.title)
                    .foregroundStyle(Theme.textSecondary)
                if let detail = state.detail {
                    Text(detail)
                        .interfaceFont(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Depth-based indentation shared by every row kind — root, group, and
/// resource — so a child visibly nests under its parent regardless of kind.
/// Replaces the old fixed `leadingIndent` constant, which derived a single
/// number meant to land a resource's content under a group's own dot: with
/// three levels now (root → group → resource) a fixed constant made every
/// depth start at the same place, which is what read as a flat list instead
/// of a tree.
///
/// `step` is deliberately generous — IntelliJ's project tree, the reference
/// named for this feature, nests a child's icon roughly a full icon-width
/// past its parent's, not by a token few points. 16pt reproduces that at
/// this sidebar's row height: the three depths in play (0/1/2) land at 8,
/// 24, and 40pt, each unmistakably to the right of the last — checked by
/// screenshot at 2x, not just by these numbers on paper.
private enum TreeLayout {
    static let baseIndent: CGFloat = 8
    static let indentStep: CGFloat = 16
    /// `RootRow`/`GroupRow`'s disclosure chevron `frame(width:)` — the single
    /// source both those rows and `guideX(forAncestorDepth:)` read, so an
    /// indent guide is never computed from a chevron width that has quietly
    /// drifted from the chevron it is supposed to run through the middle of.
    static let chevronWidth: CGFloat = 10

    /// Vertical padding inside EVERY row, and the only thing that sets row
    /// height. One constant because all three row kinds must share a rhythm:
    /// they previously used 2pt (resource) against 3pt (root, group), which
    /// is invisible per-row and reads as a stutter down a 49-row tree.
    ///
    /// This must be padding INSIDE a row, never spacing on the enclosing
    /// `LazyVStack`. That stack is at `spacing: 0` precisely so adjacent row
    /// frames touch and each row's indent guide can span its full height —
    /// non-zero stack spacing puts a gap between frames that no per-row
    /// drawing can reach, which is the segmented-guide defect that took four
    /// rounds to eliminate. Height belongs to the row; the gap between rows
    /// must stay exactly zero.
    static let rowVerticalPadding: CGFloat = 5

    static func leading(forDepth depth: Int) -> CGFloat {
        baseIndent + CGFloat(depth) * indentStep
    }

    /// Where an indent guide for an ANCESTOR at `depth` is drawn — the
    /// horizontal centre of that depth's own chevron column, i.e. the same
    /// column a root or group row at that depth uses for its disclosure
    /// triangle. Anchoring on the chevron rather than the icon keeps every
    /// guide's x-position a function of `depth` alone: a resource carries no
    /// chevron, so its own icon sits 16pt (one `indentStep`, exactly the
    /// chevron-plus-spacing gap `RootRow`/`GroupRow` reserve) to the LEFT of
    /// where a chevron-bearing row at the same nominal depth would put its
    /// icon — anchoring guides on the icon column instead would have made a
    /// resource's guide land almost under its own icon rather than trailing
    /// visibly behind it.
    static func guideX(forAncestorDepth depth: Int) -> CGFloat {
        leading(forDepth: depth) + chevronWidth / 2
    }
}

/// IntelliJ-style vertical indent guides: one hairline per ANCESTOR level of
/// a row, not the row's own level — a group under the root draws one, a
/// resource under a group draws two. `ancestorCount` is always the row's own
/// `ResourceTreeRow.depth` (`FulcrumKit`): a row at depth `d` has exactly `d`
/// ancestors, so this reads that one existing number rather than re-deriving
/// depth here — see `ResourceTreeRow`'s own doc comment for why depth lives
/// there and nowhere else.
///
/// Drawn with `Canvas` rather than N separate `Rectangle`s so every guide on
/// a row shares one coordinate space sized to the row's own frame rather
/// than each needing its own explicit height. Attached as the OUTERMOST
/// modifier on `GroupRow`/`ResourceRow` — after the padding — so it is
/// sized to the row's full allocated frame. With `ResourceTreeView`'s
/// `LazyVStack(spacing: 0)` (see that view's own "No `List` either" doc
/// comment), adjacent rows' frames are already flush, so a guide sized to
/// its own row's frame automatically meets the next row's guide with no
/// gap — continuity is a consequence of the container, not something this
/// view has to re-derive per row. Outermost is what matters for that
/// sizing, not `.background` specifically: `GroupRow` (which is never
/// selected) still attaches this via `.background`, but `ResourceRow`
/// attaches it via `.overlay` — see that type's doc comment for why the
/// guide has to be painted ABOVE its own selection highlight rather than
/// behind it, while staying the outermost modifier either way.
private struct TreeIndentGuides: View {
    @Environment(\.interfaceScale) private var interfaceScale
    /// `Theme.separator` — the hairline colour every other divider in this
    /// app uses — turned out to be the wrong choice here for a reason that
    /// only showed up once the guide was moved above the selection
    /// highlight (see `ResourceRow`): `separator` sits at a luminosity
    /// extreme (near-white in light, near-black in dark) that is already
    /// close to `chrome`'s own tone, which is exactly why it reads as a
    /// whisper against an ORDINARY row — but that same closeness makes it
    /// blend into `Theme.focusHighlight` (accent colour at 0.18 opacity
    /// over `chrome`) almost perfectly: the highlighted background shifts
    /// luminosity only slightly from `chrome`, and `separator` doesn't have
    /// enough distance from either to survive that shift. `Theme
    /// .textSecondary` is a genuine midtone in both appearances (measured:
    /// light `#5F6D75`, dark `#8FA0AB`, versus separator's light `#DDE3E7`
    /// / dark `#0D1114`), so blending it in at the same low opacity moves
    /// the resulting pixel a comparable distance from EITHER background —
    /// plain `chrome` or the tinted highlight — instead of only one of
    /// them. Confirmed by screenshot at zoom on a selected row, both
    /// appearances (see this feature's report).
    ///
    /// Opacity stays low enough to still read as a whisper on an ordinary
    /// row — "traceable when you go looking for it, invisible when you're
    /// just reading names" (IntelliJ's own reference tree, named for this
    /// feature, is genuinely barely-there) — while surviving the highlight.
    /// THE NUMBER IS A JUDGEMENT, not a measurement — checked by screenshot
    /// at zoom in both appearances, the same way `Theme.wash(for:)`'s own
    /// opacities are (see that function's doc comment).
    private static let opacity: Double = 0.16

    let ancestorCount: Int

    var body: some View {
        Canvas { context, size in
            for level in 0..<ancestorCount {
                var path = Path()
                let x = TreeLayout.guideX(forAncestorDepth: level) * interfaceScale
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(Theme.textSecondary.opacity(Self.opacity)), lineWidth: 1)
            }
        }
        // Decorative only — must never intercept the click/collapse gestures
        // the row itself relies on.
        .allowsHitTesting(false)
    }
}

/// A row's shape — an SF Symbol tinted by `Theme.color(for:)` (or an
/// equivalent nil-safe fallback) — replacing the identical coloured square
/// every row used to show via `StatusChip`. Per this feature's spec: shape
/// says what a row IS, colour says what STATE it's in. Colour always comes
/// from `Theme.color(for:)` — never a second mapping — see `Theme.swift`'s
/// own doc comment for why a parallel colour source is the "two sources
/// disagree" bug this codebase has shipped before.
private struct TreeRowIcon: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let systemName: String
    let color: Color
    let label: String

    var body: some View {
        Image(systemName: systemName)
            .interfaceFont(size: 12)
            .foregroundStyle(color)
            .frame(width: 16 * interfaceScale, alignment: .center)
            .accessibilityLabel(label)
    }
}

/// SF Symbol per row kind. Shape tells you what a row IS (IntelliJ's
/// convention, named directly in this feature's spec); colour — supplied by
/// each row's own call to `TreeRowIcon`, always via `Theme.color(for:)` —
/// tells you its state. Every symbol here was checked to actually exist
/// (`NSImage(systemSymbolName:)` returning non-nil, not just a plausible-
/// looking name — `Image(systemName:)` renders nothing at all for a typo,
/// silently, the same failure shape `Theme.swift`'s own doc comment warns
/// about for a misspelled colour asset) and read at the sidebar's actual
/// 12pt render size before being picked; see this feature's report for the
/// per-symbol reasoning.
private enum RowGlyph {
    /// The tree's one root row — the project itself. Solid and a level
    /// heavier than `group`'s outline-adjacent `folder.fill`, so the one row
    /// that represents the WHOLE tree reads as the top of it.
    static let root = "cube.fill"
    /// A group header — the folder-family shape IntelliJ (and every other
    /// project tree) uses for "this is a container", per the spec.
    static let group = "folder.fill"

    static func resource(_ kind: ResourceKind) -> String {
        switch kind {
        // A hexagon is the de facto k8s glyph across Lens, k9s, and other
        // Kubernetes tooling (tracing back to the wheel-in-a-hexagon shape
        // of the Kubernetes logo itself) — recognisable shorthand rather
        // than an invented shape.
        case .kubernetes: "hexagon"
        // Docker Compose runs several services from one file — a stack of
        // layers reads as "more than one thing, bundled".
        case .dockerCompose: "square.stack.3d.up"
        // local_resource is, in practice, a shell command.
        case .local: "terminal"
        // An `image` resource builds a container image — a shippable box.
        case .image: "shippingbox"
        // The Tiltfile pseudo-resource is a config/script file.
        case .tiltfile: "doc.text"
        // No spec type tilt reported recognises — an explicitly
        // "unclassified" mark rather than a shape that implies a kind this
        // resource was never confirmed to have.
        case .unknown: "circle.dashed"
        }
    }
}

/// Every tree node's context menu (Task 7) — root, group, and resource
/// alike get the identical two items, differing only in which `scope` "New
/// Log Pane" resolves to. "Open Log Pane for N Resources" is not per-row at
/// all: `ProjectModel.markedResources` is one window-wide set, so which row
/// you happened to right-click never changes what it opens — only whether
/// it is currently enabled.
///
/// Both items stay in the menu, disabled rather than hidden, when they
/// cannot act — a greyed item that names why (the current mark count) beats
/// a menu whose shape changes under you. This is the one place Task 7's
/// brief calls out explicitly: falling back to `.wholeInstance` when
/// `scope` is `nil` (an empty group, `LogScope(resources:)`'s deliberate
/// refusal) would make "New Log Pane" on an empty group silently open a
/// pane over the whole project instead of doing nothing — so this reads
/// `scope` as an `Optional` and disables on `nil` rather than substituting
/// anything for it.
@MainActor
@ViewBuilder
private func logPaneContextMenu(model: ProjectModel, scope: LogScope?) -> some View {
    Button("New Log Pane") {
        guard let scope else { return }
        model.openNewPane(scope)
    }
    .disabled(scope == nil)

    let markedCount = model.markedResources.count
    Button("Open Log Pane for \(markedCount) Resource\(markedCount == 1 ? "" : "s")") {
        guard let markedScope = LogScope(resources: model.markedResources) else { return }
        model.openNewPane(markedScope)
    }
    .disabled(markedCount < 2)
}

/// The tree's one root row: the project's own display name, collapsible
/// like a group, whose click target opens All Logs.
///
/// The chevron is its own `Button`, separate from the row's own
/// `.onTapGesture`, on purpose — the root's PRIMARY click action is "open
/// All Logs" (this feature's spec), not "toggle collapse" the way a plain
/// `GroupRow`-style whole-row button would make it. A `Button` consumes taps
/// within its own frame before a sibling's `.onTapGesture` ever sees them,
/// so clicking the chevron toggles collapse without also opening All Logs,
/// while clicking anywhere else in the row opens All Logs without also
/// toggling collapse.
private struct RootRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let model: ProjectModel
    let displayName: String
    let health: ResourceHealth?
    let isCollapsed: Bool
    let isSelected: Bool
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6 * interfaceScale) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .interfaceFont(size: 9, weight: .semibold)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: TreeLayout.chevronWidth * interfaceScale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            TreeRowIcon(
                systemName: RowGlyph.root,
                color: health.map(Theme.color(for:)) ?? Theme.unknown,
                label: health?.label ?? "no resources"
            )

            Text(displayName)
                .interfaceFont(size: 12, weight: .semibold)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)
        }
        // Same "padding inside, background outside" ordering as `ResourceRow`
        // below — see that type's doc comment for why: the highlight must
        // span the row's full width while only the CONTENT indents.
        .padding(EdgeInsets(top: TreeLayout.rowVerticalPadding * interfaceScale, leading: TreeLayout.leading(forDepth: 0) * interfaceScale, bottom: TreeLayout.rowVerticalPadding * interfaceScale, trailing: 8))
        .background(isSelected ? Theme.focusHighlight : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        // Row-level VoiceOver traversal. `List` supplied this for free via
        // NSTableView's row semantics; `LazyVStack` does not, so moving off
        // `List` to fix the segmented indent guides silently cost it. The
        // guide overlay carries no label and is already `allowsHitTesting`
        // false, so combining children yields exactly the row's own content.
        // Keep both modifiers: the menu supplies pane actions, while the
        // combined element makes VoiceOver traverse one complete row.
        // This order alone did not fix the parked marked-only outline;
        // see docs/superpowers/specs/2026-08-18-fulcrum-marked-row-border.md.
        // The root's scope is always whole-instance — never `nil` — so its
        // "New Log Pane" item is never disabled, unlike a group's.
        .contextMenu { logPaneContextMenu(model: model, scope: .wholeInstance) }
        .accessibilityElement(children: .combine)
    }
}

/// One group's header: a disclosure chevron, a shape for what it is (a
/// folder — a container), coloured by its worst health, and the group's
/// name. The whole row toggles collapse, matching `ResourceTableView`'s
/// `GroupHeaderRow` — a bigger hit target than the chevron alone.
private struct GroupRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let model: ProjectModel
    let group: ResourceGroup
    let depth: Int
    let isCollapsed: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6 * interfaceScale) {
                Image(systemName: "chevron.right")
                    .interfaceFont(size: 9, weight: .semibold)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: TreeLayout.chevronWidth * interfaceScale)

                TreeRowIcon(
                    systemName: RowGlyph.group,
                    color: Self.health(for: group.summary).map(Theme.color(for:)) ?? Theme.unknown,
                    label: Self.label(for: group.summary)
                )

                Text(group.name ?? "(Tiltfile)")
                    .interfaceFont(size: 12, weight: .medium)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 8)
            }
            .padding(.vertical, TreeLayout.rowVerticalPadding * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(EdgeInsets(top: 0, leading: TreeLayout.leading(forDepth: depth) * interfaceScale, bottom: 0, trailing: 8))
        // Outermost — see `TreeIndentGuides`'s own doc comment for why this
        // must be the LAST modifier: it needs the row's full allocated
        // frame, not just the button's padded content.
        .background(TreeIndentGuides(ancestorCount: depth))
        // Row-level VoiceOver traversal. `List` supplied this for free via
        // NSTableView's row semantics; `LazyVStack` does not, so moving off
        // `List` to fix the segmented indent guides silently cost it. The
        // guide overlay carries no label and is already `allowsHitTesting`
        // false, so combining children yields exactly the row's own content.
        // Keep both modifiers: the menu supplies pane actions, while the
        // combined element makes VoiceOver traverse one complete row.
        // This order alone did not fix the parked marked-only outline;
        // see docs/superpowers/specs/2026-08-18-fulcrum-marked-row-border.md.
        // `model.scope(forGroup:)`, not `group.resources` — see that
        // function's own doc comment for why a COLLAPSED group's own
        // `resources` (deliberately emptied for display) would be the wrong
        // thing to build a scope from.
        .contextMenu { logPaneContextMenu(model: model, scope: model.scope(forGroup: group.name)) }
        .accessibilityElement(children: .combine)
    }

    /// The single icon a collapsed group shows in place of its member rows —
    /// this is the entire reason a header stays trustworthy while collapsed.
    ///
    /// Reads ONLY `group.summary` — never `group.resources` — because a
    /// collapsed group's `resources` has been emptied by
    /// `ResourceGroup.collapsed(from:)` while `summary` alone keeps carrying
    /// the true pre-collapse counts. Worst wins, in the same order
    /// `ResourceHealth` itself is `Comparable` by: an error anywhere beats a
    /// pending anywhere beats "at least one healthy" beats "everything
    /// disabled". This is a pure per-render derivation from the one
    /// `ResourceSummary` `summary` already is — not a second stored rollup,
    /// and not a recomputation over resources that could disagree with it.
    static func health(for summary: ResourceSummary) -> ResourceHealth? {
        if summary.error > 0 { return .error }
        if summary.pending > 0 { return .pending }
        if summary.healthy > 0 { return .ok }
        if summary.disabled > 0 { return .disabled }
        return nil
    }

    private static func label(for summary: ResourceSummary) -> String {
        "\(summary.healthy) of \(summary.total) healthy"
    }
}

/// One resource row: a shape for its `ResourceKind`, coloured by its own
/// health, and a name — highlighted when it is `model.selection`.
///
/// Selection has exactly one owner — `ProjectModel.selection`, derived from
/// the active tab — so this row never holds its own idea of "am I selected".
/// A `List(selection:)` binding to local `@State` is exactly the shape that
/// let a throwaway spike of this shell highlight one resource in the tree
/// while the tab strip and inspector showed another; see
/// `ProjectModel.selection`'s doc comment.
///
/// ## Explicit, depth-based indent — restored, not inherited
///
/// While `group.resources` sat inside a `Section`, `List`'s automatic
/// outline nesting indented every child row under its header for free. This
/// file's own doc comment explains why `Section` is gone (the filter
/// `SIGSEGV`); removing it also removed that free indent. `TreeLayout`
/// restores it explicitly, as a function of `depth` rather than a fixed
/// constant — see that type's own doc comment for why a constant stopped
/// being enough the moment a third level (the root) existed.
private struct ResourceRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let model: ProjectModel
    let resource: Resource
    let depth: Int
    let isSelected: Bool
    /// `model.markedResources.contains(resource.name)` — Task 7's
    /// multi-select, a different question from `isSelected`; see
    /// `ProjectModel.markedResources`'s own doc comment and `Theme
    /// .markHighlight`'s for why the two need visibly distinct treatments
    /// rather than sharing one highlight.
    let isMarked: Bool

    var body: some View {
        HStack(spacing: 8 * interfaceScale) {
            TreeRowIcon(
                systemName: RowGlyph.resource(resource.kind),
                color: Theme.color(for: resource.health),
                label: resource.statusLabel
            )
            Text(resource.name)
                .interfaceFont(size: 12)
                .foregroundStyle(resource.isDisabled ? Theme.textSecondary : Theme.textPrimary)
                .lineLimit(1)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Spacer()
        }
        // Leading/trailing here (rather than a uniform `.padding(.horizontal:)`)
        // is what creates the indent — asymmetric on purpose, matching
        // `GroupRow`'s 8pt trailing-equivalent (its `Spacer(minLength: 8)`)
        // while starting further right, at a depth-dependent point. Applied
        // BEFORE `.background` below, so the padding is inside the
        // highlighted frame: a selected row's highlight still spans the
        // row's full width (matching `GroupRow`'s own full-width hit
        // target), with only the CONTENT indented — not a highlight
        // rectangle that itself starts indented, which would read as a gap
        // rather than as hierarchy.
        .padding(EdgeInsets(top: TreeLayout.rowVerticalPadding * interfaceScale, leading: TreeLayout.leading(forDepth: depth) * interfaceScale, bottom: TreeLayout.rowVerticalPadding * interfaceScale, trailing: 8))
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 4).fill(Theme.focusHighlight)
            }
        }
        // Mark the full rectangle: clipping every marked row to rounded
        // corners cuts notches between adjacent rows. With zero stack
        // spacing these fills meet as one block, beneath the active tint.
        .background(isMarked ? Theme.markHighlight : Color.clear)
        .contentShape(Rectangle())
        // Both attached to the same row rather than routed through
        // `List(selection:)`: SwiftUI resolves a double-tap ahead of a
        // single-tap on the same view, so a double click fires the pin
        // action (and not also the single-click handler) while a lone click
        // fires only that.
        .onTapGesture(count: 2) { model.select(resource: resource.name, pinned: true) }
        .onTapGesture(count: 1, perform: handleSingleClick)
        // Outermost, and `.overlay` rather than `.background` — a real
        // regression found by zooming in on a selected row: the selection
        // highlight above is itself a `.background`, and a SECOND
        // `.background` attached after it (as this used to be) composites
        // BEHIND that first one, i.e. behind the highlight fill, so the
        // guide vanished under every row's own selection colour. `.overlay`
        // in this same outermost position paints above the already-composed
        // row (content, highlight, gestures) while still being sized
        // to that row's full frame the same way `.background` would be — so
        // it keeps spanning the complete allocated height while no longer
        // being occluded by `Theme.focusHighlight`. Confirmed by screenshot
        // at zoom: the guide now runs unbroken through a selected row
        // instead of gapping at exactly the highlighted one.
        .overlay(TreeIndentGuides(ancestorCount: depth))
        // Row-level VoiceOver traversal. `List` supplied this for free via
        // NSTableView's row semantics; `LazyVStack` does not, so moving off
        // `List` to fix the segmented indent guides silently cost it. The
        // guide overlay carries no label and is already `allowsHitTesting`
        // false, so combining children yields exactly the row's own content.
        .contextMenu {
            logPaneContextMenu(model: model, scope: LogScope(resources: [resource.name]))
        }
        // Keep both modifiers: the menu supplies pane actions, while the
        // combined element makes VoiceOver traverse one complete row.
        // This order alone did not fix the parked marked-only outline;
        // see docs/superpowers/specs/2026-08-18-fulcrum-marked-row-border.md.
        .accessibilityElement(children: .combine)
    }

    /// A plain click's three-way split, keyed on which modifier key (if any)
    /// is down at the moment the click resolves — read from `NSEvent
    /// .modifierFlags` (the live hardware state) rather than anything
    /// SwiftUI's plain `onTapGesture` hands back, since it hands back
    /// nothing: macOS `onTapGesture` carries no modifier information of its
    /// own to switch on.
    ///
    /// - ⌘: `toggleMark` only — opens nothing, per the spec's "Interaction
    ///   rules".
    /// - ⇧: `extendMarks(to:)` only — same.
    /// - neither: today's behaviour (open the preview pane) PLUS `markOnly`,
    ///   so a plain click always leaves the marks as exactly the row it just
    ///   opened, never a stale multi-mark from an earlier ⌘/⇧ run.
    private func handleSingleClick() {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            model.toggleMark(resource.name)
        } else if flags.contains(.shift) {
            model.extendMarks(to: resource.name)
        } else {
            model.markOnly(resource.name)
            model.select(resource: resource.name, pinned: false)
        }
    }
}

/// SwiftUI's macOS Menu keeps the system menu font even with a custom font
/// on its content. Use NSMenu.font for this app-owned menu, just as the
/// status-item menu does. The same interface environment sizes its button.
private struct TreeFilterOptionsMenu: NSViewRepresentable {
    @Environment(\.interfaceScale) private var scale
    let model: ProjectModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(image: NSImage(), target: context.coordinator,
                              action: #selector(Coordinator.openMenu(_:)))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("Filter options")
        button.toolTip = "Filter options"
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.model = model
        context.coordinator.scale = scale
        let active = model.filter.showDisabled || model.filter.alertsOnTop
        button.image = NSImage(systemSymbolName: active
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
            accessibilityDescription: "Filter options")?
            .withSymbolConfiguration(.init(pointSize: 13 * scale, weight: .regular))
        button.contentTintColor = active ? .controlAccentColor : .secondaryLabelColor
    }

    @MainActor final class Coordinator: NSObject {
        var model: ProjectModel
        var scale: Double = 1
        init(model: ProjectModel) { self.model = model }

        @objc func openMenu(_ sender: NSButton) {
            let menu = NSMenu()
            menu.font = .menuFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize * scale)
            for (title, action, checked) in [
                ("Show Disabled Resources", #selector(toggleDisabled), model.filter.showDisabled),
                ("Alerts on Top", #selector(toggleAlerts), model.filter.alertsOnTop)
            ] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.state = checked ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
        }
        @objc func toggleDisabled() { model.filter.showDisabled.toggle() }
        @objc func toggleAlerts() { model.filter.alertsOnTop.toggle() }
    }
}
