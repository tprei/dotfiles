import Foundation
import Testing
@testable import Feed

struct FeedLoaderTests {
    @Test func storeReturnsWhatWasWritten() throws {
        let store = TestSupport.temporaryStore()
        let bytes = Data("cached feed".utf8)
        try store.write(bytes)
        #expect(try store.read() == bytes)
    }

    @Test func storeReadsNilBeforeFirstWrite() throws {
        #expect(try TestSupport.temporaryStore().read() == nil)
    }

    @Test func refreshReturnsLiveFeedAndCachesIt() async throws {
        let data = try TestSupport.fixture("widget-schema3")
        let store = TestSupport.temporaryStore()
        let loader = FeedLoader(fetch: { data }, store: store)
        let state = await loader.refresh()
        #expect(state == .live(try FeedDecoder.decode(data)))
        #expect(try store.read() == data)
    }

    @Test func refreshKeepsLiveFeedWhenCacheIsUnwritable() async throws {
        let data = try TestSupport.fixture("widget-schema3")
        let loader = FeedLoader(fetch: { data }, store: FeedStore { throw FeedError.appGroupUnavailable })
        let state = await loader.refresh()
        #expect(state == .live(try FeedDecoder.decode(data)))
    }

    @Test func failedFetchFallsBackToSavedFeedAsOffline() async throws {
        let data = try TestSupport.fixture("widget-schema3")
        let store = TestSupport.temporaryStore()
        try store.write(data)
        let loader = FeedLoader(fetch: { throw FeedError.httpStatus(503) }, store: store)
        let state = await loader.refresh()
        #expect(state == .offline(try FeedDecoder.decode(data), reason: "Feed returned HTTP 503"))
    }

    @Test func failedFetchWithoutSavedFeedIsUnavailable() async throws {
        let loader = FeedLoader(fetch: { throw FeedError.httpStatus(503) }, store: TestSupport.temporaryStore())
        let state = await loader.refresh()
        #expect(state == .unavailable("Feed returned HTTP 503"))
    }

    @Test func unknownSchemaResponseKeepsCachedFeed() async throws {
        let cached = try TestSupport.fixture("widget-schema3")
        let store = TestSupport.temporaryStore()
        try store.write(cached)
        let schemaFour = Data(#"{"schema":4}"#.utf8)
        let loader = FeedLoader(fetch: { schemaFour }, store: store)
        let state = await loader.refresh()
        #expect(state == .offline(try FeedDecoder.decode(cached), reason: "Feed schema 4 is not supported (expected 2 or 3)"))
        #expect(try store.read() == cached)
    }
}
