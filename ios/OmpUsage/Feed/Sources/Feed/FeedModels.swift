import Foundation

public struct UsageFeed: Decodable, Equatable, Sendable {
    public let generatedAtMs: Int
    public let lock: FeedLock
    public let windows: [FeedWindow]
    public let recent: [FeedSession]
    public let usage: FeedUsage?

    public var generatedAt: Date {
        Date(feedMs: generatedAtMs)
    }

    public var quotaUpdatedAt: Date? {
        lock.updatedMs.map { Date(feedMs: $0) }
    }

    public var updatedAt: Date {
        quotaUpdatedAt ?? generatedAt
    }
}

public struct FeedLock: Decodable, Equatable, Sendable {
    public let updatedMs: Int?
    public let issue: String?
    public let focus: FeedLockEntry?
}

public struct FeedLockEntry: Decodable, Equatable, Sendable {
    public let provider: String
    public let window: String
    public let used: Double?
    public let state: FeedWindowState
    public let resetMs: Int?
}

public struct FeedWindow: Decodable, Equatable, Identifiable, Sendable {
    public let provider: String
    public let account: String
    public let label: String
    public let short: String
    public let used: Double?
    public let resetMs: Int?
    public let cutoffMs: Int?
    public let windowMs: Int?
    public let state: FeedWindowState
    public let signal: FeedWindowSignal

    public var id: String {
        "\(provider)|\(account)|\(label)"
    }
}

public struct FeedSession: Decodable, Equatable, Sendable {
    public let provider: String
    public let model: String?
    public let project: String?
    public let atMs: Int
    public let tokens: Int

    public var at: Date {
        Date(feedMs: atMs)
    }
}

public struct FeedUsage: Decodable, Equatable, Sendable {
    public let endMs: Int
    public let hourMs: Int
    public let total: FeedUsageTotal
    public let providers: [FeedProviderUsage]
}

public struct FeedUsageTotal: Decodable, Equatable, Sendable {
    public let tokens: Int
    public let estimatedUsd: Double
}

public struct FeedProviderUsage: Decodable, Equatable, Sendable {
    public let provider: String
    public let tokensByHour: [Int]
    public let usdByHour: [Double]
}

public enum FeedWindowState: String, Decodable, Equatable, Sendable {
    case exhausted
    case runOut = "run_out"
    case gated
    case hot
    case near
    case onPace = "on_pace"
    case spare
    case unknown
}

public enum FeedWindowSignal: String, Decodable, Equatable, Sendable {
    case hot
    case opportunity
    case normal
}

public extension Date {
    init(feedMs: Int) {
        self.init(timeIntervalSince1970: TimeInterval(feedMs) / 1000)
    }
}
