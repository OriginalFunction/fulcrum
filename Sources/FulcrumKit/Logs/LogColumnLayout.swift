import Foundation

/// Column geometry (`Time`, optional `Resource`, `Message`) for a log pane,
/// shared by `LogColumnHeaderView`, `LogLineRow`, and `LogBlockRow` so column
/// headers, log rows, and expanded inline JSON trees stay aligned down the
/// pane.
///
/// Pure Swift (`Foundation` only — no AppKit/SwiftUI) so every sizing rule is
/// unit-tested directly in `FulcrumKit`.
///
/// ## Why this is adaptive instead of a single fixed `resourceWidth`
///
/// A fixed 220pt Resource column solved truncation for 29-character names on
/// wide monitors, but at the default 900x600 window (sidebar + inspector open,
/// ~440pt log pane) Time + Resource claimed ~69% of the pane and squeezed
/// Message down to ~119pt — wrapping ordinary log messages every 3–4 words
/// while short names like `flood` left ~180pt of empty space.
///
/// This layout computes column widths ONCE per pane render (O(resources), never
/// O(lines) and never per row):
/// - **Time** stays compact (`56pt`), fitting `HH:mm:ss` (8 monospaced
///   `.caption` glyphs, measured 50.0pt on macOS) with breathing room.
/// - **Resource** is hidden completely when the pane is scoped to a single
///   resource (a single-resource tab or a resource-filtered pane), where every
///   line carries the exact same name already shown in the tab or filter chip.
///   In multi-resource and All Logs panes, Resource fits the pane's actual
///   resource names between a floor (60pt, fitting the `"Resource"` header and
///   short names) and a cap (the tighter of 160pt or 24% of the pane width),
///   truncating longer names with a tooltip so Message always gets the clear
///   majority of horizontal space from ~380pt up.
public struct LogColumnLayout: Equatable, Sendable {
    /// Leading 3pt health-status bar reserved in both header and rows.
    public static let borderWidth: Double = 3
    /// Inter-column spacing in each row's `HStack`.
    public static let columnSpacing: Double = 6
    /// Outer horizontal padding applied to the header and row stack.
    public static let horizontalPadding: Double = 8

    /// Fits `HH:mm:ss` (8 monospaced `.caption` glyphs — measured 50.0pt on
    /// macOS) with margin so timestamps never clip or wrap without taking
    /// unnecessary space from the Message column.
    public static let timeWidth: Double = 56

    /// Measured advance per character in `.font(.system(.caption, design: .monospaced))`
    /// on macOS (`23:59:59` = 50.0pt -> 6.25pt/glyph).
    public static let monoCharWidth: Double = 6.25

    /// Extra breathing room beyond the longest resource name's text width.
    public static let resourceTextMargin: Double = 6

    /// Floor for the Resource column when visible: fits the `"Resource"` header
    /// label (measured 47.0pt in `.caption2.weight(.semibold)`) plus margin,
    /// and short resource names like `tilt`, `api`, `flood`, `svc-10`, `auth-api`.
    public static let minResourceWidth: Double = 60

    /// Hard upper cap for the Resource column at any pane width: fits ~25-char
    /// names such as `tenant-metrics-collection` (measured 155pt) while capping
    /// ultra-long names so they truncate with a tooltip rather than dominating
    /// wide panes.
    public static let maxResourceWidth: Double = 160

    /// Maximum share of `paneWidth` the Resource column may claim in narrow
    /// panes, ensuring Message keeps the clear majority of horizontal space at
    /// every pane width from ~380pt up.
    public static let maxResourceWidthFraction: Double = 0.24

    /// Fallback width before SwiftUI reports the pane's measured geometry —
    /// matches the default 900x600 window with sidebar (220) and inspector
    /// (240) open.
    public static let defaultPaneWidth: Double = 440

    /// Width of the Time column in points.
    public let timeWidth: Double

    /// Width of the Resource column in points, or `nil` when hidden in a
    /// single-resource pane.
    public let resourceWidth: Double?

    /// Whether the Resource column is visible.
    public var showsResourceColumn: Bool { resourceWidth != nil }

    /// Leading offset (inside the outer `horizontalPadding`) where the Message
    /// column starts — used to align expanded inline `JSONTreeView`s under the
    /// Message column.
    public var messageLeadingIndent: Double {
        if let resourceWidth {
            Self.borderWidth + timeWidth + resourceWidth + Self.columnSpacing * 3
        } else {
            Self.borderWidth + timeWidth + Self.columnSpacing * 2
        }
    }

    public init(timeWidth: Double = LogColumnLayout.timeWidth, resourceWidth: Double?) {
        self.timeWidth = timeWidth
        self.resourceWidth = resourceWidth
    }

    /// Horizontal width left for the Message column inside a pane of
    /// `paneWidth` points, after outer horizontal padding, health bar, Time,
    /// optional Resource, and inter-column gaps.
    public func messageWidth(in paneWidth: Double) -> Double {
        max(0, paneWidth - Self.horizontalPadding * 2 - messageLeadingIndent)
    }

    /// Computes column widths for a pane of width `paneWidth` points.
    ///
    /// - Parameters:
    ///   - paneWidth: Measured width of the log list container in points.
    ///   - scope: The pane's `LogScope` (`.wholeInstance`, single-resource, or
    ///     multi-resource).
    ///   - filteredResource: Active single-resource filter (from
    ///     `pane.filter.resource` or `selectedResourceName`), if any.
    ///   - resourceNames: Known resource names for the project (used only when
    ///     `scope.isWholeInstance` and the Resource column is shown; multi-
    ///     resource scopes size strictly from `scope.resourceNames`).
    public static func compute(
        paneWidth: Double,
        scope: LogScope,
        filteredResource: String? = nil,
        resourceNames: some Collection<String>,
        textSize: LogTextSize = .small
    ) -> LogColumnLayout {
        let scale = textSize.scale
        let timeWidth = Self.timeWidth * scale
        let minResourceWidth = Self.minResourceWidth * scale
        let maxResourceWidth = Self.maxResourceWidth * scale
        // Hide the Resource column whenever the pane is locked to exactly one
        // resource — either by a single-resource tab scope (`LogRouter` only
        // routes that resource's lines here, excluding tilt-level `""` lines)
        // or by an explicit single-resource filter. Whole-instance All Logs
        // keeps the column even if a Tiltfile declares one resource, because
        // tilt itself also emits `tilt`-level lines and Tiltfile reloads can
        // add resources dynamically.
        if filteredResource != nil || scope.resourceNames.count == 1 {
            return LogColumnLayout(timeWidth: timeWidth, resourceWidth: nil)
        }

        let longestNameLength: Int
        if scope.isWholeInstance {
            longestNameLength = resourceNames.reduce(0) { max($0, $1.count) }
        } else {
            longestNameLength = scope.resourceNames.reduce(0) { max($0, $1.count) }
        }

        let desiredWidth = ceil(Double(longestNameLength) * monoCharWidth * scale) + resourceTextMargin * scale
        let paneBudget = floor(max(0, paneWidth) * maxResourceWidthFraction)
        let effectiveMax = max(minResourceWidth, min(maxResourceWidth, paneBudget))
        let fittedResourceWidth = min(effectiveMax, max(minResourceWidth, desiredWidth))

        return LogColumnLayout(timeWidth: timeWidth, resourceWidth: fittedResourceWidth)
    }
}
