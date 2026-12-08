import SwiftUI
import AppKit
import FulcrumKit

/// A full-width editor tab row in the detail column. Layout owns equal
/// widths; measured geometry is used only for overflow visibility and events.
struct TabStripView: View {
    @Bindable var model: ProjectModel
    @State private var menuRouter = TabMenuRouter()
    /// Bumps so a newer reveal supersedes one already queued. Not a size.
    @State private var revealTicket = 0
    @State private var hasOverflow = false
    @Environment(\.interfaceScale) private var interfaceScale

    private var tabHeight: CGFloat { 28 * interfaceScale }
    private var minimumTabWidth: CGFloat { 110 * interfaceScale }

    /// The character budget `LogScopeTitle` joins resource names against
    /// before it starts collapsing them to `"name +N"`. `FulcrumKit` cannot
    /// measure rendered text width (no AppKit import), so `LogScopeTitle`
    /// asks its caller for a stand-in character count instead — see that
    /// type's own doc comment. A fixed constant, rather than a live
    /// measurement of each tab's actual rendered width, is the simplest of
    /// the options that doc comment names, and is enough to keep an
    /// ordinary few-resource tab's title from growing unboundedly while this
    /// strip already scrolls horizontally for whatever doesn't fit.
    private static let titleBudget = 28

