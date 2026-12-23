import Feed
import Foundation
import Testing
@testable import UsageBar

private let nowMs = 1_797_700_000_000
private let now = Date(feedMs: nowMs)
private let minute = 60_000
private let hour = 3_600_000
private let day = 86_400_000

private func window(
    _ provider: String, _ short: String, used: Double?, state: String = "on_pace",
    resetIn: Int? = 2 * hour, outIn: Int? = nil, length: Int? = 5 * hour, account: String = ""
) -> String {
    func json(_ value: Int?) -> String { value.map(String.init) ?? "null" }
    return """
    {"provider":"\(provider)","account":"\(account)","label":"\(account) \(short)","short":"\(short)",
     "used":\(used.map { "\($0)" } ?? "null"),"reset_ms":\(json(resetIn.map { nowMs + $0 })),
     "cutoff_ms":\(json(outIn.map { nowMs + $0 })),"window_ms":\(json(length)),"signal":"normal","state":"\(state)"}
    """
}

private func feed(_ windows: [String], issue: String? = nil, updatedAgo: Int = minute) throws -> UsageFeed {
    let json = """
    {"schema":3,"generated_at_ms":\(nowMs - updatedAgo),"recent":[],"usage":null,"windows":[\(windows.joined(separator: ","))],
     "lock":{"updated_ms":\(nowMs - updatedAgo),"issue":\(issue.map { "\"\($0)\"" } ?? "null"),"focus":null}}
    """
    return try FeedDecoder.decode(Data(json.utf8))
}

private func snapshot(_ windows: [String]) throws -> Snapshot {
    Snapshot(.live(try feed(windows)), now: now)
}

struct AvailabilityTests {
    @Test func usableSubscriptionsComeFirstAndBlockedLast() throws {
        let result = try snapshot([
            window("openai-codex", "7d", used: 100, state: "exhausted", resetIn: 3 * day, length: 7 * day),
            window("anthropic", "5h", used: 85, state: "run_out", outIn: 27 * minute),
            window("zai", "5h", used: 9),
        ])
        #expect(result.subscriptions.map(\.title) == ["ZAI", "Claude", "Codex"])
        #expect(result.subscriptions.map(\.availability) == [
            .open(left: 91),
            .runsOut(Date(feedMs: nowMs + 27 * minute)),
            .blocked(until: Date(feedMs: nowMs + 3 * day)),
        ])
    }

    @Test func blockedUntilTheLastFullWindowResets() throws {
        let result = try snapshot([
            window("anthropic", "5h", used: 100, state: "exhausted", resetIn: hour),
            window("anthropic", "7d", used: 100, state: "exhausted", resetIn: 2 * day, length: 7 * day),
        ])
        #expect(result.subscriptions[0].availability == .blocked(until: Date(feedMs: nowMs + 2 * day)))
    }

    @Test func fullModelLimitDoesNotBlockTheSubscription() throws {
        let result = try snapshot([
            window("anthropic", "Fable 7d", used: 100, state: "exhausted", length: 7 * day),
            window("anthropic", "5h", used: 40),
        ])
        #expect(result.subscriptions[0].availability == .open(left: 60))
        #expect(result.subscriptions[0].limits.map(\.name) == ["5h", "Fable 7d"])
    }

    @Test func windowPastItsResetStopsBlocking() throws {
        let result = try snapshot([window("zai", "5h", used: 100, state: "exhausted", resetIn: -minute)])
        #expect(result.subscriptions[0].availability == .unknown)
        #expect(result.subscriptions[0].limits[0].used == nil)
    }

    @Test func paceThatOutlivesTheResetIsNotARunOut() throws {
        let result = try snapshot([window("zai", "5h", used: 9, state: "gated", resetIn: hour, outIn: 2 * hour)])
        #expect(result.subscriptions[0].availability == .open(left: 91))
    }

    @Test func elapsedMarksHowMuchOfTheWindowHasPassed() throws {
        let result = try snapshot([window("zai", "5h", used: 9, resetIn: hour)])
        #expect(abs(try #require(result.subscriptions[0].limits[0].elapsed) - 0.8) < 0.0001)
    }

    @Test func tokenOnlyProvidersAreLeftOut() throws {
        let result = try snapshot([window("opencode-go", "tokens", used: nil, resetIn: nil, length: nil)])
        #expect(result.subscriptions.isEmpty)
    }

    @Test func accountsOfOneProviderStaySeparate() throws {
        let result = try snapshot([
            window("anthropic", "5h", used: 10, account: "#1"),
            window("anthropic", "5h", used: 30, account: "#2"),
        ])
        #expect(result.subscriptions.map(\.title) == ["Claude #1", "Claude #2"])
    }
}

