import AppKit

@MainActor
final class WorkspaceSwitcher {
    private let sheet = WallpaperSheet()
    private var pending: [SwipeDirection] = []
    private(set) var isSwitching = false

    func go(_ direction: SwipeDirection) {
        pending.append(direction)
        guard !isSwitching else { return }
        isSwitching = true
        Task {
            while !pending.isEmpty {
                let next = pending.removeFirst()
                if let screen = NSScreen.main, hasWindows(screen) {
                    sheet.show(on: screen)
                }
                do {
                    try await Aerospace.switchWorkspace(next)
                } catch {
                    NSLog("could not switch workspace: %@", error.localizedDescription)
                }
            }
            sheet.hideSoon()
            isSwitching = false
        }
    }

    private func hasWindows(_ screen: NSScreen) -> Bool {
        guard let displayID = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID,
              let windows = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[CFString: Any]]
        else { return false }
        let display = CGDisplayBounds(displayID)
        return windows.contains { info in
            guard info[kCGWindowLayer] as? Int == 0,
                  let bounds = info[kCGWindowBounds] as? [String: CGFloat],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return display.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
    }
}
