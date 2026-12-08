import Foundation
import Testing
@testable import FulcrumKit

// Local builder — no shared fixtures across test files. Force-unwraps: a
// nil here means the test itself is broken (an empty resource set), which
// should fail loudly rather than be swallowed.
private func scope(_ names: Set<String>) -> LogScope {
    LogScope(resources: names)!
}

// MARK: - Whole instance

@Test func aWholeInstanceScopeTitlesAsAllLogsWithAnEmptyTooltipList() {
    let title = LogScopeTitle(scope: .wholeInstance, budget: 40)
    #expect(title.text == "All Logs")
    #expect(title.fullResourceNames.isEmpty)
}

// MARK: - Exactly one resource

@Test func aSingleResourceScopeTitlesAsThatResourcesNameEvenWhenItExceedsTheBudget() {
    let longName = "an-extremely-long-resource-name-that-does-not-fit-any-reasonable-tab"
    let title = LogScopeTitle(scope: scope([longName]), budget: 10)
    #expect(title.text == longName)
    #expect(title.fullResourceNames == [longName])
}

// MARK: - Several resources, within budget

@Test func namesThatFitTheBudgetJoinInSortedOrder() {
    let title = LogScopeTitle(
        scope: scope(["platform-backend", "auth-api", "auth-redis"]),
        budget: 100
    )
    #expect(title.text == "auth-api, auth-redis, platform-backend")
}

// MARK: - Several resources, overflowing budget — the mutation target

@Test func namesThatOverflowTheBudgetShowAsManyFullNamesAsFitPlusAHiddenCount() {
    // Sorted: "auth-api", "auth-redis", "platform-backend".
    // "auth-api +2" is 11 characters and fits a budget of 12.
    // "auth-api, auth-redis +1" is 24 characters and does not.
    let title = LogScopeTitle(
        scope: scope(["auth-api", "auth-redis", "platform-backend"]),
        budget: 12
    )
    #expect(title.text == "auth-api +2")
}

// MARK: - The tooltip's full list survives truncation

@Test func theFullResourceListIsAvailableEvenWhenTheTitleIsTruncated() {
    let title = LogScopeTitle(
        scope: scope(["auth-api", "auth-redis", "platform-backend"]),
        budget: 12
    )
    #expect(title.fullResourceNames == ["auth-api", "auth-redis", "platform-backend"])
}

// MARK: - Ordering is deterministic, not Set-iteration-order dependent

@Test func theSameResourceSetProducesTheSameTitleRegardlessOfConstructionOrder() {
    let names: Set<String> = ["platform-backend", "auth-api", "auth-redis"]
    var builtInReverseInsertionOrder: Set<String> = []
    for name in names.sorted().reversed() {
        builtInReverseInsertionOrder.insert(name)
    }

    let a = LogScopeTitle(scope: scope(names), budget: 100)
    let b = LogScopeTitle(scope: scope(builtInReverseInsertionOrder), budget: 100)
    #expect(a.text == b.text)
    #expect(a.text == "auth-api, auth-redis, platform-backend")
}

// MARK: - A single very long name cannot produce something absurd

@Test func aFirstNameThatAloneExceedsTheBudgetStillAppearsInFullAlongsideACountOfTheRest() {
    // "0" sorts before "auth-api", so this long name is the one the
    // greedy join must include first.
    let longName = String(repeating: "0", count: 50)
    let title = LogScopeTitle(scope: scope([longName, "auth-api"]), budget: 10)
    #expect(title.text == "\(longName) +1")
    #expect(title.fullResourceNames == [longName, "auth-api"])
}
