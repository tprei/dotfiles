import Foundation
import Testing
@testable import Feed

struct FeedFreshnessTests {
    private let now = Date(timeIntervalSince1970: 1_797_700_000)
    private let nowMs = 1_797_700_000_000

    @Test func nineteenMinutesOldIsFresh() throws {
        let feed = try makeFeed(generatedMs: nowMs - 1_140_000, updatedMs: nowMs - 1_140_000)
        #expect(!feed.isStale(at: now))
    }

    @Test func exactlyTwentyMinutesOldIsFresh() throws {
        let feed = try makeFeed(generatedMs: nowMs - 1_200_000, updatedMs: nowMs - 1_200_000)
        #expect(!feed.isStale(at: now))
    }

    @Test func oldGeneratedTimeIsStale() throws {
        let feed = try makeFeed(generatedMs: nowMs - 1_260_000, updatedMs: nowMs - 60_000)
        #expect(feed.isStale(at: now))
    }

    @Test func oldQuotaUpdateIsStaleEvenWhenGeneratedIsFresh() throws {
        let feed = try makeFeed(generatedMs: nowMs - 60_000, updatedMs: nowMs - 1_260_000)
        #expect(feed.isStale(at: now))
    }

    @Test func missingQuotaUpdateFallsBackToGeneratedTime() throws {
        let feed = try makeFeed(generatedMs: nowMs - 1_260_000, updatedMs: nil)
        #expect(feed.isStale(at: now))
    }

    @Test func freshFeedRefreshesOnRegularInterval() throws {
        let feed = try makeFeed(generatedMs: nowMs, updatedMs: nowMs)
        #expect(feed.nextRefresh(after: now) == now.addingTimeInterval(900))
    }

    @Test func refreshAlignsWithStaleBoundaryWhenItComesFirst() throws {
        let feed = try makeFeed(generatedMs: nowMs - 600_000, updatedMs: nowMs)
        #expect(feed.nextRefresh(after: now) == now.addingTimeInterval(600))
    }

    @Test func alreadyStaleFeedRefreshesOnRegularInterval() throws {
        let feed = try makeFeed(generatedMs: nowMs - 1_500_000, updatedMs: nowMs - 1_500_000)
        #expect(feed.nextRefresh(after: now) == now.addingTimeInterval(900))
    }

    private func makeFeed(generatedMs: Int, updatedMs: Int?) throws -> UsageFeed {
        let updated = updatedMs.map { "\($0)" } ?? "null"
        let json = """
        {"schema":3,"generated_at_ms":\(generatedMs),"lock":{"updated_ms":\(updated),"issue":null,"focus":null},"windows":[],"recent":[],"usage":null}
        """
        return try FeedDecoder.decode(Data(json.utf8))
    }
}
