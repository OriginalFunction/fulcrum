import Foundation
import Testing
@testable import FulcrumKit

/// Builds a `Resource` stating only the field the test exercises. Routed
/// through `UIResource` like `ProjectModelTests.makeResource` — there is no
/// memberwise `Resource` initializer — but kept as its own private copy per
/// this repo's one-builder-per-file convention.
private func res(_ name: String, group: String? = nil, order: Int = 0) -> Resource {
    Resource(uiResource: UIResource(
        metadata: .init(name: name, resourceVersion: "1", labels: group.map { [$0: $0] }),
        status: .init(
            updateStatus: "ok", runtimeStatus: nil, disableStatus: nil, buildHistory: nil,
            pendingBuildSince: nil, order: order, specs: nil, waiting: nil, endpointLinks: nil
        )
    ))
}

@Suite("ResourceTreeRow")
struct ResourceTreeRowTests {
    // MARK: - depth

    @Test func theRootRowSitsAtDepthZero() {
        let row = ResourceTreeRow.root(displayName: "northwind", health: nil)
        #expect(row.depth == 0)
    }

    @Test func aGroupHeaderSitsAtDepthOne() {
        let row = ResourceTreeRow.group(ResourceGroup(name: "ai", resources: []))
        #expect(row.depth == 1)
    }

    @Test func aResourceInsideANamedGroupSitsAtDepthTwo() {
        let row = ResourceTreeRow.resource(res("ai-api", group: "ai"), groupKey: "ai")
        #expect(row.depth == 2)
    }

    @Test func anUngroupedResourceSitsAtDepthOneLikeAGroupHeaderNotNestedUnderOne() {
        let row = ResourceTreeRow.resource(res("(Tiltfile)"), groupKey: nil)
        #expect(row.depth == 1)
    }

    // MARK: - id uniqueness

    @Test func everyRowsIdIsUniqueAcrossRootGroupsAndResources() {
        let groups = [
            ResourceGroup(name: nil, resources: [res("(Tiltfile)")]),
            ResourceGroup(name: "ai", resources: [res("ai-api", group: "ai"), res("ai-redis", group: "ai")]),
            ResourceGroup(name: "auth", resources: [res("auth-svc", group: "auth")]),
        ]
        let rows = [ResourceTreeRow.root(displayName: "p", health: nil)] + ResourceTreeRow.rows(for: groups)
        let ids = rows.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func theRootRowsIdIsStableAcrossCalls() {
        let a = ResourceTreeRow.root(displayName: "one", health: .ok)
        let b = ResourceTreeRow.root(displayName: "two", health: .error)
        // Identity is "the tree's one root row", not keyed on the name or
        // health it happens to be showing right now.
        #expect(a.id == b.id)
    }

    // MARK: - rows(for:) ordering and shape

    @Test func rowsForPutsTheUngroupedBucketFirstAheadOfNamedGroups() {
        let groups = [
            ResourceGroup(name: "ai", resources: [res("ai-api", group: "ai")]),
            ResourceGroup(name: nil, resources: [res("(Tiltfile)")]),
        ]
        let rows = ResourceTreeRow.rows(for: groups)
        guard case .resource(let first, let key) = rows.first else {
            Issue.record("expected the ungrouped resource first, got \(String(describing: rows.first))")
            return
        }
        #expect(first.name == "(Tiltfile)")
        #expect(key == nil)
    }

    @Test func rowsForEmitsNoHeaderRowForTheUngroupedBucket() {
        let groups = [ResourceGroup(name: nil, resources: [res("(Tiltfile)")])]
        let rows = ResourceTreeRow.rows(for: groups)
        #expect(rows.count == 1)
        #expect(rows.allSatisfy { if case .group = $0 { return false } else { return true } })
    }

    @Test func rowsForEmitsAHeaderThenItsResourcesForANamedGroup() {
        let groups = [ResourceGroup(name: "ai", resources: [res("ai-api", group: "ai"), res("ai-redis", group: "ai")])]
        let rows = ResourceTreeRow.rows(for: groups)
        #expect(rows.count == 3)
        guard case .group(let header) = rows[0] else {
            Issue.record("expected a header row first")
            return
        }
        #expect(header.name == "ai")
        guard case .resource(let r1, let key1) = rows[1], case .resource(let r2, let key2) = rows[2] else {
            Issue.record("expected resource rows after the header")
            return
        }
        #expect(r1.name == "ai-api")
        #expect(r2.name == "ai-redis")
        #expect(key1 == "ai")
        #expect(key2 == "ai")
    }

    @Test func rowsForDoesNotIncludeARootRow() {
        // `ProjectModel.treeRows` prepends the root; `rows(for:)` alone must
        // not — only it knows the project's own display name and health.
        let groups = [ResourceGroup(name: "ai", resources: [res("ai-api", group: "ai")])]
        let rows = ResourceTreeRow.rows(for: groups)
        #expect(rows.allSatisfy { if case .root = $0 { return false } else { return true } })
    }
}
