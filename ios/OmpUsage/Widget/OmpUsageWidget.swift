import Feed
import SwiftUI
import WidgetKit

struct OmpUsageWidget: Widget {
    private let kind = "OmpUsageWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: UsageTimelineProvider()) { entry in
            UsageWidgetView(entry: entry)
        }
        .configurationDisplayName("OMP Usage")
        .description("Quota windows and recent token use.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct UsageEntry: TimelineEntry, Sendable {
    let date: Date
    let state: FeedState
}

struct UsageTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> UsageEntry {
        UsageEntry(date: .now, state: .unavailable("Loading usage"))
    }

    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        completion(UsageEntry(date: .now, state: FeedLoader.live.saved()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<UsageEntry>) -> Void) {
        Task {
            let state = await FeedLoader.live.refresh()
            let now = Date.now
            let nextRefresh = state.feed?.nextRefresh(after: now) ?? now.addingTimeInterval(FeedFreshness.refreshInterval)
            completion(Timeline(entries: [UsageEntry(date: now, state: state)], policy: .after(nextRefresh)))
        }
    }
}
