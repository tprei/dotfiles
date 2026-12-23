import Feed
import Foundation
import Observation

@MainActor
@Observable
final class UsageStore {
    private(set) var snapshot: Snapshot
    @ObservationIgnored private var state: FeedState
    @ObservationIgnored private var refreshedAt = Date.distantPast
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private let loader: FeedLoader

    init(loader: FeedLoader) {
        self.loader = loader
        state = loader.saved()
        snapshot = Snapshot(state, now: Date())
    }

    func tick() {
        let next = Snapshot(state, now: Date())
        if next != snapshot {
            snapshot = next
        }
    }

    func refresh(ifOlderThan age: TimeInterval = 0) async {
        guard !isRefreshing, Date().timeIntervalSince(refreshedAt) >= age else {
            return
        }
        isRefreshing = true
        state = await loader.refresh()
        refreshedAt = Date()
        isRefreshing = false
        tick()
    }
}

extension FeedLoader {
    static func usageBar(url: URL) -> FeedLoader {
        FeedLoader(
            fetch: { try await FeedClient.fetch(from: url) },
            store: FeedStore {
                let directory = URL.cachesDirectory.appending(path: "dev.thiago.usagebar")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                return directory
            }
        )
    }
}
