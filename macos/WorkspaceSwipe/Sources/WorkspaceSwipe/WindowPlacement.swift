import CoreGraphics

struct WindowState {
    let frame: CGRect
    let isOnscreen: Bool

    func isShowing(in screen: CGRect) -> Bool {
        isOnscreen && screen.contains(CGPoint(x: frame.midX, y: frame.midY))
    }
}

struct WindowPlacement {
    private let belongsOnScreen: [CGWindowID: Bool]
    private let screen: CGRect

    init(rows: [WindowRow], screenID: Int, screen: CGRect) {
        var expected: [CGWindowID: Bool] = [:]
        for row in rows where !row.isVisible || row.screen == screenID {
            expected[row.id] = row.isVisible
        }
        belongsOnScreen = expected
        self.screen = screen
    }

    func isSettled(_ windows: [CGWindowID: WindowState]) -> Bool {
        windows.allSatisfy { id, window in
            guard let expected = belongsOnScreen[id] else { return true }
            return expected
                ? screen.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
                : !window.isShowing(in: screen)
        }
    }

    static func currentWindows() -> [CGWindowID: WindowState] {
        guard let list = CGWindowListCopyWindowInfo(.excludeDesktopElements, kCGNullWindowID) as? [[CFString: Any]]
        else { return [:] }
        var windows: [CGWindowID: WindowState] = [:]
        for info in list where info[kCGWindowLayer] as? Int == 0 {
            if let id = info[kCGWindowNumber] as? CGWindowID,
               let bounds = info[kCGWindowBounds] as? [String: CGFloat],
               let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) {
                windows[id] = WindowState(frame: frame, isOnscreen: info[kCGWindowIsOnscreen] as? Bool ?? false)
            }
        }
        return windows
    }
}
