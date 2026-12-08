import SwiftUI
import FulcrumKit

/// `HH:mm:ss`, local time — shared with `LogFilterBarView`'s Copy action so
/// what's copied matches what's on screen.
enum LogTimeFormat {
    static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

/// The log pane: `LogFilterBarView` above a scrolling, auto-following list of
/// the pane's rows.
///
/// Owns none of the streaming or filtering logic — that's all
/// `LogPaneModel`, in `FulcrumKit`, where it's tested. This view is the
/// "untestable half" `ResourceTreeView`'s own doc comment describes: layout,
/// `AttributedString` colouring, and the scroll-position plumbing that feeds
/// `LogPaneModel.scrollPositionChanged(isAtBottom:)`.
///
/// Takes a `LogPaneModel` DIRECTLY (Task 14) rather than reaching through
/// `DashboardModel` the way it did through Task 13 — the same pane rendering
/// had two callers with two different sources for one, until Task 16 deleted
/// the first: the shared dashboard's single dashboard-wide `dashboard.logPane`
/// (`DashboardWindow`, deleted in Task 16), and each project window's
/// per-tab `LogRouter.pane(for:)` (`TabContentView`), which has no
/// `DashboardModel` at all and is this view's only caller now.
/// `healthByName`/`selectedResourceName`/`clearSelectedResource` are the
/// three other things the old signature pulled off `dashboard` — handed in
/// separately so this view never depended on which caller it was, which is
/// exactly what let it outlive the first one.
///
/// What did NOT move, back when both callers existed: the "point this pane
/// at an instance and keep it there" (`LogPaneModel.follow(_:)`) and "apply
/// the live scrollback setting" triggers. Both were dashboard-only concepts —
/// a router-fed pane never calls `follow(_:)` at all (see `LogRouter`'s own
/// doc comment: there is no per-pane stream to follow, only the one
/// per-project stream the router demultiplexes) — so they stayed exactly
/// where they were `.onChange`s firing, one level up in `DashboardWindow.logPane`,
/// which was their only caller. Both were deleted along with that file in
/// Task 16, not carried anywhere else — nothing left calls `follow(_:)` in
/// production; see that task's report.
struct LogPaneView: View {
    @Bindable var pane: LogPaneModel
    let settings: SettingsStore
    /// Per-line resource health for the border colour —
    /// `ProjectModel.resourceHealthByName`, the only owner of this pane's
    /// resource list left after Task 16 retired `DashboardModel`. That
    /// property's own doc comment explains why this must be computed fresh
    /// by the caller on every access rather than cached here.
    let healthByName: [String: ResourceHealth]
    /// The shared dashboard's "scoped to one resource" chip
    /// (`DashboardModel.selectedResourceName`, retired along with that type
    /// in Task 16) — `nil` wherever that concept does not apply, which as of
    /// Task 14 was every router-fed pane (`TabContentView`) and, after Task
    /// 16, is every remaining caller: a resource tab is already scoped to
    /// its own resource by construction (`LogRouter.ingest(_:)`), not by
    /// `LogPaneModel.filter.resource`, so there is nothing here for a "Show
    /// all resources" chip to mean.
    let selectedResourceName: String?
    /// Forwarded to `LogFilterBarView`'s "Show all resources" button. Never
    /// called wherever `selectedResourceName` is `nil` — see that
    /// parameter's own doc comment.
    let clearSelectedResource: () -> Void

    /// The sentinel row's stable id — `LazyVStack`'s trailing marker, both
    /// what `scrollTo` targets and what `onAppear`/`onDisappear` watch to
    /// decide whether the visible region currently includes the bottom.
    private static let bottomID = "log-pane-bottom"

    /// Measured width of the log content area, updated once at the pane level
    /// via `.onGeometryChange` (never per row). Defaults to the 900x600 window's
    /// log pane width so the first frame lays out compactly before geometry
    /// reports.
    @State private var paneWidth: CGFloat = LogColumnLayout.defaultPaneWidth

