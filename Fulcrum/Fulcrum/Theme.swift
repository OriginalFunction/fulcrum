import AppKit
import SwiftUI
import FulcrumKit

/// The app's semantic colour roles.
///
/// Every colour in the UI resolves through here, and every role has a light and
/// a dark variant in the asset catalog. That is what makes System mode free:
/// views never name a hex value, so the system swaps the whole palette when the
/// appearance changes without any code path being involved.
///
/// Dark borrows tilt's own palette so the two tools agree on what green means.
/// Light is derived rather than reused, because tilt's green measures about
/// 2.4:1 on white against a 4.5:1 floor for text.
// Colours are looked up via the compiler-generated `ColorResource` symbols
// (`Color(.surface)`, not `Color("surface")`). A misspelled string literal
// compiles cleanly and silently renders an undefined colour at runtime — the
// same silent-failure shape that shipped a placeholder app icon to
// Applications twice on this project. A misspelled generated symbol is a
// build error instead. Do not "simplify" this back to string lookups.
enum Theme {
    static let surface = Color(.surface)
    static let chrome = Color(.chrome)
    /// Tahoe's split view supplies its floating glass. Painting an opaque
    /// asset over it flattens the sidebar; retain the old fill on 14/15.
    static var sidebarBackground: Color {
        if #available(macOS 26, *) { .clear } else { chrome }
    }
    static let separator = Color(.separator)
    static let textPrimary = Color(.textPrimary)
    static let textSecondary = Color(.textSecondary)

    static func color(for health: ResourceHealth) -> Color {
        switch health {
        case .error: Color(.statusError)
        case .building: Color(.statusBuilding)
        case .pending: Color(.statusPending)
        case .ok: Color(.statusHealthy)
        case .disabled: Color(.statusDisabled)
        }
    }

    /// A project that is not running. Deliberately shares `status.disabled`'s grey:
    /// both mean "no signal", and they never appear in the same list — `nil` health
    /// is a sidebar/project state, `.disabled` a table/resource one. Distinct from
    /// healthy, which is the distinction that has needed fixing twice here.
    static let unknown = Color(.statusDisabled)

    /// A project whose recorded Tiltfile is no longer on disk (see
    /// `TiltfileLinkState.broken`). Reuses the EXISTING `status.error` role
    /// rather than adding a colour: a missing Tiltfile is a fault the user
    /// has to fix, which is the same thing red already means everywhere else
    /// in this app, and a new role would need light and dark variants
    /// verified in the compiled `Assets.car` — a silently-discarded asset set
    /// has shipped here twice. Distinct from both `color(for: .ok)`'s green
    /// and `unknown`'s grey, which is the distinction that matters on a
    /// stopped row.
    static let broken = Color(.statusError)

    /// The row background for a resource the menu bar just jumped the user
    /// to. `Color.accentColor` rather than one of the status colours above —
    /// this is a navigation cue, not a health signal, and reusing e.g.
    /// `.statusBuilding`'s amber would read as "this resource is building"
    /// to anyone who has learned the table's own colour language.
    static let focusHighlight = Color.accentColor.opacity(0.18)

    /// A neutral fill for marked resources, beneath the active row's accent
    /// tint. Full rectangular row backgrounds meet as one contiguous block;
    /// only the active tint has rounded corners. Keep the two hues distinct
    /// so bulk-action marks remain distinguishable from the open log scope.
    static let markHighlight = textPrimary.opacity(0.22)

    /// A log line's severity tint, reusing the identical `statusError`/
    /// `statusPending` assets `color(for:)` uses for resource health — both
    /// domains mean the same thing by "error" and "warning", so this is a
    /// second call site for those roles, not a second set of assets.
    static func color(for level: LogLevel) -> Color {
        switch level {
        case .error: Color(.statusError)
        case .warn: Color(.statusPending)
        case .info, .other: textSecondary
        }
    }

    /// The background wash behind a log row `SeverityScanner` scored above
    /// `.normal`, or `nil` for an ordinary row (no background at all, not a
    /// clear one — see `LogRowView`).
    ///
    /// ## Which colours, and why no new ones
    ///
    /// The same `status.error` / `status.pending` assets `color(for:)` uses
    /// for resource health and `color(for level:)` uses for a line's level.
    /// A third meaning of "red" would need a new role with light AND dark
    /// variants, and a colour set has been silently discarded from this
    /// project's compiled `Assets.car` on a green build twice. Nothing about a
    /// failing row wants a different red from the one the rest of the app
    /// already means by it.
    ///
    /// ## Why opacity, and why these numbers
    ///
    /// BEHIND the message, never over it. Log messages already carry the
    /// emitter's own ANSI colours — that is the whole of `color(forAnsi:)` —
    /// and a solid fill would put a red panel behind red text. These are low
    /// enough that `text.primary` and every `ansi.*` hue keep their contrast
    /// against the pane's `surface`/`chrome` background in both appearances,
    /// and high enough that a tinted row is findable at a glance while
    /// scrolling. `focusHighlight` above sits at 0.18 for the same reason and
    /// against the same backgrounds.
    ///
    /// Three levels rather than two: `.fatal` is the one a developer wants to
    /// spot from across the room, and flattening it onto `.error` would throw
    /// away the distinction `LogSeverity` exists to carry. `.warning` is
    /// deliberately the faintest — it is where the weakest signal (`ansi.red`,
    /// which fires on Flask's development-server banner) is capped, so it must
    /// read as "worth a look", not as an alarm.
    ///
    /// THE NUMBERS ARE A JUDGEMENT, NOT A MEASUREMENT. Contrast against text
    /// is checked by `ContrastTests` for the foreground roles; a translucent
    /// background over two possible pane backgrounds is not something this
    /// project's tests can judge, and layout/colour is the one thing here that
    /// has consistently been caught by eye instead.
    static func wash(for severity: LogSeverity) -> Color? {
        switch severity {
        case .normal: nil
        case .warning: Color(.statusPending).opacity(0.12)
        case .error: Color(.statusError).opacity(0.18)
        case .fatal: Color(.statusError).opacity(0.30)
        }
    }

