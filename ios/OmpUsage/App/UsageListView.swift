import Charts
import Feed
import SwiftUI

struct UsageListView: View {
    let model: UsageModel
    let feed: UsageFeed

    var body: some View {
        List {
            if let issue = feed.lock.issue {
                Section {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(FeedPalette.hot)
                        .listRowBackground(FeedPalette.hot.opacity(0.15))
                }
            }
            statusSection
            ForEach(feed.subscriptions) { subscription in
                Section(subscription.title) {
                    ForEach(subscription.windows) { window in
                        WindowRowView(window: window)
                    }
                }
            }
            if feed.windows.isEmpty, feed.lock.issue == nil {
                Section {
                    Text("No provider reports a limit")
                        .foregroundStyle(.secondary)
                }
            }
            if let usage = feed.usage {
                usageSection(usage)
            }
            if !feed.recent.isEmpty {
                recentSection
            }
        }
        .refreshable { await model.refresh() }
    }

    private var statusSection: some View {
        Section {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 6) {
                    Text("Updated \(feed.updatedAt, style: .relative)")
                    if let notice = model.state.notice(at: context.date) {
                        Text(notice)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func usageSection(_ usage: FeedUsage) -> some View {
        Section {
            Chart(usage.bars) { bar in
                BarMark(x: .value("Hour", bar.start, unit: .hour), y: .value("Tokens", bar.tokens))
                    .foregroundStyle(by: .value("Provider", bar.provider))
            }
            .frame(height: 140)
            Chart(usage.bars) { bar in
                BarMark(x: .value("Hour", bar.start, unit: .hour), y: .value("USD", bar.usd))
                    .foregroundStyle(by: .value("Provider", bar.provider))
            }
            .frame(height: 140)
        } header: {
            Text("Last 24 hours")
        } footer: {
            Text("\(FeedFormat.tokens(usage.total.tokens)) tokens, \(FeedFormat.dollars(usage.total.estimatedUsd)) estimated")
        }
    }

    private var recentSection: some View {
        Section("Recent") {
            ForEach(Array(feed.recent.enumerated()), id: \.offset) { _, session in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(FeedProvider.name(for: session.provider))
                        Text([session.model ?? "Unknown model", session.project].compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(FeedFormat.tokens(session.tokens))
                            .monospacedDigit()
                        Text(session.at, style: .relative)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
