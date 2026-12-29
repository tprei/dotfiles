import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let switcher = WorkspaceSwitcher()
    private lazy var tap = GestureTap { [switcher] direction in switcher.go(direction) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard tap.start() else {
            NSLog("waiting for Input Monitoring access")
            CGRequestListenEventAccess()
            restart(afterSeconds: 10)
            return
        }
        NSLog("listening for three-finger swipes")
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    @objc private func didWake() {
        restart(afterSeconds: 3)
    }

    private func restart(afterSeconds delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            if switcher.isSwitching {
                restart(afterSeconds: 1)
            } else {
                exit(EXIT_SUCCESS)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
