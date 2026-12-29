import AppKit

@MainActor
final class WallpaperSheet {
    private static let barHeight: CGFloat = 30
    private static let holdTime: Duration = .milliseconds(700)
    private static let fadeOut: TimeInterval = 0.15

    private let window = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    private var hiding: Task<Void, Never>?

    init() {
        window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.backgroundColor = .windowBackgroundColor
        window.isOpaque = false
        window.alphaValue = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if let screen = NSScreen.main {
            place(on: screen)
        }
    }

    func show(on screen: NSScreen) {
        hiding?.cancel()
        place(on: screen)
        fade(to: 1, over: 0)
        CATransaction.flush()
    }

    func hideSoon() {
        hiding?.cancel()
        hiding = Task {
            do {
                try await Task.sleep(for: Self.holdTime)
            } catch {
                return
            }
            fade(to: 0, over: Self.fadeOut)
        }
    }

    private func place(on screen: NSScreen) {
        var area = screen.visibleFrame
        area.origin.y += Self.barHeight
        area.size.height -= Self.barHeight
        window.setFrame(area, display: true)
        window.orderFrontRegardless()
    }

    private func fade(to alpha: CGFloat, over duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            window.animator().alphaValue = alpha
        }
    }
}
