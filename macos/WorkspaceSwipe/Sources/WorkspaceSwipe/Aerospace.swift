import Foundation

struct WindowRow: Decodable {
    let id: UInt32
    let isVisible: Bool
    let screen: Int

    enum CodingKeys: String, CodingKey {
        case id = "window-id"
        case isVisible = "workspace-is-visible"
        case screen = "monitor-appkit-nsscreen-screens-id"
    }
}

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

    static func windows() async throws -> [WindowRow] {
        let output = try await run([
            "list-windows", "--all", "--json", "--format",
            "%{window-id} %{workspace-is-visible} %{monitor-appkit-nsscreen-screens-id}",
        ])
        return try JSONDecoder().decode([WindowRow].self, from: output)
    }

    @discardableResult
    static func run(
        _ arguments: [String], executable: URL = cli, timeLimit: TimeInterval = 2
    ) async throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let queue = DispatchQueue.global(qos: .userInteractive)
        queue.asyncAfter(deadline: .now() + timeLimit) { process.terminate() }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                exited.wait()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(
                        throwing: AerospaceError(arguments: arguments, status: process.terminationStatus)
                    )
                }
            }
        }
    }
}