    var body: some View {
        // Read once per render pass here, not once per row inside
        // `LogLineRow`/`LogBlockRow` below — the caller's `resourceHealthByName`
        // (`ProjectModel`'s, the only one left after Task 16) reduces its
        // resource list fresh on every access (deliberately, so it's never
        // stale; see that type's doc comment), so building it once keeps this
        // pass O(resources + lines) rather than O(resources × lines), and lets
        // `LogColumnLayout` size the Resource column from the same O(resources)
        // snapshot without ever walking `pane.rows`. This read is also what
        // makes the border colour live: it subscribes this view's body to the
        // same `@Observable` resource list the caller itself reads, so a
        // resource's health changing re-renders this pane with no explicit
        // refresh call anywhere.
        let healthByName = self.healthByName
        let layout = LogColumnLayout.compute(
            paneWidth: Double(paneWidth),
            scope: pane.scope,
            filteredResource: pane.filter.resource ?? selectedResourceName,
            resourceNames: healthByName.keys,
            textSize: settings.logTextSize
        )
        VStack(spacing: 0) {
            LogFilterBarView(pane: pane, selectedResourceName: selectedResourceName, clearSelectedResource: clearSelectedResource)
            LogColumnHeaderView(layout: layout)
            if let message = pane.droppedLinesMessage {
                banner(systemImage: "xmark.bin", text: message)
            }
            if let error = pane.streamError {
                banner(systemImage: "exclamationmark.triangle", text: "Log stream ended: \(error)")
            }
            HStack(spacing: 0) {
                content(layout: layout, healthByName: healthByName)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width.rounded(.down)
                    } action: { newWidth in
                        if newWidth > 0, newWidth != paneWidth {
                            paneWidth = newWidth
                        }
                    }
                // Task 6: the detail-pane presentation. Gated on the
                // SETTING here, in the view — `LogPaneModel` itself has no
                // notion of `.inline` vs `.detailPane` (see
                // `LogPaneModel.focusedBlockID`'s doc comment) — so flipping
                // this back to `.inline` just stops drawing the panel;
                // `pane.focusedBlock`/`expandedBlockIDs` are untouched, and
                // the same block reappears expanded inline.
                if settings.jsonPresentation == .detailPane, let block = pane.focusedBlock {
                    JSONDetailPane(block: block) { pane.closeDetailPane() }
                }
            }
        }
        .environment(\.logTextSize, settings.logTextSize)
        .font(settings.logTextSize.captionFont)
        .background(logBackground)
        // `.preferredColorScheme` here is scoped to just this pane's subtree,
        // not the window root `ProjectWindow` sets one on — this is the one
        // place Fulcrum
        // intentionally overrides System/Light mode locally, which is what
        // lets `logPaneAppearance == .alwaysDark` keep the pane's terminal
        // look regardless of the app's own appearance, by resolving every
        // `Color(.resource)` used inside it — the ANSI roles included —
        // through their existing dark variant instead of needing a second,
        // pane-only set of assets.
        .preferredColorScheme(settings.logPaneAppearance == .alwaysDark ? .dark : nil)
    }

    private var logBackground: Color {
        settings.logPaneAppearance == .alwaysDark ? Color(.chrome) : Theme.surface
    }

