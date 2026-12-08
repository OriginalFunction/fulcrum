import Foundation
import Testing
@testable import FulcrumKit

/// A `Collection<String>` wrapper that counts every element read, so tests can
/// prove column-width computation touches only the resource-name list once
/// (O(resources)) and never rescans or iterates unnecessarily.
private final class CountingNameCollection: Collection {
    private let storage: [String]
    private(set) var elementReads = 0

    init(_ names: [String]) {
        self.storage = names
    }

    var startIndex: Int { storage.startIndex }
    var endIndex: Int { storage.endIndex }
    func index(after i: Int) -> Int { storage.index(after: i) }
    subscript(position: Int) -> String {
        elementReads += 1
        return storage[position]
    }
}

@Test func timeColumnFitsEightMonospacedGlyphsWithoutExcessPadding() {
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: .wholeInstance,
        resourceNames: ["flood"]
    )
    // 8 monospaced `.caption` glyphs (`23:59:59`) measure 50.0pt on macOS;
    // the legacy layout reserved 64pt.
    #expect(layout.timeWidth >= 8 * LogColumnLayout.monoCharWidth)
    #expect(layout.timeWidth < 64)
}

@Test func shortResourceNamesUseFloorLeavingMostOfNarrowPaneForMessage() {
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: .wholeInstance,
        resourceNames: ["flood", "api", "svc-10", "svc-11"]
    )
    #expect(layout.resourceWidth == LogColumnLayout.minResourceWidth)
    // Message gets the clear majority of the 440pt pane (287pt, ~65%), vs the
    // legacy 119pt (~27%) with the old 220pt fixed Resource column.
    let messageWidth = layout.messageWidth(in: 440)
    #expect(messageWidth > 260)
    #expect(messageWidth > 440 * 0.60)
}

@Test func longResourceNamesAreCappedSoMessageKeepsMajorityAtEveryWidthFrom380Up() {
    let longNames = [
        "api",
        "flood",
        "tenant-metrics-collection",
        "northwind-render-shared-build",
        "extremely-long-kubernetes-deployment-resource-name-that-must-truncate",
    ]

    for paneWidth in [380.0, 440.0, 520.0, 640.0, 940.0, 1400.0] {
        let layout = LogColumnLayout.compute(
            paneWidth: paneWidth,
            scope: .wholeInstance,
            resourceNames: longNames
        )
        let resourceWidth = try! #require(layout.resourceWidth)
        #expect(resourceWidth >= LogColumnLayout.minResourceWidth)
        #expect(resourceWidth <= LogColumnLayout.maxResourceWidth)
        #expect(resourceWidth <= paneWidth * LogColumnLayout.maxResourceWidthFraction)
        #expect(
            layout.messageWidth(in: paneWidth) > paneWidth * 0.50,
            "at paneWidth \(paneWidth), Message should keep >50% of the pane (got \(layout.messageWidth(in: paneWidth)))"
        )
    }
}

@Test func mediumResourceNamesExpandToFitWhenWidePaneHasRoom() {
    let medium = LogColumnLayout.compute(
        paneWidth: 940,
        scope: .wholeInstance,
        resourceNames: ["api", "billing-worker"] // 14 chars -> ceil(14 * 6.25) + 6 = 94pt
    )
    let wider = LogColumnLayout.compute(
        paneWidth: 940,
        scope: .wholeInstance,
        resourceNames: ["api", "tenant-metrics-api"] // 18 chars -> ceil(18 * 6.25) + 6 = 119pt
    )
    let capped = LogColumnLayout.compute(
        paneWidth: 940,
        scope: .wholeInstance,
        resourceNames: ["api", "northwind-render-shared-build"] // 29 chars -> hits 160pt cap
    )

    let mediumWidth = try! #require(medium.resourceWidth)
    let widerWidth = try! #require(wider.resourceWidth)
    let cappedWidth = try! #require(capped.resourceWidth)

    #expect(mediumWidth > LogColumnLayout.minResourceWidth)
    #expect(mediumWidth < widerWidth)
    #expect(widerWidth < cappedWidth)
    #expect(cappedWidth == LogColumnLayout.maxResourceWidth)
}

@Test func emptyResourceNamesFallBackToMinimumResourceColumnWidth() {
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: .wholeInstance,
        resourceNames: []
    )
    #expect(layout.resourceWidth == LogColumnLayout.minResourceWidth)
}

@Test func singleResourceScopeHidesResourceColumnAndGivesSpaceToMessage() {
    let scope = LogScope(resources: ["flood"])!
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: scope,
        resourceNames: ["flood", "northwind-render-shared-build"]
    )
    #expect(!layout.showsResourceColumn)
    #expect(layout.resourceWidth == nil)
    // Indent excludes the resource column and one inter-column gap.
    #expect(layout.messageLeadingIndent == LogColumnLayout.borderWidth + layout.timeWidth + LogColumnLayout.columnSpacing * 2)
    // At 440pt, Message gets 353pt (~80% of the pane).
    #expect(layout.messageWidth(in: 440) > 340)
}

