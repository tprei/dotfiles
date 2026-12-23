import Foundation
import Testing
@testable import Feed

struct FeedDecodingTests {
    @Test func decodesSchemaThreeFixture() throws {
        let feed = try FeedDecoder.decode(TestSupport.fixture("widget-schema3"))
        #expect(feed.lock.issue == nil)
        #expect(feed.lock.focus?.provider == "Codex")
        #expect(feed.lock.focus?.resetMs == 1_798_141_751_000)
        #expect(feed.windows.count == 11)
        #expect(feed.windows[2].label == "Claude 5 Hour")
        #expect(feed.windows[2].used == 66)
        #expect(feed.windows[2].state == .runOut)
        #expect(feed.windows[2].cutoffMs == 1_797_704_208_548)
        #expect(feed.windows[8].label == "Tokens")
        #expect(feed.windows[8].used == nil)
        #expect(feed.recent.count == 60)
    }

    @Test func decodesIssueFixtureKeepingLastGoodQuota() throws {
        let feed = try FeedDecoder.decode(TestSupport.fixture("widget-issue"))
        #expect(feed.lock.issue == "OMP usage unavailable")
        #expect(feed.lock.updatedMs == 1_797_699_160_897)
        #expect(feed.lock.focus?.provider == "Codex")
        #expect(feed.windows.count == 11)
        #expect(feed.windows[2].used == 66)
    }

    @Test(arguments: [1, 4]) func rejectsUnknownSchema(schema: Int) throws {
        let data = Data(#"{"schema":\#(schema),"generated_at_ms":1,"lock":{"updated_ms":null,"issue":null,"focus":null},"windows":[],"recent":[],"usage":null}"#.utf8)
        #expect(throws: FeedError.unsupportedSchema(schema)) {
            _ = try FeedDecoder.decode(data)
        }
    }

    @Test func decodesSchemaTwoWithSessionTitles() throws {
        let data = Data("""
        {"schema":2,"generated_at_ms":1797700000000,"lock":{"updated_ms":1797700000000,"issue":null,"focus":null},"windows":[],"recent":[{"title":"Private","provider":"zai","model":"glm-5.3","project":null,"at_ms":1797700000000,"tokens":5}],"usage":null}
        """.utf8)
        let feed = try FeedDecoder.decode(data)
        #expect(feed.recent.map(\.tokens) == [5])
    }

    @Test func decodesNoGoodRunAsIssueWithoutQuota() throws {
        let data = Data("""
        {"schema":3,"generated_at_ms":1797700000000,"lock":{"updated_ms":null,"issue":"OMP usage unavailable","focus":null},"windows":[],"recent":[],"usage":null}
        """.utf8)
        let feed = try FeedDecoder.decode(data)
        #expect(feed.lock.updatedMs == nil)
        #expect(feed.lock.issue == "OMP usage unavailable")
        #expect(feed.lock.focus == nil)
        #expect(feed.windows.isEmpty)
        #expect(feed.usage == nil)
    }
}