    @ViewBuilder
    private func banner(systemImage: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(text)
        }
        .font(settings.logTextSize.smallFont)
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }

    /// Branches on `pane.emptyState` — the DECISION, made and tested in
    /// `LogPaneModel` — rather than this view inferring "nothing to show"
    /// from `pane.rows.isEmpty` and then guessing why. `@ViewBuilder`, not
    /// `AnyView`: both branches read `pane.rows` at most once each (the
    /// `emptyState` check itself, and `logList`'s `ForEach`), so this adds no
    /// second pass over the cached rows — see `LogPaneModel.rows`'s own doc
    /// comment on why a second recompute per render is exactly what must not
    /// happen here.
    @ViewBuilder
    private func content(
        layout: LogColumnLayout,
        healthByName: [String: ResourceHealth]
    ) -> some View {
        if let state = pane.emptyState {
            emptyStateView(for: state)
        } else {
            logList(layout: layout, healthByName: healthByName)
        }
    }

    private func logList(
        layout: LogColumnLayout,
        healthByName: [String: ResourceHealth]
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // `pane.rows` — `JSONBlock.detect(in:)` + filtering, cached
                // on the model — rather than `pane.filteredLines`: this is
                // what turns a run of `_aws` blobs into collapsible block
                // rows instead of a wall of wrapped raw text. Ordinary lines
                // still render exactly as `LogLineRow` always has.
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(pane.rows) { scored in
                        LogRowView(
                            row: scored.row,
                            // Read off the row, never recomputed here.
                            // `SeverityScanner` runs once per line snapshot
                            // inside `LogPaneModel`'s cached derivation (see
                            // `ScoredRow`); calling it from a `body` would put
                            // a whole-buffer scan back into every render.
                            severity: scored.severity,
                            health: health(for: scored.row, in: healthByName),
                            layout: layout,
                            pane: pane,
                            settings: settings
                        )
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                        // Standard "am I scrolled to the bottom" technique for
                        // a `ScrollView` + `LazyVStack` on a macOS-14 floor —
                        // `onScrollGeometryChange` (the more direct API) needs
                        // macOS 15. A trailing sentinel appearing/disappearing
                        // from the visible region is the same signal this
                        // app's own "load more" affordances would use.
                        .onAppear { pane.scrollPositionChanged(isAtBottom: true) }
                        .onDisappear { pane.scrollPositionChanged(isAtBottom: false) }
                }
                .padding(.horizontal, LogColumnLayout.horizontalPadding)
                .padding(.vertical, 4)
                .font(settings.logTextSize.font)
            }
            .textSelection(.enabled)
            .onChange(of: pane.rows.count) { _, _ in
                guard pane.isFollowing else { return }
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
            // "Jump to next error", driven from the filter bar — which has no
            // `ScrollViewProxy` of its own, so the model carries the target
            // and this is where it becomes a scroll.
            //
            // Watches the GENERATION, not `focusedErrorID`: with one failing
            // row on screen every jump wraps back onto the same id, so the id
            // never changes and an `onChange` on it would scroll once and then
            // sit dead while the user kept clicking. See
            // `LogPaneModel.errorJumpGeneration`.
            .onChange(of: pane.errorJumpGeneration) { _, _ in
                guard let target = pane.focusedErrorID else { return }
                withAnimation { proxy.scrollTo(target, anchor: .center) }
            }
            .onAppear {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
            .overlay(alignment: .bottomTrailing) {
                if !pane.isFollowing {
                    jumpToLatestButton(proxy: proxy)
                }
            }
        }
    }

    /// Turns `state` — the typed DECISION `LogPaneModel.emptyState` already
    /// made — into the copy the user reads. This is the "untestable half"
    /// (see this file's own doc comment): which CASE applies is tested
    /// exhaustively in `LogPaneModelTests`; this switch only ever picks
    /// wording for a case that has already been decided, never re-derives
    /// one from `pane`'s booleans itself.
    ///
    /// Mirrors `ResourceTreeView.emptyStateView`'s layout (a title over an
    /// optional detail line, centred in the space the content would
    /// otherwise fill) — the same class of gap, the same look, so the two
    /// panes read as one app's convention rather than two.
    private func emptyStateView(for state: LogPaneModel.EmptyState) -> some View {
        VStack(spacing: 6) {
            Text(title(for: state))
                .foregroundStyle(Theme.textSecondary)
            if let detail = detail(for: state) {
                Text(detail)
                    .font(settings.logTextSize.captionFont)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func title(for state: LogPaneModel.EmptyState) -> String {
        switch state {
        case .notFollowing: "Not following any instance"
        case .waitingForLines: "Waiting for logs…"
        case .streamEndedWithNoLines: "No lines were produced"
        case .filteredOut: "No lines match the current filter"
        }
    }

    private func detail(for state: LogPaneModel.EmptyState) -> String? {
        switch state {
        case .notFollowing:
            return "Select a running project to see its logs."
        case .waitingForLines:
            return "Connected — lines will appear as they arrive."
        case .streamEndedWithNoLines:
            // Deliberately does not repeat `pane.streamError`'s text — that
            // already has its own banner above (see `body`'s `banner(...)`
            // call for it) — and deliberately does not claim a failure when
            // there wasn't one: a clean `finish()` with nothing produced
            // reaches this exact case too.
            return "The stream ended before producing any output."
        case .filteredOut(let cause):
            return filteredOutDetail(cause)
        }
    }

    /// Builds the `.filteredOut` detail dynamically from `cause` — every
    /// active control gets named, and the way out offered matches only the
    /// control(s) actually responsible, so a scope-and-query combination
    /// (the case the model's own tests call out as the trap) never reads as
    /// blaming just one of the two.
    private func filteredOutDetail(_ cause: LogPaneModel.FilterCause) -> String {
        var reasons: [String] = []
        var waysOut: [String] = []

        if cause.contains(.resourceScope) {
            let name = selectedResourceName ?? "the selected resource"
            reasons.append("the resource scope (“\(name)”)")
            waysOut.append("“Show all resources”")
        }
        if cause.contains(.textQuery) {
            reasons.append("the search query")
            waysOut.append("the search field")
        }
        if cause.contains(.source) {
            reasons.append("the source filter")
            waysOut.append("“Clear”")
        }
        if cause.contains(.errorsOnly) {
            reasons.append("“Errors only”")
            waysOut.append("the “Errors only” checkbox")
        }

        let reasonList = reasons.joined(separator: " and ")
        let wayOutList = waysOut.joined(separator: " or ")
        return "Hidden by \(reasonList). Use \(wayOutList) to see them."
    }

    /// A row's health, from whichever `LogLine` it carries — a `.block`'s
    /// lines all share one `resource`/`spanID` (`JSONBlock.detect(in:)`'s own
    /// boundary rule), so its first line's resource speaks for the whole
    /// row. `LogRow.lines` is package-internal, not visible here, so this
    /// switches on the row directly rather than going through it.
    private func health(for row: LogRow, in healthByName: [String: ResourceHealth]) -> ResourceHealth? {
        let resource: String
        switch row {
        case .line(let buffered): resource = buffered.line.resource
        case .block(_, let lines): resource = lines.first?.line.resource ?? ""
        }
        return ResourceHealth.health(forResourceNamed: resource, in: healthByName)
    }

    /// The affordance the brief calls "the part users will judge": shown the
    /// instant the pane stops following, gone the instant it resumes —
    /// whether that's from tapping this button or scrolling back down
    /// unassisted (`LogPaneModel.scrollPositionChanged(isAtBottom:)` handles
    /// both the same way).
    private func jumpToLatestButton(proxy: ScrollViewProxy) -> some View {
        Button {
            pane.jumpToLatest()
            withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        } label: {
            Label("Jump to Latest", systemImage: "arrow.down.circle.fill")
                .font(settings.logTextSize.captionFont)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
        }
        .buttonStyle(.borderedProminent)
        .padding(10)
    }
}

/// Reserves the border column's WIDTH at the head of a `.firstTextBaseline`
/// row, contributing no height and no baseline of its own.
///
/// The `height: 0` is the whole point, and it is not cosmetic. A `Color` is
/// vertically flexible and has no text baseline, so a bare
/// `Color.clear.frame(width: 3)` in a baseline-aligned `HStack` does two
/// damaging things at once: SwiftUI falls back to its BOTTOM edge as the
/// baseline, and it accepts whatever height it is proposed rather than
/// reporting a bounded one. The stack then aligns the text's first baseline to
/// the bottom of a box whose height nothing constrains — so the row's bounds
/// run above the text, by an amount that depends on the height the layout
/// happens to settle on. Measured offscreen with `ImageRenderer` at 2x, that
/// was 13px of empty band above the ink on a single-line row, 86px on a
/// wrapped one, and the entire canvas when the row was handed a definite
/// height (the same failure `LogColumnHeaderView` once hit for ~400pt). With
/// `.background` behind the row that empty band is visible as a severity wash
/// floating above its own text — which is what this reserves the column
/// without doing.
///
/// A zero-height view has bottom == top, so it sits exactly ON the baseline
/// and adds nothing in either direction. The row's height is then the text's,
/// which is what it was always meant to be.
private struct BorderColumnSpacer: View {
    var body: some View {
        Color.clear.frame(width: LogColumnLayout.borderWidth, height: 0)
    }
}

private extension View {
    /// Draws the health bar down the row's leading edge, in the column
    /// `BorderColumnSpacer` reserved. An `.overlay` because the bar must be
    /// sized BY the row, never the other way round: as a child of the row's
    /// `HStack` a `Color` dictates the row's height instead of following it
    /// (see `BorderColumnSpacer`). An overlay is measured from its parent and
    /// contributes nothing back, so the bar spans exactly the text's height —
    /// including every line of a wrapped message, which as an `HStack` child
    /// it did not.
    ///
    /// `nil` health stays `.clear`, not green: an unknown resource must not
    /// read as a healthy one. See `LogLineRow.health`.
    func healthBorder(_ health: ResourceHealth?) -> some View {
        overlay(alignment: .leading) {
            (health.map(Theme.color(for:)) ?? .clear)
                .frame(width: LogColumnLayout.borderWidth)
        }
    }
}

/// The pane's column labels, directly beneath the filter bar — without them
/// the columns relied on position alone. Styled after this file's own
/// `banner(...)`, which already uses the identical `Theme.chrome` background
/// and separator pattern) so the panes in this window read as one app's
/// tables, not several.
private struct LogColumnHeaderView: View {
    @Environment(\.logTextSize) private var textSize
    let layout: LogColumnLayout

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LogColumnLayout.columnSpacing) {
            BorderColumnSpacer()
            Text("Time")
                .lineLimit(1)
                .frame(width: layout.timeWidth, alignment: .leading)
            if let resourceWidth = layout.resourceWidth {
                Text("Resource")
                    .lineLimit(1)
                    .frame(width: resourceWidth, alignment: .leading)
            }
            Text("Message")
        }
        .font(textSize.smallFont.weight(.semibold))
        .foregroundStyle(Theme.textSecondary)
        // `BorderColumnSpacer` is what keeps this header the height of its own
        // labels. A bare `Color.clear.frame(width:)` here — which is what this
        // was — is vertically greedy, and the header sits in a `VStack` beside
        // a greedy `ScrollView`, so the unconstrained height once let it claim
        // ~400pt of the pane. The zero-height spacer fixes both that and the
        // baseline (a `.fixedSize` clamped the height but still sat the labels
        // 3pt low). Do not put `.fixedSize(horizontal: false, vertical: true)`
        // back. On macOS 27 it kept the inspector's NSSplitView dirty: 766
        // `-layout` calls against 14 without it, and AppKit's
        // "layoutSubtreeIfNeeded continued for 300 iterations" warning
        // (FUL-23). The height it publishes depends on the width that split
        // view is still negotiating.
        .padding(.horizontal, LogColumnLayout.horizontalPadding)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }
}

