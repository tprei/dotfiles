import Feed
import SwiftUI

@MainActor
@main
struct OmpUsageApp: App {
    @State private var model = UsageModel(loader: .live)

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
    }
}