    var body: some View {
        TabBarLayout(minimumContentWidth: CGFloat(model.tabs.tabs.count) * minimumTabWidth,
                     menuWidth: 24 * interfaceScale, height: tabHeight) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    EqualTabLayout(height: tabHeight) {
                        ForEach(model.tabs.tabs) { tab in
                            let scopeTitle = LogScopeTitle(scope: tab.scope, budget: Self.titleBudget)
                            TabStripItem(
                                model: model,
                                menuRouter: menuRouter,
                                tab: tab,
                                title: scopeTitle.text,
                                tooltip: scopeTitle.fullResourceNames.isEmpty
                                    ? scopeTitle.text
                                    : scopeTitle.fullResourceNames.joined(separator: ", "),
                                isActive: tab.id == model.tabs.activeID,
                                activate: { model.activateTab(tab.id) },
                                close: { model.closeTab(tab.id) },
                                height: tabHeight
                            )
                            .id(tab.id)
                            .contentShape(Rectangle())
                        }
                    }
                    // containerRelativeFrame uses the scroll viewport's layout
                    // proposal directly, without GeometryReader or @State.
                    // The custom Layout divides that proposal in one pass.
                    .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                        max(width, CGFloat(model.tabs.tabs.count) * minimumTabWidth)
                    }
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: TabContentWidthKey.self, value: geometry.size.width)
                        }
                    }
                }
                .overlayPreferenceValue(TabContentWidthKey.self) { contentWidth in
                    GeometryReader { viewport in
                        Color.clear
                            .onChange(of: contentWidth > viewport.size.width + 0.5, initial: true) { _, overflows in
                                hasOverflow = overflows
                            }
                    }
                    .allowsHitTesting(false)
                }
                .onChange(of: model.tabs.activeID, initial: true) { _, _ in
                    scheduleReveal(using: proxy)
                }
                .onChange(of: model.tabs.tabs.map(\.id)) { _, _ in
                    scheduleReveal(using: proxy)
                }
                .onChange(of: hasOverflow) { _, _ in
                    scheduleReveal(using: proxy)
                }
                .onChange(of: interfaceScale) { _, _ in
                    scheduleReveal(using: proxy)
                }
                .overlayPreferenceValue(TabHitRegionsKey.self) { regions in
                    GeometryReader { geometry in
                        TabMenuEventBridge(router: menuRouter, regions: regions.mapValues {
                            TabMenuRegion(rect: geometry[$0.bounds], makeMenu: $0.makeMenu, close: $0.close, moveHere: $0.moveHere)
                        }, activateTabAtIndex: { [model] index in
                            guard model.tabs.tabs.indices.contains(index) else { return false }
                            model.activateTab(model.tabs.tabs[index].id)
                            return true
                        })
                    }
                    // The bridge only listens; it must not sit in the hit-test
                    // path above the tab buttons. `hitTest` returning nil is
                    // the AppKit half of the same rule.
                    .allowsHitTesting(false)
                }
            }
            // Layout reserves a slot only when the minimum-width tabs overflow.
            // Measured geometry controls visibility, never the slot's width.
            Menu {
                ForEach(model.tabs.tabs) { tab in
                    Button {
                        model.activateTab(tab.id)
                    } label: {
                        if tab.id == model.tabs.activeID {
                            Label(Self.title(for: tab.scope), systemImage: "checkmark")
                        } else {
                            Text(Self.title(for: tab.scope))
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .interfaceFont(size: 10)
            .frame(width: 24 * interfaceScale, height: tabHeight)
            .accessibilityLabel("All panes")
            .help("Show all open panes")
            .disabled(!hasOverflow || model.tabs.tabs.isEmpty)
            .opacity(hasOverflow ? 1 : 0)
            .allowsHitTesting(hasOverflow)
            .accessibilityHidden(!hasOverflow)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: tabHeight)
        .background { TabBarBackground() }
        // SwiftUI's ShapeStyle background overload extends into safe areas.
        // Bound every fill to this row so it cannot paint the title bar.
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Log panes")
        .accessibilityAddTraits(.isTabBar)
    }

    /// Scrolls the active tab into view with `anchor: nil`: the smallest
    /// move that makes it wholly visible, and a no-op when it already is.
    /// A fixed `.trailing` anchor re-pinned every selection.
    ///
    /// Hit-region anchors are not a visibility test. The layout is eager,
    /// so it reports a bounds anchor for every tab, including ones scrolled
    /// out of the viewport.
    ///
    /// The call is deferred one turn so it runs after the scroll view has sized
    /// the strip. Doing it inside the first layout pass scrolled a strip
    /// that was still as wide as its contents, then the item's real width
    /// left the active tab outside the viewport.
    private func scheduleReveal(using proxy: ScrollViewProxy) {
        guard model.tabs.activeID != nil else { return }
        revealTicket += 1
        let ticket = revealTicket
        Task { @MainActor in
            guard ticket == revealTicket, let activeID = model.tabs.activeID else { return }
            proxy.scrollTo(activeID, anchor: nil)
        }
    }

    /// The scope's tab-strip-style title — `LogScopeTitle(scope:budget:)
    /// .text` at this view's own `titleBudget` — kept as a callable static
    /// function (rather than inlined only into `body` above) because
    /// `InspectorView`'s multi-resource selection summary and
    /// `TabContentView`'s "no longer part of this project" banner both name
    /// a scope the identical way this strip does, and neither wants a
    /// second budget or a second join-while-it-fits implementation to drift
    /// out of sync with this one.
    static func title(for scope: LogScope) -> String {
        LogScopeTitle(scope: scope, budget: titleBudget).text
    }
}

/// The viewport proposal alone decides whether the chevron needs space.
/// When tabs fit, the scroll view reaches the detail column's trailing edge.
/// No overflow observation or measured dimension is a layout input.
private struct TabBarLayout: Layout {
    let minimumContentWidth: CGFloat
    let menuWidth: CGFloat
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? minimumContentWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let trailingWidth = bounds.width < minimumContentWidth ? menuWidth : 0
        let viewportWidth = max(0, bounds.width - trailingWidth)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: viewportWidth, height: height))
        subviews[1].place(at: CGPoint(x: bounds.minX + viewportWidth, y: bounds.minY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: menuWidth, height: height))
    }
}

/// A recessed version of the existing chrome colour in either appearance.
/// The active tab uses unmodified Theme.chrome, exactly like LogFilterBarView.
private struct TabBarBackground: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle().fill(Theme.chrome).brightness(-0.035)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.textPrimary.opacity(0.18))
                    .frame(height: 1 / displayScale)
            }
            .allowsHitTesting(false)
    }
}