/// One log line: a left-edge bar tinted by the emitting resource's health,
/// then time, optional resource (tinted by level), then the ANSI-coloured
/// message. Message text wraps rather than truncating — a log pane that clips a
/// long line to save space is the same "truncation looks like completeness"
/// failure `droppedLinesMessage` exists to avoid at the buffer level, just
/// one row down.
///
/// The border and the resource text colour are deliberately two different
/// dimensions, both wanted: the border says "this resource is failing" (this
/// row's `health`, from `ResourceHealth.health(forResourceNamed:in:)` —
/// relocated there in Task 16, see that function's own doc comment), the
/// text says "this line is an error" (`line.level`) — a healthy resource can
/// still log an individual error line, and a failing resource's routine info
/// lines are still worth flagging by their source.
private struct LogLineRow: View {
    let line: LogLine
    /// This line's resource's health, or `nil` for a tilt-level message
    /// (`line.resource == ""`) or a name not currently in
    /// `dashboard.resourceHealthByName` — both render with no border colour,
    /// never green, which would falsely read as healthy.
    let health: ResourceHealth?
    let layout: LogColumnLayout

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LogColumnLayout.columnSpacing) {
            BorderColumnSpacer()
            Text(LogTimeFormat.formatter.string(from: line.time))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .frame(width: layout.timeWidth, alignment: .leading)
            if let resourceWidth = layout.resourceWidth {
                let resourceLabel = line.resource.isEmpty ? "tilt" : line.resource
                Text(resourceLabel)
                    .foregroundStyle(Theme.color(for: line.level))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: resourceWidth, alignment: .leading)
                    .help(resourceLabel)
            }
            Text(attributedMessage)
                .textSelection(.enabled)
        }
        .healthBorder(health)
    }

    /// `ANSI.parse(_:)` (pure, from `FulcrumKit`) does the actual escape
    /// decoding; this only maps its spans onto SwiftUI attributes, which is
    /// exactly the part that can't live in `FulcrumKit` — `AttributedString`
    /// colouring needs `import SwiftUI`, and the package must not.
    private var attributedMessage: AttributedString {
        var result = AttributedString()
        for span in ANSI.parse(line.message) {
            var run = AttributedString(span.text)
            run.foregroundColor = Theme.color(forAnsi: span.colour)
            if span.bold {
                run.inlinePresentationIntent = .stronglyEmphasized
            }
            result += run
        }
        return result
    }
}

