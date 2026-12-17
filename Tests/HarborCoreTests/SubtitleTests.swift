import Testing
import Foundation
@testable import HarborCore

@Test func subtitleChoicesPreferOriginalChineseAndRecognizeAI() throws {
    let info = try JSONDecoder().decode(JSON.self, from: Data(#"""
    {"subtitle":{"subtitles":[
      {"lan":"en","lan_doc":"English","subtitle_url":"//i0.hdslb.com/en"},
      {"lan":"ai-zh","lan_doc":"中文","id_str":"2119654708850824192","subtitle_url":"//aisubtitle.hdslb.com/zh"},
      {"lan":"zh-Hans","lan_doc":"简体中文","subtitle_url_v2":"//subtitle.bilibili.com/zh"},
      {"lan":"fr","ai_type":1,"subtitle_url":"//i0.hdslb.com/fr"},
      {"lan":"other","subtitle_url":"//evilhdslb.com/file"}
    ]}}
    """#.utf8))
    let tracks = SubtitleTrack.list(info)
    #expect(tracks.map(\.language) == ["zh-hans","ai-zh","en","fr"])
    #expect(tracks.map(\.isAI) == [false,true,false,true])
    #expect(tracks[1].id.hasSuffix("2119654708850824192"))
}

@Test func subtitleBodyOrdersAndFiltersCues() throws {
    let cues = try SubtitleTrack.decode(Data(#"""
    {"body":[{"from":2,"to":4,"content":"第二句"},{"from":0,"to":1.9,"content":"第一句"},
      {"from":3,"to":2,"content":"错误"},{"to":10,"content":"缺少时间"}]}
    """#.utf8))
    #expect(SubtitleCue.text(in: cues, at: 2) == "第二句")
    #expect(SubtitleCue.text(in: cues, at: 1.9).isEmpty)
    #expect(SubtitleCue.text(in: cues, at: 0) == "第一句")
    #expect(SubtitleCue.text(in: cues, at: 4).isEmpty)
    #expect(cues.map(\.text) == ["第一句","第二句"])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HARBOR_LIVE_TESTS"] == "1"))
func publicSubtitleMetadata() async throws {
    let api = BiliAPI()
    let video = try #require(try await api.popular().first)
    let detail = try await api.detail(video.bvid)
    let cid = try #require(detail["pages"].array.first?["cid"].int)
    let info = try await api.subtitleInfo(bvid:video.bvid,cid:cid)
    let tracks = SubtitleTrack.list(info)
    print("Guest subtitle tracks", tracks.count, "login required", info["need_login_subtitle"].bool)
    guard case .object = info["subtitle"] else {
        #expect(info["need_login_subtitle"].bool)
        return
    }
    if let first = tracks.first {
        let cues = try await first.load()
        #expect(!cues.isEmpty)
    }
}
