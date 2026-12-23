import Feed
import SwiftUI

struct ContentView: View {
    let model: UsageModel

    var body: some View {
        NavigationStack {
            Group {
                switch model.state {
                case .live(let feed), .saved(let feed), .offline(let feed, _):
                    UsageListView(model: model, feed: feed)
                case .unavailable(let reason):
                    ContentUnavailableView {
                        Label("Usage unavailable", systemImage: "chart.bar.xaxis")
                    } description: {
                        Text(reason)
                    } actions: {
                        Button("Try Again") {
                            Task { await model.refresh() }
                        }
                    }
                }
            }
            .navigationTitle("Usage")
            .task { await model.refresh() }
        }
    }
}