/// One row in `pane.rows` — either an ordinary line (`LogLineRow`, unchanged
/// from before blocks rendered as a tree) or a JSON block (`LogBlockRow`,
/// Task 5/6). A thin `switch`, not a protocol or `AnyView`: `LogRow` is
/// already a two-case enum, so this is just following its shape.
///
/// This is also where the SEVERITY WASH goes, once, wrapping whichever of the
/// two the row is — rather than in each of them separately, which is two
/// places to change the day the tint does. A `.background` draws BEHIND its
/// content, which is the whole requirement: the message already carries the
/// emitter's own ANSI colours (`Theme.color(forAnsi:)`) and those have to stay
/// legible, so the tint may sit behind the text and never over it.
///
/// `.frame(maxWidth: .infinity, alignment: .leading)` is what makes the band
/// span the pane rather than stopping at the end of the message: an `HStack`
/// sizes to its content, and a wash that ended mid-row would read as a
/// highlight of the text rather than a mark on the line. It changes the row's
/// width, not its height.
///
/// The row's HEIGHT is only honest because of `BorderColumnSpacer` — read that
/// before touching either row's `HStack`. A `.background` can only be as
/// well-aligned as the bounds it fills, and while the health bar was a plain
/// `Color` child of a `.firstTextBaseline` `HStack` those bounds ran well above
/// the text, so the wash did too. That is a defect of the ROW, not of the
/// wash; the wash merely made it visible. Nothing here should ever be nudged
/// by a padding constant to compensate — the error was never constant (13px on
/// a single-line row, 86px on a wrapped one, measured at 2x), so a constant
/// could not have cancelled it.
private struct LogRowView: View {
    let row: LogRow
    /// Scored by `SeverityScanner` inside `LogPaneModel`'s cached derivation
    /// and handed down — this view never asks for it itself.
    let severity: LogSeverity
    let health: ResourceHealth?
    let layout: LogColumnLayout
    let pane: LogPaneModel
    let settings: SettingsStore

