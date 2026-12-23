import AppKit
import Feed
import notify

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let interval: Duration = .seconds(60)
    private let store: UsageStore
    private let bar = BarItem()
    private lazy var panel = PanelController(store: store, bar: bar)

    override init() {
        let url = UserDefaults.standard.string(forKey: "feedURL").flatMap(URL.init(string:)) ?? FeedClient.endpoint
        store = UsageStore(loader: .usageBar(url: url))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        listen("dev.thiago.usagebar.toggle") { $0.toggle() }
        listen("dev.thiago.usagebar.restore") { $0.restore() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        Task {
            await bar.show(store.snapshot.bar)
            panel.warmUp()
            while !Task.isCancelled {
                await update()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    private func toggle() {
        store.tick()
        panel.toggle()
        if panel.isVisible {
            Task { await update(ifOlderThan: 10) }
        }
    }

    private func restore() {
        bar.forget()
        Task { await bar.show(store.snapshot.bar) }
    }

    @objc private func didWake() {
        Task { await update() }
    }

    private func update(ifOlderThan age: TimeInterval = 0) async {
        store.tick()
        await store.refresh(ifOlderThan: age)
        await bar.show(store.snapshot.bar)
        if panel.isVisible {
            panel.place()
        }
    }

    private func listen(_ name: String, action: @escaping @MainActor (AppDelegate) -> Void) {
        var token: Int32 = 0
        let status = notify_register_dispatch(name, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self {
                    action(self)
                }
            }
        }
        if status != NOTIFY_STATUS_OK {
            NSLog("could not listen for %@: %u", name, status)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
