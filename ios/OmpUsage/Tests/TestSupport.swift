import Foundation
import Feed

final class FixtureBundle {}

enum FixtureError: Error {
    case missing(String)
}

enum TestSupport {
    static func fixture(_ name: String) throws -> Data {
        guard let url = Bundle(for: FixtureBundle.self).url(forResource: name, withExtension: "json") else {
            throw FixtureError.missing(name)
        }
        return try Data(contentsOf: url)
    }

    static func temporaryStore() -> FeedStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        return FeedStore {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }
    }
}
