import Foundation
import Testing
import HarborCore
@testable import HarborBili

// Explicit opt-in only. Use the app's normal session, without logging identity or signed URLs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BILI_ACCOUNT_CHECK"] == "1"))
@MainActor func signedInViewingAccess() async throws {
    let account = AccountSession()
    await account.restore()
    guard account.loggedIn else { Issue.record("未恢复已登录的会话"); return }
    let api = BiliAPI.shared
    print("账号状态", account.viewer.title)
    let guest = BiliAPI()
    let popular = try await api.popular()
    var foundAI = false
    for video in popular.prefix(4) {
        let detail = try await api.detail(video.bvid)
        guard let cid = detail["pages"].array.first?["cid"].int else { continue }
        let stream = try await api.playback(video.bvid, cid:cid)
        let publicStream = try await guest.playback(video.bvid,cid:cid)
        print("同视频游客档位", Set(publicStream.video.map(\.quality)).sorted())
        let available = Set(stream.video.map(\.quality))
        #expect(!available.isEmpty)
        #expect(available.isDisjoint(with: stream.missingQualities.map(\.id)))
        print("播放档位",available.sorted(),"其他档位",stream.missingQualities.map { ($0.title,$0.hint(for:account.viewer) ?? $0.restriction(for:account.viewer).title) })
        let info = try await api.subtitleInfo(bvid:video.bvid,cid:cid)
        let tracks = SubtitleTrack.list(info)
        print("字幕数",tracks.count,"AI",tracks.filter(\.isAI).count,"需登录",info["need_login_subtitle"].bool)
        if let ai = tracks.first(where: \.isAI) {
            let cues = try await ai.load()
            print("AI 字幕有效条数",cues.count)
            let first = try #require(cues.first)
            #expect(!SubtitleCue.text(in:cues,at:first.from).isEmpty)
            foundAI = true
            break
        }
    }
    #expect(foundAI)
    let season = try await api.season(47836)
    let episodes = season["episodes"].array
    let item = try #require(episodes.first(where:{ ViewingIssue.episode($0,season:season) == .membership }) ?? episodes.first)
    print("影视集数",episodes.count,"标记",ViewingIssue.episode(item,season:season)?.title ?? "无")
    do {
        let sample = try await guest.playback(item["bvid"].string,cid:item["cid"].int,episodeID:item["id"].int)
        print("同集游客档位", Set(sample.video.map(\.quality)).sorted(),"试看",sample.preview,"限制",sample.restriction?.title ?? "无")
    } catch {
        print("同集游客限制",ViewingIssue.resolve(error)?.title ?? "未识别")
    }
    do {
        let manifest = try await api.playback(item["bvid"].string,cid:item["cid"].int,episodeID:item["id"].int)
        print("影视档位",Set(manifest.video.map(\.quality)).sorted(),"试看",manifest.preview,"受保护",manifest.encrypted,"限制",manifest.restriction?.title ?? "无")
    } catch {
        print("影视限制",ViewingIssue.resolve(error)?.title ?? "未识别")
        #expect(ViewingIssue.resolve(error) != nil)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BILI_ACCOUNT_CHECK"] == "1"))
@MainActor func signedInLiveQualityMenu() async throws {
    let account = AccountSession()
    await account.restore()
    guard account.loggedIn else { Issue.record("未恢复登录会话"); return }
    let api = BiliAPI.shared
    let rooms = try await api.liveRooms()
    for room in rooms.prefix(4) {
        guard let id = room.roomID, let stream = try? await api.liveStream(id) else { continue }
        let options = await api.confirmedLiveQualities(roomID:id,stream:stream)
        print("登录后直播画质",options.map(\.label),"当前",stream.current)
        #expect(options.contains { $0.id == stream.current })
        if let alternate = options.last(where:{ $0.id != stream.current }) {
            let selected = try await api.liveStream(id,qn:alternate.id)
            #expect(selected.current == alternate.id)
            print("直播切换接口确认", alternate.label, selected.current)
        }
        return
    }
    Issue.record("没有可验证的直播间")
}
