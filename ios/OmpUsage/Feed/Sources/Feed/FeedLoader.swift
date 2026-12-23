import Foundation

public enum FeedState: Equatable, Sendable {
    case live(UsageFeed)
    case saved(UsageFeed)
    case offline(UsageFeed, reason: String)
    case unavailable(String)

    public var feed: UsageFeed? {
        switch self {
        case .live(let feed), .saved(let feed), .offline(let feed, _):
            feed
        case .unavailable:
            nil
        }
    }
}

public struct FeedLoader: Sendable {
    private let fetch: @Sendable () async throws -> Data
    private let store: FeedStore

    public static let live = FeedLoader(fetch: { try await FeedClient.fetch() }, store: .appGroup)

    public init(fetch: @escaping @Sendable () async throws -> Data, store: FeedStore) {
        self.fetch = fetch
        self.store = store
    }

    public func saved() -> FeedState {
        do {
            guard let feed = try storedFeed() else {
                return .unavailable("No saved usage yet")
            }
            return .saved(feed)
        } catch {
            return .unavailable("Saved usage unreadable: \(error.localizedDescription)")
        }
    }

    public func refresh() async -> FeedState {
        do {
            let data = try await fetch()
            let feed = try FeedDecoder.decode(data)
            try? store.write(data)
            return .live(feed)
        } catch {
            return fallback(reason: error.localizedDescription)
        }
    }

    private func storedFeed() throws -> UsageFeed? {
        guard let data = try store.read() else {
            return nil
        }
        return try FeedDecoder.decode(data)
    }

    private func fallback(reason: String) -> FeedState {
        do {
            guard let feed = try storedFeed() else {
                return .unavailable(reason)
            }
            return .offline(feed, reason: reason)
        } catch {
            return .unavailable("\(reason). Saved usage unreadable: \(error.localizedDescription)")
        }
    }
}
