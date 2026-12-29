import Foundation
import Testing

@testable import WorkspaceSwipe

private func seconds(_ body: () async throws -> Void) async rethrows -> Duration {
    try await ContinuousClock().measure { try await body() }
}

@Test func aFailingCommandThrows() async {
    await #expect(throws: AerospaceError.self) {
        try await Aerospace.run([], executable: URL(filePath: "/usr/bin/false"))
    }
}

@Test func aMissingCommandThrows() async {
    await #expect(throws: (any Error).self) {
        try await Aerospace.run([], executable: URL(filePath: "/nonexistent/aerospace"))
    }
}

@Test(.timeLimit(.minutes(1))) func everyCommandInALongRunReturns() async throws {
    for _ in 1...200 {
        try await Aerospace.run([], executable: URL(filePath: "/usr/bin/true"), timeLimit: 30)
    }
}

@Test(.timeLimit(.minutes(1))) func aCommandThatIgnoresTerminationIsStillStopped() async {
    let elapsed = await seconds {
        await #expect(throws: AerospaceError.self) {
            try await Aerospace.run(
                ["-c", "trap '' TERM; exec sleep 30"], executable: URL(filePath: "/bin/sh"), timeLimit: 0.5
            )
        }
    }
    #expect(elapsed < .seconds(10))
}

@Test(.timeLimit(.minutes(1))) func aLotOfOutputDoesNotBlockTheCommand() async throws {
    let elapsed = try await seconds {
        try await Aerospace.run(["-c", "1048576", "/dev/zero"], executable: URL(filePath: "/usr/bin/head"), timeLimit: 20)
    }
    #expect(elapsed < .seconds(10))
}
