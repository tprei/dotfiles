import Feed
import Foundation

struct Limit: Equatable, Identifiable {
    let id: String
    let name: String
    let used: Double?
    let elapsed: Double?
    let resetAt: Date?
    let runsOutAt: Date?
    let isFull: Bool
    let coversEveryModel: Bool
    let length: Int

    init(_ window: FeedWindow, now: Date) {
        let reset = window.resetMs.map { Date(feedMs: $0) }
        let hasReset = reset.map { $0 <= now } ?? false
        id = window.id
        name = window.short
        used = hasReset ? nil : window.used
        resetAt = hasReset ? nil : reset
        runsOutAt = hasReset ? nil : window.dryAt
        isFull = !hasReset && window.state.isOut(used: window.used)
        coversEveryModel = !window.short.contains(" ")
        length = window.windowMs ?? .max
        if let reset, let windowMs = window.windowMs, !hasReset {
            let remaining = reset.timeIntervalSince(now) * 1000 / Double(windowMs)
            elapsed = min(max(1 - remaining, 0), 1)
        } else {
            elapsed = nil
        }
    }
}

enum Availability: Equatable {
    case open(left: Int)
    case runsOut(Date)
    case blocked(until: Date?)
    case unknown
}

struct Subscription: Equatable, Identifiable {
    let id: String
    let title: String
    let provider: String
    let limits: [Limit]
    let left: Int?
    let availability: Availability

    init?(_ subscription: FeedSubscription, now: Date) {
        let windows = subscription.windows.filter { $0.used != nil || $0.windowMs != nil }
        guard let provider = windows.first?.provider else {
            return nil
        }
        let limits = windows
            .map { Limit($0, now: now) }
            .sorted { ($0.coversEveryModel ? 0 : 1, $0.length, $0.name) < ($1.coversEveryModel ? 0 : 1, $1.length, $1.name) }
        let shared = limits.filter(\.coversEveryModel)
        let deciding = shared.isEmpty ? limits : shared
        id = subscription.id
        title = subscription.title
        self.provider = provider
        self.limits = limits
        left = deciding.compactMap(\.used).max().map { 100 - Int(min($0, 100).rounded(.down)) }
        availability = Self.availability(of: deciding, left: left)
    }

    private static func availability(of limits: [Limit], left: Int?) -> Availability {
        let full = limits.filter(\.isFull)
        if !full.isEmpty {
            let resets = full.compactMap(\.resetAt)
            return .blocked(until: resets.count == full.count ? resets.max() : nil)
        }
        if let runsOutAt = limits.compactMap(\.runsOutAt).min() {
            return .runsOut(runsOutAt)
        }
        guard let left else {
            return .unknown
        }
        return .open(left: left)
    }

    var isBlocked: Bool {
        if case .blocked = availability {
            return true
        }
        return false
    }

    private var order: (Int, Double) {
        switch availability {
        case .open(let left): (0, -Double(left))
        case .runsOut(let date): (1, -date.timeIntervalSince1970)
        case .blocked(let date): (2, date?.timeIntervalSince1970 ?? .infinity)
        case .unknown: (3, 0)
        }
    }

    static func all(in feed: UsageFeed, now: Date) -> [Subscription] {
        feed.subscriptions
            .compactMap { Subscription($0, now: now) }
            .sorted { ($0.order.0, $0.order.1, $0.title) < ($1.order.0, $1.order.1, $1.title) }
    }
}
