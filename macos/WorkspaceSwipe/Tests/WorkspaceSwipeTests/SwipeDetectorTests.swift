import CoreGraphics
import Testing

@testable import WorkspaceSwipe

private func fingers(_ count: Int, dx: CGFloat = 0, dy: CGFloat = 0) -> [Int: CGPoint] {
    Dictionary(uniqueKeysWithValues: (0..<count).map { finger in
        (finger, CGPoint(x: 0.4 + 0.1 * CGFloat(finger) + dx, y: 0.5 + dy))
    })
}

private func swipes(_ frames: [[Int: CGPoint]]) -> [SwipeDirection] {
    var detector = SwipeDetector<Int>()
    return frames.compactMap { detector.update($0) }
}

@Test func threeFingersRightSwitchesOnce() {
    #expect(swipes([fingers(3), fingers(3, dx: 0.05), fingers(3, dx: 0.1), fingers(3, dx: 0.3)]) == [.right])
}

@Test func threeFingersLeftSwitchesOnce() {
    #expect(swipes([fingers(3), fingers(3, dx: -0.1), fingers(3, dx: -0.3)]) == [.left])
}

@Test func shortMovementIsIgnored() {
    #expect(swipes([fingers(3), fingers(3, dx: 0.05), [:]]) == [])
}

@Test func liftingEveryFingerAllowsTheNextSwipe() {
    #expect(swipes([fingers(3), fingers(3, dx: 0.1), [:], fingers(3), fingers(3, dx: -0.1)]) == [.right, .left])
}

@Test func aFingerThatSkipsMidSwipeDoesNotSwitchTwice() {
    #expect(swipes([
        fingers(3), fingers(3, dx: 0.1), fingers(2, dx: 0.12), fingers(3, dx: 0.15), fingers(3, dx: 0.3),
    ]) == [.right])
}

@Test func fingersLandingOneAtATimeStillSwipe() {
    #expect(swipes([fingers(1), fingers(2, dx: 0.02), fingers(3, dx: 0.02), fingers(3, dx: 0.1)]) == [.right])
}

@Test func twoFingerScrollIsIgnored() {
    #expect(swipes([fingers(2), fingers(2, dx: 0.4)]) == [])
}

@Test func fourFingerSwipeIsLeftToMacOS() {
    #expect(swipes([fingers(3), fingers(4, dx: 0.02), fingers(4, dx: 0.3), fingers(3, dx: 0.3), fingers(3, dx: 0.5)]) == [])
}

@Test func verticalSwipeIsLeftToMissionControl() {
    #expect(swipes([fingers(3), fingers(3, dx: 0.02, dy: 0.1), fingers(3, dx: 0.4, dy: 0.12)]) == [])
}

@Test func fingersSpreadingApartAreIgnored() {
    var spread = fingers(3, dx: 0.2)
    spread[0] = CGPoint(x: 0.3, y: 0.5)
    #expect(swipes([fingers(3), spread]) == [])
}
