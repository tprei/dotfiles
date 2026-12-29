import AppKit

@MainActor
final class WallpaperSheet {
    private static let barHeight: CGFloat = 30
    private static let fadeOut: TimeInterval = 0.15

    private let window = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )

    init() {
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue - 1)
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
        place(on: screen)
        fade(to: 1, over: 0)
        CATransaction.flush()
    }

    func hide() {
        fade(to: 0, over: Self.fadeOut)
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
