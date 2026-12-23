import Foundation

public enum FeedFreshness {
    public static let staleAfter: TimeInterval = 20 * 60
    public static let refreshInterval: TimeInterval = 15 * 60
}

extension UsageFeed {
    private var oldestDataAt: Date {
        min(generatedAt, quotaUpdatedAt ?? generatedAt)
    }

    public func isStale(at now: Date) -> Bool {
        now.timeIntervalSince(oldestDataAt) > FeedFreshness.staleAfter
    }

    public func nextRefresh(after now: Date) -> Date {
        let regular = now.addingTimeInterval(FeedFreshness.refreshInterval)
        let staleAt = oldestDataAt.addingTimeInterval(FeedFreshness.staleAfter)
        guard staleAt > now, staleAt < regular else {
            return regular
        }
        return staleAt
    }
}