    var body: some View {
        rowContent
            .frame(maxWidth: .infinity, alignment: .leading)
            // The `@ViewBuilder` form, not `?? .clear`: `Optional` conforms to
            // `View`, so `nil` here adds nothing to the hierarchy at all,
            // which is what an ordinary row should cost.
            .background { Theme.wash(for: severity) }
    }

    @ViewBuilder
    private var rowContent: some View {
        switch row {
        case .line(let buffered):
            LogLineRow(line: buffered.line, health: health, layout: layout)
        case .block(let block, let lines):
            // `row.id` rather than an id `LogBlockRow` rebuilds for itself:
            // identity is the row's, and there is exactly one definition of
            // it (`LogRow.ID`). A second, view-local derivation is how the
            // chevron and the model end up disagreeing about which block is
            // open.
            LogBlockRow(
                block: block, rowID: row.id, origin: lines.first?.line,
                health: health, layout: layout, pane: pane, settings: settings
            )
        }
    }
}

/// A detected JSON block. Collapsed, this is ONE scannable line — a
/// disclosure chevron plus `JSONValue.summary`, e.g.
/// `› {status: "success", data: {…}}` — which is the whole point of Task 5:
/// five consecutive ~500-byte `_aws` blobs used to render as five walls of
/// wrapped text filling the entire pane, and now render as five short lines.
///
/// What clicking the summary DOES depends on `settings.jsonPresentation`
/// (Task 6): `.inline` expands the tree in place, right below this row,
/// through `LogPaneModel.toggleExpansion(_:)` — which also pauses
/// auto-follow, since inserting the tree resizes the flowing log itself.
/// `.detailPane` opens the SAME tree in a side panel instead, through
/// `LogPaneModel.openInDetailPane(_:)` — which does NOT pause auto-follow,
/// since nothing about the flowing log changes shape. Both paths write into
/// the same underlying model state (`LogPaneModel.focusedBlockID`'s doc
/// comment explains why), so this view never has to reconcile two different
/// "is this one open" answers itself.
private struct LogBlockRow: View {
    let block: JSONBlock
    /// Handed down from `LogRow.id` — never re-derived here. See `LogRowView`.
    let rowID: LogRow.ID
    /// The block's first line, whose time/resource/level label the whole row.
    let origin: LogLine?
    let health: ResourceHealth?
    let layout: LogColumnLayout
    let pane: LogPaneModel
    let settings: SettingsStore

