import Foundation

public struct FeedSubscription: Equatable, Identifiable, Sendable {
    public let name: String
    public let account: String
    public let windows: [FeedWindow]

    public var id: String {
        "\(name)|\(account)"
    }

    public var title: String {
        account.isEmpty ? name : "\(name) \(account)"
    }
}

extension UsageFeed {
    public var subscriptions: [FeedSubscription] {
        var order: [SubscriptionKey] = []
        var grouped: [SubscriptionKey: [FeedWindow]] = [:]
        for window in windows {
            let key = SubscriptionKey(name: FeedProvider.name(for: window.provider), account: window.account)
            if grouped[key] == nil {
                order.append(key)
            }
            grouped[key, default: []].append(window)
        }
        return order.map { key in
            FeedSubscription(name: key.name, account: key.account, windows: grouped[key, default: []])
        }
    }
}

private struct SubscriptionKey: Hashable {
    let name: String
    let account: String
}

public struct FeedUsageBar: Equatable, Identifiable, Sendable {
    public let id: String
    public let start: Date
    public let provider: String
    public let tokens: Int
    public let usd: Double
}

extension FeedUsage {
    public var bars: [FeedUsageBar] {
        providers.flatMap { provider -> [FeedUsageBar] in
            let name = FeedProvider.name(for: provider.provider)
            let hours = provider.tokensByHour.count
            return zip(provider.tokensByHour, provider.usdByHour).enumerated().map { index, hour in
                FeedUsageBar(
                    id: "\(provider.provider)|\(index)",
                    start: Date(feedMs: endMs - (hours - index) * hourMs),
                    provider: name,
                    tokens: hour.0,
                    usd: hour.1
                )
            }
        }
    }
}
