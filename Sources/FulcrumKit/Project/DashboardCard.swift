import Foundation

/// Only changes to these values require a new card order.
struct DashboardCardOrderKey: Equatable {
    let id: String
    let title: String
    let isRunning: Bool
    let isFailing: Bool

    func precedes(_ other: Self) -> Bool {
        if isRunning != other.isRunning { return isRunning }
        if isFailing != other.isFailing { return isFailing }
        let names = title.localizedStandardCompare(other.title)
        return names == .orderedSame ? id < other.id : names == .orderedAscending
    }
}

/// List metadata and the store reference, without reading resources, summary
/// counts, uptime or file existence. SwiftUI derives `row` inside each card's
/// own body, so a store's watch event never subscribes the parent window.
@MainActor
public struct DashboardCard: Identifiable {
    public let id: String
    public let title: String
    public let tiltfilePath: String?
    public let store: InstanceStore?
    private let recent: RecentProject?
    let orderKey: DashboardCardOrderKey

    init(id: String, title: String, tiltfilePath: String?, store: InstanceStore?, recent: RecentProject?) {
        self.id = id
        self.title = title
        self.tiltfilePath = tiltfilePath
        self.store = store
        self.recent = recent
        orderKey = DashboardCardOrderKey(id: id, title: title, isRunning: store != nil,
                                         isFailing: store?.dashboardHasFailures ?? false)
    }

    public func row(fileExists: (String) -> Bool) -> WelcomeProjectRow {
        WelcomeProjectRow(
            id: id, title: title, tiltfilePath: tiltfilePath, isRunning: store != nil, health: nil,
            linkState: TiltfileLinkState.resolve(tiltfilePath: tiltfilePath, fileExists: fileExists),
            summary: store?.dashboardSummary, port: store?.instance.webPort,
            startedAt: store?.startedAt, lastSeen: recent?.lastSeen
        )
    }
}
