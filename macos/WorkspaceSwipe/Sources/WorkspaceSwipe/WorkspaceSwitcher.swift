import AppKit

@MainActor
final class WorkspaceSwitcher {
    private static let settleLimit: Duration = .milliseconds(600)
    private static let settlePoll: Duration = .milliseconds(8)

    private let sheet = WallpaperSheet()
    private var pending: [SwipeDirection] = []
    private(set) var isSwitching = false

    func go(_ direction: SwipeDirection) {
        pending.append(direction)
        guard !isSwitching else { return }
        isSwitching = true
        Task {
            let screen = NSScreen.main
            let bounds = screen.flatMap(displayBounds)
            if let screen, let bounds,
               WindowPlacement.currentWindows().values.contains(where: { $0.isShowing(in: bounds) }) {
                sheet.show(on: screen)
            }
            while !pending.isEmpty {
                do {
                    try await Aerospace.switchWorkspace(pending.removeFirst())
                    if let screen, let bounds, pending.isEmpty {
                        try await waitForWindows(on: screen, bounds)
                    }
                } catch {
                    NSLog("could not switch workspace: %@", error.localizedDescription)
                }
            }
            sheet.hide()
            isSwitching = false
        }
    }

    private func displayBounds(_ screen: NSScreen) -> CGRect? {
        (screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID).map(CGDisplayBounds)
    }

    private func waitForWindows(on screen: NSScreen, _ bounds: CGRect) async throws {
        guard let index = NSScreen.screens.firstIndex(of: screen) else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + Self.settleLimit
        let placement = WindowPlacement(
            rows: try await Aerospace.windows(), screenID: index + 1, screen: bounds
        )
        while pending.isEmpty, clock.now < deadline, !placement.isSettled(WindowPlacement.currentWindows()) {
            try await Task.sleep(for: Self.settlePoll)
        }
    }
}