    /// Long enough that the measured ~500-byte `_aws` blobs still show
    /// several distinguishing fields; short enough that five of them in a
    /// row read as five lines, not five more walls of text.
    private static let summaryBudget = 180

    /// Whether THIS row currently reads as "open" — which property that
    /// means depends on the presentation: `.inline` shows its own tree
    /// inline, so it's `isExpanded`; `.detailPane` shows at most one block
    /// at a time in the side panel, so it's "am I the focused one", not
    /// merely "am I expanded" (a block can stay a member of `expandedBlockIDs`
    /// after a different one replaces it in the panel — see
    /// `LogPaneModel.openInDetailPane(_:)`'s doc comment).
    private var isOpenHere: Bool {
        switch settings.jsonPresentation {
        case .inline: pane.isExpanded(rowID)
        case .detailPane: pane.focusedBlockID == rowID
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            if settings.jsonPresentation == .inline, pane.isExpanded(rowID) {
                JSONTreeView(value: block.value)
                    .padding(.leading, layout.messageLeadingIndent)
            }
        }
        .contextMenu {
            Button("Copy JSON") { Clipboard.copy(block.raw) }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: LogColumnLayout.columnSpacing) {
            BorderColumnSpacer()
            Text(origin.map { LogTimeFormat.formatter.string(from: $0.time) } ?? "")
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .frame(width: layout.timeWidth, alignment: .leading)
            if let resourceWidth = layout.resourceWidth {
                Text(originResourceLabel)
                    .foregroundStyle(origin.map { Theme.color(for: $0.level) } ?? Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: resourceWidth, alignment: .leading)
                    .help(originResourceLabel)
            }
            Button(action: toggle) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isOpenHere ? 90 : 0))
                        .font(settings.logTextSize.smallFont)
                        .foregroundStyle(Theme.textSecondary)
                    Text(summaryText)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .buttonStyle(.plain)
        }
        // On the HEADER, not on `body`'s `VStack`: the bar marks the log line
        // this block came from, and an expanded tree is that line's contents,
        // not more lines. Running it down the tree too would claim a resource
        // health for rows that are not log rows at all.
        .healthBorder(health)
    }

    private var originResourceLabel: String {
        let resource = origin?.resource ?? ""
        return resource.isEmpty ? "tilt" : resource
    }

    /// A user scanning the collapsed log must be able to tell this row is
    /// JSON without expanding it — `JSONValue.summary`, prefixed by the
    /// block's own label (e.g. `res:`) when it had one, exactly the text
    /// that preceded the `{` on the source line.
    private var summaryText: String {
        let summary = block.value.summary(maxLength: Self.summaryBudget)
        return block.label.map { "\($0): \(summary)" } ?? summary
    }

    private func toggle() {
        switch settings.jsonPresentation {
        case .inline:
            pane.toggleExpansion(rowID)
        case .detailPane:
            if pane.focusedBlockID == rowID {
                pane.closeDetailPane()
            } else {
                pane.openInDetailPane(rowID)
            }
        }
    }
}

// Scoped to the log content; filter controls use interface typography.
private struct LogTextSizeKey: EnvironmentKey {
    static let defaultValue = LogTextSize.small
}
extension EnvironmentValues {
    var logTextSize: LogTextSize {
        get { self[LogTextSizeKey.self] }
        set { self[LogTextSizeKey.self] = newValue }
    }
}
extension LogTextSize {
    var font: Font { .system(size: pointSize, design: .monospaced) }
    var captionFont: Font { .system(size: pointSize) }
    var smallFont: Font { .system(size: pointSize * 0.9) }
}
