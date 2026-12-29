import Foundation

struct AerospaceError: LocalizedError {
    let arguments: [String]
    let status: Int32

    var errorDescription: String? {
        "aerospace \(arguments.joined(separator: " ")) exited with \(status)"
    }
}

enum Aerospace {
    private static let cli = URL(filePath: "/opt/homebrew/bin/aerospace")

    static func switchWorkspace(_ direction: SwipeDirection) async throws {
        let target = switch direction {
        case .left: "prev"
        case .right: "next"
        }
        try await run(["workspace", "--wrap-around", "--no-stdin", target])
    }

    static func run(
        _ arguments: [String], executable: URL = cli, timeLimit: TimeInterval = 2
    ) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeLimit) {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        if status != 0 {
            throw AerospaceError(arguments: arguments, status: status)
        }
    }
}
