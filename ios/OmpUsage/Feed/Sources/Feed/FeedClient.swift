import Foundation

public enum FeedClient {
    public static let endpoint = URL(string: "https://openclaw.tail2fec5e.ts.net/usage/widget.json")!

    public static func fetch(from url: URL = endpoint) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FeedError.notHTTP
        }
        guard http.statusCode == 200 else {
            throw FeedError.httpStatus(http.statusCode)
        }
        return data
    }
}
