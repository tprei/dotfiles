import CoreGraphics

enum SwipeDirection {
    case left
    case right
}

private let swipeFingers = 3
private let swipeTravel: CGFloat = 0.07

struct SwipeDetector<Finger: Hashable> {
    private enum Phase {
        case idle
        case tracking(from: [Finger: CGPoint])
        case finished
    }

    private var phase = Phase.idle

    mutating func update(_ touches: [Finger: CGPoint]) -> SwipeDirection? {
        if touches.isEmpty {
            phase = .idle
            return nil
        }
        switch phase {
        case .finished:
            return nil
        case .tracking(let start) where start.keys == touches.keys:
            return track(touches, from: start)
        case .idle, .tracking:
            begin(touches)
            return nil
        }
    }

    private mutating func begin(_ touches: [Finger: CGPoint]) {
        if touches.count > swipeFingers {
            phase = .finished
        } else if touches.count == swipeFingers {
            phase = .tracking(from: touches)
        } else {
            phase = .idle
        }
    }

    private mutating func track(
        _ touches: [Finger: CGPoint], from start: [Finger: CGPoint]
    ) -> SwipeDirection? {
        var total = CGVector.zero
        var movedLeft = 0
        var movedRight = 0
        for (finger, origin) in start {
            guard let position = touches[finger] else { return nil }
            let dx = position.x - origin.x
            total.dx += dx
            total.dy += position.y - origin.y
            if dx < 0 { movedLeft += 1 }
            if dx > 0 { movedRight += 1 }
        }

        let needed = swipeTravel * CGFloat(swipeFingers)
        if abs(total.dy) >= needed, abs(total.dy) >= abs(total.dx) {
            phase = .finished
            return nil
        }
        guard abs(total.dx) >= needed, abs(total.dx) > abs(total.dy) else { return nil }
        if movedLeft == swipeFingers {
            phase = .finished
            return .left
        }
        if movedRight == swipeFingers {
            phase = .finished
            return .right
        }
        return nil
    }
}
