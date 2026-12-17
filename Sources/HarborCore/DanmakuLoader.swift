import Foundation

public enum DanmakuLoader {
    public static func load(cid: Int) async throws -> [Danmaku] {
        try await load(cid: cid) { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            return data
        }
    }

    static func load(cid: Int, fetch: (URLRequest) async throws -> Data) async throws -> [Danmaku] {
        guard cid > 0 else { throw URLError(.badURL) }
        let sources = [
            "https://comment.bilibili.com/\(cid).xml",
            "https://api.bilibili.com/x/v1/dm/list.so?oid=\(cid)"
        ]
        for source in sources {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: source)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            do {
                let data = try await fetch(request)
                try Task.checkCancellation()
                if let items = DanmakuParser.decodeList(data) { return items }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        throw URLError(.cannotLoadFromNetwork)
    }
}
