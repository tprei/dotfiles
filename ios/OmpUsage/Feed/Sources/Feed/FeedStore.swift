import Foundation

public struct FeedStore: Sendable {
    private let directory: @Sendable () throws -> URL

    public init(directory: @escaping @Sendable () throws -> URL) {
        self.directory = directory
    }

    public static let appGroup = FeedStore {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.dev.thiago.ompusage"
        ) else {
            throw FeedError.appGroupUnavailable
        }
        return container
    }

    public func read() throws -> Data? {
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try Data(contentsOf: url)
    }

    public func write(_ data: Data) throws {
        try data.write(to: fileURL(), options: .atomic)
    }

    private func fileURL() throws -> URL {
        try directory().appending(path: "widget.json")
    }
}
