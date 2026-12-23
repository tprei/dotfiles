import Foundation

public enum FeedError: LocalizedError, Equatable, Sendable {
    case unsupportedSchema(Int)
    case notHTTP
    case httpStatus(Int)
    case appGroupUnavailable

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let schema):
            "Feed schema \(schema) is not supported (expected \(FeedDecoder.schemas.lowerBound) or \(FeedDecoder.schemas.upperBound))"
        case .notHTTP:
            "Feed response was not HTTP"
        case .httpStatus(let code):
            "Feed returned HTTP \(code)"
        case .appGroupUnavailable:
            "App Group container is unavailable"
        }
    }
}

public enum FeedDecoder {
    public static let schemas = 2...3

    public static func decode(_ data: Data) throws -> UsageFeed {
        let header = try JSONDecoder().decode(FeedHeader.self, from: data)
        guard schemas.contains(header.schema) else {
            throw FeedError.unsupportedSchema(header.schema)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(UsageFeed.self, from: data)
    }
}

private struct FeedHeader: Decodable {
    let schema: Int
}