@Test func filteredResourceHidesResourceColumnEvenInWholeInstancePane() {
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: .wholeInstance,
        filteredResource: "api",
        resourceNames: ["api", "flood", "northwind-render-shared-build"]
    )
    #expect(!layout.showsResourceColumn)
    #expect(layout.resourceWidth == nil)
}

@Test func wholeInstancePaneKeepsResourceColumnEvenWhenProjectHasOneResource() {
    // Whole-instance All Logs can still carry tilt-level ("tilt") messages
    // alongside that single declared resource, so the column stays visible.
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: .wholeInstance,
        filteredResource: nil,
        resourceNames: ["api"]
    )
    #expect(layout.showsResourceColumn)
    #expect(layout.resourceWidth == LogColumnLayout.minResourceWidth)
}

@Test func multiResourceScopeSizesOnlyFromItsOwnResourcesNotUnscopedProjectResources() {
    let scope = LogScope(resources: ["api", "web"])!
    let allProjectNames = CountingNameCollection(["api", "web", "northwind-render-shared-build"])

    let layout = LogColumnLayout.compute(
        paneWidth: 940,
        scope: scope,
        resourceNames: allProjectNames
    )
    #expect(layout.showsResourceColumn)
    #expect(layout.resourceWidth == LogColumnLayout.minResourceWidth)
    #expect(
        allProjectNames.elementReads == 0,
        "a multi-resource scope sizes from its own scope.resourceNames and never walks the whole project's list"
    )
}

@Test @MainActor func computingColumnLayoutWalksResourceNamesOnceAndNeverTriggersPaneDetection() {
    let pane = LogPaneModel(streaming: StubLogStreaming(), capacity: 1_000)
    for i in 0..<1_000 {
        pane.receive(LogLine(time: Date(), resource: "svc-\(i % 12 + 10)", level: .info, source: .runtime, message: "line \(i)", spanID: "s"))
    }
    pane.refreshIfNeeded()

    let names = CountingNameCollection((0..<12).map { "svc-\($0 + 10)" })
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: pane.scope,
        filteredResource: pane.filter.resource,
        resourceNames: names
    )
    #expect(layout.resourceWidth == LogColumnLayout.minResourceWidth)
    #expect(names.elementReads == 12, "single O(resources) pass over the resource name list")
    #expect(pane.detectionRecomputeCount == 0, "column layout never triggers log-row detection")
}

@Test func singleResourceScopeSkipsReadingProjectResourceNames() {
    let names = CountingNameCollection(["api", "flood", "northwind-render-shared-build"])
    let layout = LogColumnLayout.compute(
        paneWidth: 440,
        scope: LogScope(resources: ["api"])!,
        resourceNames: names
    )
    #expect(!layout.showsResourceColumn)
    #expect(names.elementReads == 0)
}

@Test @MainActor func logRouterTagsEachPaneWithItsOwnScope() {
    let router = LogRouter(capacity: 100)
    let allLogs = router.pane(for: .wholeInstance)
    let singleScope = LogScope(resources: ["api"])!
    let singlePane = router.pane(for: singleScope)
    let multiScope = LogScope(resources: ["api", "worker"])!
    let multiPane = router.pane(for: multiScope)

    #expect(allLogs.scope == .wholeInstance)
    #expect(singlePane.scope == singleScope)
    #expect(multiPane.scope == multiScope)
}

@Test func columnsScaleWithLogTextWhilePreservingMessageBudget() {
    for size in LogTextSize.allCases {
        let layout = LogColumnLayout.compute(
            paneWidth: 1000, scope: .wholeInstance,
            resourceNames: ["billing-worker"], textSize: size
        )
        // Eight monospaced glyphs in 23:59:59, using the baseline advance.
        #expect(layout.timeWidth == 56 * size.scale)
        #expect(layout.timeWidth >= 8 * 6.25 * size.scale)
        #expect(layout.resourceWidth == ceil(14 * 6.25 * size.scale) + 6 * size.scale)
        #expect(layout.messageWidth(in: 1000) > 500)
        let scoped = LogColumnLayout.compute(
            paneWidth: 440, scope: .wholeInstance, filteredResource: "api",
            resourceNames: ["api"], textSize: size
        )
        #expect(scoped.timeWidth == layout.timeWidth)
        #expect(scoped.resourceWidth == nil)
        let narrow = LogColumnLayout.compute(
            paneWidth: 440, scope: .wholeInstance,
            resourceNames: [String(repeating: "x", count: 80)], textSize: size
        )
        #expect(narrow.resourceWidth! <= 440 * 0.24)
        #expect(narrow.messageWidth(in: 440) > 200)
    }
}
