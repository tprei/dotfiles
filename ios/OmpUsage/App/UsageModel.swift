import Feed
import Observation
import WidgetKit

@MainActor
@Observable
final class UsageModel {
    private let loader: FeedLoader
    private(set) var state: FeedState

    init(loader: FeedLoader) {
        self.loader = loader
        state = loader.saved()
    }

    func refresh() async {
        state = await loader.refresh()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
