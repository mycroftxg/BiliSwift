import Foundation

public struct SubtitleTrack: Identifiable, Sendable {
    public let id: String
    public let language: String
    public let title: String
    public let isAI: Bool
    let urls: [URL]

    init?(_ entry: JSON) {
        let code = entry["lan"].string.lowercased()
        let ai = code.hasPrefix("ai-") || entry["ai_type"].int > 0
        let name = entry["lan_doc"].string
        let sources = ["subtitle_url", "subtitle_url_v2"].compactMap { key -> URL? in
            guard let url = URL(string: Video.secure(entry[key].string)),
                  url.scheme == "https", let host = url.host?.lowercased(),
                  host.hasSuffix(".hdslb.com") || host == "subtitle.bilibili.com",
                  url.user == nil, url.password == nil, url.port == nil else { return nil }
            return url
        }
        guard !sources.isEmpty else { return nil }
        urls = sources
        language = code
        isAI = ai
        let label = name.isEmpty ? (code.isEmpty ? "未知语言" : code) : name
        title = ai ? "\(label) · B站 AI" : label
        let key = entry["id_str"].string
        id = "\(code):\(ai):" + (key.isEmpty ? entry["id"].string : key)
    }

    public static func list(_ info: JSON) -> [Self] {
        var seen = Set<String>()
        return info["subtitle"]["subtitles"].array.compactMap(Self.init)
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.rank < $1.rank }
    }

    private var rank: Int {
        let chinese = language.hasPrefix("zh") || language.hasPrefix("ai-zh") || title.contains("中文")
        return (chinese ? 0 : 2) + (isAI ? 1 : 0)
    }

    public func load() async throws -> [SubtitleCue] {
        for url in urls {
            try Task.checkCancellation()
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let cues = try? Self.decode(data), !cues.isEmpty else { continue }
            return cues
        }
        try Task.checkCancellation()
        throw BiliError.invalid("字幕无法加载，请刷新字幕列表。")
    }

    static func decode(_ data: Data) throws -> [SubtitleCue] {
        let json = try JSONDecoder().decode(JSON.self, from: data)
        return json["body"].array.enumerated().compactMap { index, row -> SubtitleCue? in
            guard case .number = row["from"], case .number = row["to"] else { return nil }
            let cue = SubtitleCue(id: index, json: row)
            guard cue.from >= 0, cue.to > cue.from, !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return cue
        }.sorted { $0.from < $1.from }
    }
}