    /// Maps an ANSI SGR colour (`ANSI.parse(_:)`'s `Span.colour`) to a
    /// dashboard colour role, for the log pane's `AttributedString`
    /// rendering (see `LogPaneView`). `nil` — no SGR colour set — and
    /// black/white both resolve to the pane's own ordinary text roles rather
    /// than new assets: build-tool output that never colours a line should
    /// look like ordinary log text, in both appearances, not like something
    /// this mapping forgot. The six new `ansi.*` assets exist only for the
    /// six hues without an existing role to reuse (red/green/yellow/blue
    /// already have one via `color(for:)`'s two overloads above; magenta and
    /// cyan did not). "Bright" variants collapse onto the same role as their
    /// standard counterpart — this pane distinguishes ANSI *hues*, not the
    /// standard/bright intensity split, which real tilt build output does
    /// not lean on for meaning.
    static func color(forAnsi colour: ANSI.Colour?) -> Color {
        switch colour {
        case nil, .white, .brightWhite: textPrimary
        case .black, .brightBlack: textSecondary
        case .red, .brightRed: Color(.ansiRed)
        case .green, .brightGreen: Color(.ansiGreen)
        case .yellow, .brightYellow: Color(.ansiYellow)
        case .blue, .brightBlue: Color(.ansiBlue)
        case .magenta, .brightMagenta: Color(.ansiMagenta)
        case .cyan, .brightCyan: Color(.ansiCyan)
        }
    }

    /// The same roles as `color(for:)`, as `NSColor`, for AppKit surfaces —
    /// currently the status dots in the menu bar's menus.
    ///
    /// Resolved from the identical asset-catalog entries through the generated
    /// `ColorResource` symbols, so the two colour languages cannot drift: a menu
    /// dot and its table row always agree on what green means, in both
    /// appearances.
    static func nsColor(for health: ResourceHealth) -> NSColor {
        switch health {
        case .error: NSColor(resource: .statusError)
        case .building: NSColor(resource: .statusBuilding)
        case .pending: NSColor(resource: .statusPending)
        case .ok: NSColor(resource: .statusHealthy)
        case .disabled: NSColor(resource: .statusDisabled)
        }
    }

    /// A project with no health signal yet. Mirrors `unknown` above.
    static let nsUnknown = NSColor(resource: .statusDisabled)
}

extension AppearanceMode {
    /// Drives both the window's chrome and, via `NSHostingView`'s inherited
    /// `effectiveAppearance`, its hosted SwiftUI content — see
    /// `DashboardWindowController.observeAppearance()`, the sole appearance path.
    /// nil means "follow the system".
    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    /// The Settings window's own appearance path — NOT `nsAppearance` above.
    /// `DashboardWindowController` owns a raw `NSWindow` it constructs itself
    /// (see that type's doc comment on why: `openWindowWithID:` and
    /// `showSettingsWindow:` have both been reproduced silently no-op'ing on
    /// this project), so it has to set `.appearance` on that window by hand.
    /// Settings is different: it is a genuine SwiftUI `Settings` scene
    /// (`FulcrumApp.body`), reached only by finding and invoking the app
    /// menu's own "Settings…" item (`MenuBarController.openSettings`) —
    /// there is no `NSWindow` this app ever constructs or holds a reference
    /// to for it. `preferredColorScheme(_:)` is that scene's own equivalent:
    /// per Apple's documentation it "propagates the value up through the
    /// view hierarchy to the enclosing presentation, like a sheet or a
    /// window," which for a `Settings` scene's root view is the window
    /// SwiftUI creates on our behalf. `nil` means "follow the system", same
    /// as `nsAppearance` above.
    var colorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

// Explicit scaling: macOS semantic fonts do not respond to dynamicTypeSize.
// Only project/Dashboard roots install this value; Settings keeps system sizing.
private struct InterfaceScaleKey: EnvironmentKey {
    static let defaultValue: Double = 1
}
extension EnvironmentValues {
    var interfaceScale: Double {
        get { self[InterfaceScaleKey.self] }
        set { self[InterfaceScaleKey.self] = newValue }
    }
}

enum InterfaceTextStyle {
    case body, headline, callout, caption, caption2, title3

    var baseSize: Double {
        switch self {
        case .body, .headline: 13
        case .callout: 12
        case .caption, .caption2: 10
        case .title3: 15
        }
    }
}

private struct InterfaceFont: ViewModifier {
    @Environment(\.interfaceScale) private var scale
    let size: Double
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: design))
    }
}

extension View {
    func interfaceFont(_ style: InterfaceTextStyle = .body, weight: Font.Weight? = nil,
                       design: Font.Design = .default) -> some View {
        modifier(InterfaceFont(size: style.baseSize,
                               weight: weight ?? (style == .headline ? .bold : .regular), design: design))
    }

    func interfaceFont(size: Double, weight: Font.Weight = .regular) -> some View {
        modifier(InterfaceFont(size: size, weight: weight, design: .default))
    }
}