struct BarLabelTests {
    @Test func warnsAboutTheFirstToRunOutWithinADay() throws {
        let result = try snapshot([
            window("openai-codex", "7d", used: 100, state: "exhausted", resetIn: 3 * day, length: 7 * day),
            window("anthropic", "5h", used: 85, state: "run_out", outIn: 27 * minute),
        ])
        #expect(result.bar == BarLabel(text: "Claude out in 27m", tone: .runningOut))
    }

    @Test func distantRunOutShowsWhatIsLeft() throws {
        let result = try snapshot([
            window("zai", "7d", used: 74, state: "run_out", resetIn: 4 * day, outIn: 2 * day, length: 7 * day),
            window("anthropic", "5h", used: 10),
        ])
        #expect(result.bar == BarLabel(text: "ZAI 26% left", tone: .normal))
    }

    @Test func everythingBlockedNamesTheFirstToReturn() throws {
        let result = try snapshot([
            window("openai-codex", "7d", used: 100, state: "exhausted", resetIn: 9 * day, length: 7 * day),
            window("anthropic", "5h", used: 100, state: "exhausted", resetIn: 8 * day),
        ])
        #expect(result.bar.tone == .blocked)
        #expect(result.bar.text.hasPrefix("Claude back "))
    }

    @Test func staleOrFailedReadingsTurnTheIconIntoAProblem() throws {
        let windows = [window("zai", "5h", used: 9)]
        #expect(Snapshot(.live(try feed(windows, updatedAgo: 21 * minute)), now: now).bar.tone == .problem)
        #expect(Snapshot(.live(try feed(windows, issue: "OMP usage unavailable")), now: now).bar.tone == .problem)
        #expect(Snapshot(.offline(try feed(windows), reason: "timeout"), now: now).bar.tone == .normal)
        let noData = BarLabel(text: "No usage data", tone: .problem)
        #expect(Snapshot(.unavailable("timeout"), now: now).bar == noData)
        #expect(Snapshot(.live(try feed([], issue: "OMP usage unavailable")), now: now).bar == noData)
    }
}

struct NoticeTests {
    @Test func freshFeedHasNoNotice() throws {
        #expect(Snapshot(.live(try feed([])), now: now).notice == nil)
    }

    @Test func failuresSayWhatIsShown() throws {
        let old = Snapshot(.live(try feed([], updatedAgo: 35 * minute)), now: now)
        #expect(old.notice == Notice(title: "Last updated 35m ago", detail: nil))
        let offline = Snapshot(.offline(try feed([]), reason: "timeout"), now: now)
        #expect(offline.notice?.title.hasPrefix("Update failed, showing ") == true)
        #expect(offline.notice?.detail == "timeout")
        #expect(Snapshot(.unavailable("timeout"), now: now).notice == Notice(title: "No usage data", detail: "timeout"))
    }
}

struct TimeTextTests {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    @Test(arguments: [(30, "1m"), (27 * 60, "27m"), (3600, "1h"), (6600, "1h 50m"), (86400, "1d"), (136_800, "1d 14h"), (-60, "1m")])
    func spans(seconds: Int, expected: String) {
        #expect(TimeText.span(from: now, to: now.addingTimeInterval(TimeInterval(seconds))) == expected)
    }

    @Test func momentsGetCoarserWithDistance() {
        let noon = Date(timeIntervalSince1970: 1_798_027_200)
        #expect(TimeText.moment(noon.addingTimeInterval(3600), now: noon, calendar: utc) == "13:00")
        #expect(TimeText.moment(noon.addingTimeInterval(86400), now: noon, calendar: utc) == "Thu 12:00")
        #expect(TimeText.moment(noon.addingTimeInterval(7 * 86400), now: noon, calendar: utc) == "30 Dec")
    }
}
