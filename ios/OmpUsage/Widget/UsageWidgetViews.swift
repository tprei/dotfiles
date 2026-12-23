import Feed
import SwiftUI
import WidgetKit

struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: UsageEntry

    var body: some View {
        switch family {
        case .systemSmall:
            SmallUsageView(state: entry.state, now: entry.date)
                .containerBackground(.fill.tertiary, for: .widget)
        case .systemMedium:
            MediumUsageView(state: entry.state, now: entry.date)
                .containerBackground(.fill.tertiary, for: .widget)
        case .accessoryCircular:
            CircularUsageView(state: entry.state, now: entry.date)
        case .accessoryRectangular:
            RectangularUsageView(state: entry.state, now: entry.date)
        case .accessoryInline:
            InlineUsageView(state: entry.state, now: entry.date)
        default:
            EmptyView()
        }
    }
}

struct SmallUsageView: View {
    let state: FeedState
    let now: Date

    var body: some View {
        if let feed = state.feed {
            VStack(alignment: .leading, spacing: 4) {
                if let focus = feed.lock.focus {
                    Text(focus.provider)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(FeedFormat.percent(focus.used))
                        .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(focus.accent)
                    Text("\(focus.window) · \(focus.state.title)")
                        .font(.caption)
                    if let reset = focus.resetMs {
                        Text("Resets \(Date(feedMs: reset), style: .relative)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(feed.lock.issue == nil ? "No limit reported" : "Usage unavailable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                WidgetFooter(feed: feed, state: state, now: now)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if case .unavailable(let reason) = state {
            UnavailableMessage(reason: reason)
        }
    }
}

struct MediumUsageView: View {
    let state: FeedState
    let now: Date

    var body: some View {
        if let feed = state.feed {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(feed.windows.filter { $0.used != nil }.prefix(4)) { window in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(window.label)
                                .lineLimit(1)
                            Spacer()
                            Text(FeedFormat.percent(window.used))
                                .monospacedDigit()
                        }
                        .font(.caption)
                        ProgressView(value: FeedFormat.fraction(window.used))
                            .tint(window.accent)
                    }
                }
                Spacer(minLength: 0)
                WidgetFooter(feed: feed, state: state, now: now)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if case .unavailable(let reason) = state {
            UnavailableMessage(reason: reason)
        }
    }
}

struct CircularUsageView: View {
    let state: FeedState
    let now: Date

    var body: some View {
        if let focus = state.feed?.lock.focus {
            Gauge(value: FeedFormat.fraction(focus.used)) {
                if state.warning(at: now) == nil {
                    Text(focus.provider)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
            } currentValueLabel: {
                Text(FeedFormat.percent(focus.used))
            }
            .gaugeStyle(.accessoryCircular)
        } else if state.warning(at: now) == nil {
            Text("—")
        } else {
            Image(systemName: "exclamationmark.triangle.fill")
        }
    }
}

struct RectangularUsageView: View {
    let state: FeedState
    let now: Date

    var body: some View {
        if let feed = state.feed {
            VStack(alignment: .leading, spacing: 2) {
                if let focus = feed.lock.focus {
                    Text(focus.provider)
                        .font(.headline)
                    Text("\(focus.window) \(FeedFormat.percent(focus.used))")
                        .font(.caption)
                    ProgressView(value: FeedFormat.fraction(focus.used))
                } else {
                    Text(feed.lock.issue == nil ? "No limit reported" : "Usage unavailable")
                        .font(.headline)
                }
                if let warning = state.warning(at: now) {
                    Text(warning)
                        .font(.caption2)
                        .lineLimit(1)
                }
            }
        } else {
            Text("Usage unavailable")
        }
    }
}

struct InlineUsageView: View {
    let state: FeedState
    let now: Date

    var body: some View {
        if let focus = state.feed?.lock.focus {
            if state.warning(at: now) == nil {
                Text("\(focus.provider) \(FeedFormat.percent(focus.used))")
            } else {
                Label("\(focus.provider) \(FeedFormat.percent(focus.used))", systemImage: "exclamationmark.triangle.fill")
            }
        } else {
            Text("Usage unavailable")
        }
    }
}

struct WidgetFooter: View {
    let feed: UsageFeed
    let state: FeedState
    let now: Date

    var body: some View {
        if let issue = feed.lock.issue {
            Text(issue)
        } else if let notice = state.notice(at: now) {
            Text(notice)
        } else {
            Text("Updated \(feed.updatedAt, style: .relative)")
        }
    }
}

struct UnavailableMessage: View {
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Usage unavailable")
                .font(.headline)
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
    }
}