/// All children receive the same width from a finite layout proposal.
/// No measured dimensions escape this pass or feed observable state.
private struct EqualTabLayout: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = bounds.width / CGFloat(subviews.count)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(index) * width, y: bounds.minY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// Read-only content width. It is compared with the viewport to toggle
/// opacity; no measured dimension is ever used as a layout input.
private struct TabContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The close glyph hides visually, but its button remains keyboard/AX reachable.
private struct TabStripItem: View {
    @Bindable var model: ProjectModel
    let menuRouter: TabMenuRouter
    let tab: LogTab
    let title: String
    /// The tab's tooltip — `LogScopeTitle.fullResourceNames`, joined, so a
    /// title shortened to `"auth-api +2"` is never a dead end: hovering
    /// spells out every resource the pane actually covers.
    let tooltip: String
    let isActive: Bool
    let activate: () -> Void
    let close: () -> Void
    let height: CGFloat
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.displayScale) private var displayScale
    @FocusState private var isFocused: Bool
    @FocusState private var isCloseFocused: Bool
    @State private var isHovered = false
    @GestureState private var isDragging = false

    var body: some View {
        ZStack(alignment: .leading) {
            Button {
                isFocused = true
                activate()
            } label: {
                Text(title)
                    .interfaceFont(size: 12, weight: isActive ? .medium : .regular)
                    .italic(tab.isPreview)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                    .padding(.horizontal, 26 * interfaceScale)
                    .frame(height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($isFocused)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityValue(isActive ? "Selected" : "Not selected")
            .onKeyPress(phases: .down) { press in
                if press.modifiers.intersection([.command, .control, .option]).isEmpty,
                   press.key == .space || press.key == .return {
                    activate()
                    return .handled
                }
                // Normalize only shortcut modifiers; macOS's incidental
                // Function, Caps Lock and Numeric Pad flags are ignored.
                var modifiers: TabContextMenuModifiers = []
                if press.modifiers.contains(.shift) { modifiers.insert(.shift) }
                if press.modifiers.contains(.command) { modifiers.insert(.command) }
                if press.modifiers.contains(.control) { modifiers.insert(.control) }
                if press.modifiers.contains(.option) { modifiers.insert(.option) }
                guard press.key.character == Character(UnicodeScalar(NSF10FunctionKey)!),
                      modifiers.opensContextMenu else { return .ignored }
                menuRouter.showMenu(for: tab.id)
                return .handled
            }
            .accessibilityActions {
                ForEach(TabContextMenu.commands(model: model, tab: tab).filter(\.isEnabled)) { command in
                    Button(command.title, action: command.perform)
                }
            }
            .accessibilityAction(.showMenu) { menuRouter.showMenu(for: tab.id) }

            Button(action: close) {
                Image(systemName: "xmark")
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 24 * interfaceScale, height: height)
                    .contentShape(Rectangle())
                    .opacity(isActive || isHovered || isFocused || isCloseFocused ? 1 : 0)
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($isCloseFocused)
            .accessibilityLabel("Close \(title)")
            .help("Close \(title)")
            .accessibilityAction(.showMenu) { menuRouter.showMenu(for: tab.id) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background {
            if isActive {
                Rectangle().fill(Theme.chrome)
            } else {
                TabBarBackground()
            }
        }
        .overlay {
            if isHovered && !isActive {
                Theme.textPrimary.opacity(0.05).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.textPrimary.opacity(0.18))
                .frame(width: 1 / displayScale)
                .padding(.vertical, 4)
                .allowsHitTesting(false)
        }
        .clipped()
        .onHover { isHovered = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 6)
                .updating($isDragging) { _, dragging, _ in dragging = true }
                .onEnded { value in
                    menuRouter.reorder(tab.id, horizontalOffset: value.translation.width)
                }
        )
        .opacity(isDragging ? 0.7 : 1)
        .help(tooltip)
        .opacity(tab.isAvailable ? 1 : 0.5)
        // The router stores `makeMenu`, so capture only the model and tab.
        // `close` captures the strip and its router state, forming a cycle.
        .anchorPreference(key: TabHitRegionsKey.self, value: .bounds) { [model, tab] bounds in
            [tab.id: TabHitRegion(bounds: bounds, makeMenu: { [model, tab] in
                TabContextMenu.make(model: model, tab: tab)
            }, close: { [model, tab] in model.closeTab(tab.id) }, moveHere: { [model, tab] source in
                guard let index = model.tabs.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
                model.moveTab(source, to: index)
            })]
        }
    }
}

/// One command list backs pointer menus and VoiceOver custom actions.
/// Groups are the menu's separator boundaries: Close actions, then
/// "Keep Open" when the tab is a preview, then the single-resource
/// actions. Empty groups are omitted, so a pinned whole-instance tab
/// does not grow a trailing separator.
///
/// Callers pass only the model and tab. The builder never touches the
/// strip or menu router, so a menu closure the router stores cannot keep
/// the router alive.
@MainActor
private enum TabContextMenu {
    static func commands(model: ProjectModel, tab: LogTab) -> [TabCommand] {
        groups(model: model, tab: tab).flatMap { $0 }
    }

    static func make(model: ProjectModel, tab: LogTab) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Separators live only in the AppKit menu. `commands` stays a flat
        // list so VoiceOver's `.accessibilityActions` does not gain items
        // a screen reader would have to skip.
        for (index, group) in groups(model: model, tab: tab).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for command in group {
                let item = TabMenuItem(title: command.title, key: command.title == "Close" ? "w" : "", perform: command.perform)
                item.isEnabled = command.isEnabled
                menu.addItem(item)
            }
        }
        return menu
    }

    private static func groups(model: ProjectModel, tab: LogTab) -> [[TabCommand]] {
        let allTabs = model.tabs.tabs
        let index = allTabs.firstIndex(where: { $0.id == tab.id })
        var groups: [[TabCommand]] = [[
            TabCommand(title: "Close") { [model, tab] in model.closeTab(tab.id) },
            TabCommand(title: "Close Others", isEnabled: allTabs.count > 1) { model.closeOtherTabs(tab.id) },
            TabCommand(title: "Close to the Right", isEnabled: index.map { $0 + 1 < allTabs.count } ?? false) {
                model.closeTabsToTheRight(tab.id)
            },
            TabCommand(title: "Close All") { model.closeAllTabs() }
        ]]
        if tab.isPreview {
            groups.append([TabCommand(title: "Keep Open") { model.pinTab(tab.id) }])
        }
        if !tab.scope.isWholeInstance, tab.scope.resourceNames.count == 1, let name = tab.scope.resourceNames.first {
            groups.append([
                TabCommand(title: "Copy Resource Name") { copyResourceName(name) },
                TabCommand(title: "Reveal in Tree") { revealInTree(name, model: model, tab: tab) }
            ])
        }
        return groups
    }

    private static func copyResourceName(_ name: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }

    /// Expands the resource's group if collapsed (`ProjectModel.ensureGroupExpanded`,
    /// the same mechanism the menu bar's resource jump uses — no second
    /// "reveal" mechanism here) and activates its already-open tab, which is
    /// what moves the tree's highlight to it (`ProjectModel.selection` is
    /// derived from the active tab).
    private static func revealInTree(_ name: String, model: ProjectModel, tab: LogTab) {
        if let resource = model.visibleResources.first(where: { $0.name == name }) {
            model.ensureGroupExpanded(resource.group)
        }
        model.activateTab(tab.id)
    }
}

