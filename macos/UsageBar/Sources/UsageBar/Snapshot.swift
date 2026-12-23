import Feed
import Foundation

struct Notice: Equatable {
    let title: String
    let detail: String?
}

struct BarLabel: Equatable {
    enum Tone {
        case normal
        case runningOut
        case blocked
        case problem
    }

    let text: String
    let tone: Tone
}

struct Snapshot: Equatable {
    let now: Date
    let subscriptions: [Subscription]
    let notice: Notice?
    let spend: FeedUsageTotal?
    let bar: BarLabel

    init(_ state: FeedState, now: Date) {
        self.now = now
        subscriptions = state.feed.map { Subscription.all(in: $0, now: now) } ?? []
        notice = Self.notice(for: state, now: now)
        spend = state.feed?.usage?.total
        bar = Self.bar(for: subscriptions, feed: state.feed, now: now)
    }

    private static func notice(for state: FeedState, now: Date) -> Notice? {
        switch state {
        case .unavailable(let reason):
            return Notice(title: "No usage data", detail: reason)
        case .offline(let feed, let reason):
            return Notice(title: "Update failed, showing \(TimeText.moment(feed.updatedAt, now: now))", detail: reason)
        case .live(let feed), .saved(let feed):
            if let issue = feed.lock.issue {
                let shown = feed.quotaUpdatedAt.map { ", showing \(TimeText.moment($0, now: now))" } ?? ""
                return Notice(title: issue + shown, detail: nil)
            }
            guard feed.isStale(at: now) else {
                return nil
            }
            let oldest = min(feed.generatedAt, feed.updatedAt)
            return Notice(title: "Last updated \(TimeText.span(from: oldest, to: now)) ago", detail: nil)
        }
    }

    private static func bar(for subscriptions: [Subscription], feed: UsageFeed?, now: Date) -> BarLabel {
        guard let feed, !(subscriptions.isEmpty && feed.lock.issue != nil) else {
            return BarLabel(text: "No usage data", tone: .problem)
        }
        let label = quotaLabel(for: subscriptions, now: now)
        let needsAttention = feed.lock.issue != nil || feed.isStale(at: now)
        return needsAttention ? BarLabel(text: label.text, tone: .problem) : label
    }

    private static func quotaLabel(for subscriptions: [Subscription], now: Date) -> BarLabel {
        let tomorrow = now.addingTimeInterval(86400)
        let runningOut = subscriptions.compactMap { subscription -> (String, Date)? in
            guard case .runsOut(let date) = subscription.availability, date < tomorrow else {
                return nil
            }
            return (subscription.title, date)
        }
        if let (title, date) = runningOut.min(by: { $0.1 < $1.1 }) {
            return BarLabel(text: "\(title) out in \(TimeText.span(from: now, to: date))", tone: .runningOut)
        }
        let usable = subscriptions.filter { !$0.isBlocked }.compactMap { subscription in
            subscription.left.map { (subscription.title, $0) }
        }
        if let (title, left) = usable.min(by: { $0.1 < $1.1 }) {
            return BarLabel(text: "\(title) \(left)% left", tone: .normal)
        }
        guard let blocked = subscriptions.first(where: \.isBlocked) else {
            return BarLabel(text: "No limits", tone: .normal)
        }
        guard case .blocked(let until?) = blocked.availability else {
            return BarLabel(text: "\(blocked.title) used up", tone: .blocked)
        }
        return BarLabel(text: "\(blocked.title) back \(TimeText.moment(until, now: now))", tone: .blocked)
    }
}
