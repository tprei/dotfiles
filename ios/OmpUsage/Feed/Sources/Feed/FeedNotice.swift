import Foundation

extension FeedState {
    public func notice(at now: Date) -> String? {
        switch self {
        case .live(let feed):
            feed.isStale(at: now) ? "Stale: quota data is older than 20 minutes" : nil
        case .saved(let feed):
            feed.isStale(at: now) ? "Saved usage, stale" : "Saved usage"
        case .offline(let feed, let reason):
            feed.isStale(at: now) ? "Offline, stale: \(reason)" : "Offline: \(reason)"
        case .unavailable(let reason):
            reason
        }
    }

    public func warning(at now: Date) -> String? {
        if let issue = feed?.lock.issue {
            return issue
        }
        switch self {
        case .live(let feed), .saved(let feed):
            return feed.isStale(at: now) ? "Stale" : nil
        case .offline(let feed, _):
            return feed.isStale(at: now) ? "Offline, stale" : "Offline"
        case .unavailable:
            return nil
        }
    }
}