private struct TabCommand: Identifiable {
    let title: String
    var isEnabled = true
    let perform: () -> Void
    var id: String { title }
}

/// These bounds are used only for event routing, never for view sizing.
/// The `HStack` publishes an anchor for every tab, including tabs the
/// scroll view has moved outside the viewport, so the key set is not a
/// visibility test.
private struct TabHitRegion {
    let bounds: Anchor<CGRect>
    let makeMenu: () -> NSMenu
    let close: () -> Void
    let moveHere: (UUID) -> Void
}

private struct TabHitRegionsKey: PreferenceKey {
    static var defaultValue: [UUID: TabHitRegion] { [:] }
    static func reduce(value: inout [UUID: TabHitRegion], nextValue: () -> [UUID: TabHitRegion]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

private struct TabMenuRegion {
    let rect: CGRect
    let makeMenu: () -> NSMenu
    let close: () -> Void
    let moveHere: (UUID) -> Void
}

/// One monitor per strip, owned by the bridge's make/dismantle lifetime.
/// Native pointer menus share the keyboard and accessibility commands.
/// AXShowMenu, custom AX actions and Shift-F10 expose the same commands.
@MainActor
private final class TabMenuRouter {
    /// Installed and removed on the main actor. `nonisolated(unsafe)` lets
    /// `deinit` stop the monitor when `dismantleNSView` never ran; every
    /// other access stays on the main actor.
    nonisolated(unsafe) private var monitor: Any?
    private weak var view: TabMenuBridgeView?
    private var regions: [UUID: TabMenuRegion] = [:]
    private var activateTabAtIndex: ((Int) -> Bool)?

    func update(view: TabMenuBridgeView, regions: [UUID: TabMenuRegion],
                activateTabAtIndex: @escaping (Int) -> Bool) {
        self.view = view
        self.regions = regions
        self.activateTabAtIndex = activateTabAtIndex
    }

    /// Backstop for a representable that is dropped without
    /// `dismantleNSView`. `deinit` is nonisolated, so an off-main release
    /// hops the removal onto the main queue instead of calling AppKit here.
    nonisolated deinit {
        guard let monitor else { return }
        if Thread.isMainThread {
            NSEvent.removeMonitor(monitor)
        } else {
            DispatchQueue.main.async {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self, let view = self.view, view.window != nil, view.window === event.window,
                  !view.isHiddenOrHasHiddenAncestor else { return event }
            if event.type == .keyDown {
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if modifiers == .command, let key = event.charactersIgnoringModifiers,
                   let number = Int(key), (1...9).contains(number),
                   self.activateTabAtIndex?(number - 1) == true { return nil }
                return event
            }
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control)
                    || (event.type == .otherMouseDown && event.buttonNumber == 2) else { return event }
            let point = view.convert(event.locationInWindow, from: nil)
            guard view.visibleRect.contains(point),
                  let region = self.regions.values.first(where: { $0.rect.contains(point) }) else { return event }
            if event.type == .otherMouseDown {
                region.close()
                return nil
            }
            NSMenu.popUpContextMenu(region.makeMenu(), with: event, for: view)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        view = nil
        regions.removeAll()
        activateTabAtIndex = nil
    }

    /// Anchor geometry routes a drag to its destination; it never sizes a view.
    func reorder(_ id: UUID, horizontalOffset: CGFloat) {
        guard let source = regions[id] else { return }
        let x = source.rect.midX + horizontalOffset
        guard let destination = regions.values.min(by: { abs($0.rect.midX - x) < abs($1.rect.midX - x) }) else { return }
        destination.moveHere(id)
    }

    func showMenu(for id: UUID) {
        guard let view, view.window != nil, !view.isHiddenOrHasHiddenAncestor,
              let region = regions[id] else { return }
        let x = min(max(region.rect.minX, view.bounds.minX), view.bounds.maxX)
        region.makeMenu().popUp(positioning: nil, at: NSPoint(x: x, y: view.bounds.maxY), in: view)
    }
}

private struct TabMenuEventBridge: NSViewRepresentable {
    let router: TabMenuRouter
    let regions: [UUID: TabMenuRegion]
    let activateTabAtIndex: (Int) -> Bool

    func makeNSView(context: Context) -> TabMenuBridgeView {
        let view = TabMenuBridgeView()
        view.router = router
        router.update(view: view, regions: regions, activateTabAtIndex: activateTabAtIndex)
        router.start()
        return view
    }

    func updateNSView(_ nsView: TabMenuBridgeView, context: Context) {
        router.update(view: nsView, regions: regions, activateTabAtIndex: activateTabAtIndex)
    }

    static func dismantleNSView(_ nsView: TabMenuBridgeView, coordinator: ()) {
        nsView.router?.stop()
    }
}

private final class TabMenuBridgeView: NSView {
    var router: TabMenuRouter?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class TabMenuItem: NSMenuItem {
    private let perform: () -> Void

    init(title: String, key: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(invoke), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) {
        perform = {}
        super.init(coder: coder)
    }

    @objc private func invoke() { perform() }
}
