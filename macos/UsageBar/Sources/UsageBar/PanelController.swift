import AppKit
import SwiftUI

@MainActor
final class PanelController {
    private static let gap: CGFloat = 6
    private static let margin: CGFloat = 8
    private let bar: BarItem
    private let panel: UsagePanel
    private let content: NSHostingView<UsageView>
    private var outsideClicks: Any?

    var isVisible: Bool {
        panel.isVisible
    }

    init(store: UsageStore, bar: BarItem) {
        self.bar = bar
        content = NSHostingView(rootView: UsageView(store: store))
        panel = UsagePanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = content
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.onClose = { [weak self] in self?.close() }
    }

    func warmUp() {
        place()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    func toggle() {
        if panel.isVisible {
            close()
        } else {
            open()
        }
    }

    func place() {
        guard let item = anchor, let screen = NSScreen.screens.first(where: { $0.frame.intersects(item) }) else {
            return
        }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let right = min(item.maxX, screen.frame.maxX - Self.margin)
        let left = max(right - size.width, screen.frame.minX + Self.margin)
        let barIsAtBottom = item.midY < screen.frame.midY
        let bottom = barIsAtBottom ? item.maxY + Self.gap : item.minY - Self.gap - size.height
        panel.setFrame(
            CGRect(x: left, y: bottom, width: size.width, height: size.height),
            display: true
        )
        panel.invalidateShadow()
    }

    private var anchor: CGRect? {
        let point = panel.isVisible ? CGPoint(x: panel.frame.midX, y: panel.frame.midY) : NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
        return bar.frames.first { frame in screen?.frame.intersects(frame) ?? false } ?? bar.frames.first
    }

    private func open() {
        place()
        panel.makeKeyAndOrderFront(nil)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closeUnlessOnItem()
            }
        }
    }

    private func closeUnlessOnItem() {
        let mouse = NSEvent.mouseLocation
        if !bar.frames.contains(where: { $0.contains(mouse) }) {
            close()
        }
    }

    private func close() {
        if let outsideClicks {
            NSEvent.removeMonitor(outsideClicks)
        }
        outsideClicks = nil
        panel.orderOut(nil)
    }
}

final class UsagePanel: NSPanel {
    var onClose: () -> Void = {}

    override var canBecomeKey: Bool {
        true
    }

    override func cancelOperation(_ sender: Any?) {
        onClose()
    }
}
