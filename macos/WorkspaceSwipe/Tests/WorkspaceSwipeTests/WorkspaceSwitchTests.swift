import CoreGraphics
import Foundation
import Testing

@testable import WorkspaceSwipe

private let display = CGRect(x: 0, y: 0, width: 1408, height: 881)
private let onScreen = WindowState(frame: CGRect(x: 3, y: 40, width: 700, height: 800), isOnscreen: true)
private let minimized = WindowState(frame: CGRect(x: 3, y: 40, width: 700, height: 800), isOnscreen: false)
private let tuckedInCorner = WindowState(frame: CGRect(x: 1407, y: 880, width: 700, height: 800), isOnscreen: true)

private func placement() -> WindowPlacement {
    WindowPlacement(
        rows: [
            WindowRow(id: 10, isVisible: true, screen: 1),
            WindowRow(id: 11, isVisible: false, screen: 1),
            WindowRow(id: 12, isVisible: true, screen: 2),
        ],
        screenID: 1, screen: display
    )
}

@Test func settledOnceNewWindowsArriveAndOldOnesLeave() {
    #expect(placement().isSettled([10: onScreen, 11: tuckedInCorner]))
}

@Test func notSettledWhileANewWindowIsStillAway() {
    #expect(!placement().isSettled([10: tuckedInCorner, 11: tuckedInCorner]))
}

@Test func notSettledWhileAnOldWindowIsStillThere() {
    #expect(!placement().isSettled([10: onScreen, 11: onScreen]))
}

@Test func aMinimizedWindowDoesNotHoldTheSheet() {
    #expect(placement().isSettled([10: minimized, 11: minimized]))
}

@Test func aFailingCommandThrows() async {
    await #expect(throws: AerospaceError.self) {
        try await Aerospace.run([], executable: URL(filePath: "/usr/bin/false"))
    }
}

@Test(.timeLimit(.minutes(1))) func everyCommandInALongRunReturns() async throws {
    for number in 1...200 {
        let output = try await Aerospace.run(["\(number)"], executable: URL(filePath: "/bin/echo"), timeLimit: 30)
        #expect(output == Data("\(number)\n".utf8))
    }
}

@Test(.timeLimit(.minutes(1))) func outputLargerThanThePipeArrivesWhole() async throws {
    let output = try await Aerospace.run(
        ["-c", "131072", "/dev/zero"], executable: URL(filePath: "/usr/bin/head"), timeLimit: 5
    )
    #expect(output.count == 131_072)
}

@Test(.timeLimit(.minutes(1))) func aCommandThatNeverEndsIsStopped() async {
    let elapsed = await ContinuousClock().measure {
        await #expect(throws: AerospaceError.self) {
            try await Aerospace.run(["30"], executable: URL(filePath: "/bin/sleep"), timeLimit: 0.2)
        }
    }
    #expect(elapsed < .seconds(10))
}

@Test func windowsOnOtherDisplaysAndUnknownWindowsAreIgnored() {
    #expect(placement().isSettled([10: onScreen, 12: tuckedInCorner, 99: onScreen]))
}

@Test func decodesWhatAerospacePrints() throws {
    let windows = Data("""
    [{"monitor-appkit-nsscreen-screens-id": 2, "window-id": 41, "workspace-is-visible": false}]
    """.utf8)
    let windowRow = try #require(try JSONDecoder().decode([WindowRow].self, from: windows).first)
    #expect(windowRow.id == 41 && !windowRow.isVisible && windowRow.screen == 2)
}
