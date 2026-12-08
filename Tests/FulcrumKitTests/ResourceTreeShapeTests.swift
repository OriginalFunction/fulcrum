import Foundation
import Testing

/// Guards the one property that keeps a crash fixed.
///
/// Typing in the resource tree's filter used to `SIGSEGV` inside
/// `OutlineListCoordinator.diffRows` → `NSOutlineView rowForItem:`. The fault
/// was reached through `_shouldShowOutlineCellForGroupRow:` and
/// `_frameOfSourceListGroupOutlineCellRow:` — AppKit frames that exist ONLY to
/// compute a "group row" frame, and therefore only run when a SwiftUI
/// `Section` header is present. `List` + `Section` on macOS is backed by
/// `NSOutlineView`; without a `Section` there is no group row and no such
/// diffing.
///
/// The fix was categorical: `ResourceTreeView` renders one flat `ForEach` of
/// interleaved header and resource rows, with no `Section` anywhere.
///
/// **Why this is a test and not just a comment.** The crash was never
/// reproducible on demand — roughly 700 filter mutations across six input
/// methods failed to trigger it before OR after the fix. So a regression
/// would not be caught by running the app, by the test suite, or by review
/// noticing a crash come back. The only durable defence is the code shape
/// itself, and the temptation to undo it is concrete: reintroducing `Section`
/// buys back sticky/floating group headers for free.
///
/// If this test fails, do not delete it to get the header. Read
/// `ResourceTreeView`'s own doc comment first — the trade was made on purpose.
@Suite("Resource tree shape")
struct ResourceTreeShapeTests {
    @Test func theResourceTreeUsesNoSectionSoAppKitBuildsNoGroupRows() throws {
        // Tests live at <repo>/Tests/FulcrumKitTests/; the view is in the app
        // target, which has no test target of its own — hence reading source.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // FulcrumKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let view = repoRoot.appending(path: "Fulcrum/Fulcrum/ResourceTreeView.swift")

        let source = try String(contentsOf: view, encoding: .utf8)

        // Strip comments — the file discusses `Section` at length precisely
        // because it must not use one.
        let code = source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                guard let marker = line.range(of: "//") else { return line }
                return line[line.startIndex..<marker.lowerBound]
            }
            .joined(separator: "\n")

        #expect(
            !code.contains("Section"),
            """
            ResourceTreeView uses `Section` again. That reintroduces AppKit's \
            group-row diffing, which is where the filter crash lived. See this \
            test's doc comment and the view's own.
            """
        )
    }
}
