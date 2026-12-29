import AppKit

@MainActor
final class GestureTap {
    private let onSwipe: (SwipeDirection) -> Void
    private var detector = SwipeDetector<NSObject>()
    private var port: CFMachPort?

    init(onSwipe: @escaping (SwipeDirection) -> Void) {
        self.onSwipe = onSwipe
    }

    func start() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                let tap = Unmanaged<GestureTap>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { tap.receive(type, event) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: NSEvent.EventTypeMask.gesture.rawValue,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        return true
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return
        }
        guard let touches = NSEvent(cgEvent: event)?.allTouches(), !touches.isEmpty else { return }
        var positions: [NSObject: CGPoint] = [:]
        for touch in touches where !touch.isResting && touch.phase.isDisjoint(with: [.ended, .cancelled]) {
            if let finger = touch.identity as? NSObject {
                positions[finger] = touch.normalizedPosition
            }
        }
        if let direction = detector.update(positions) {
            onSwipe(direction)
        }
    }
}
