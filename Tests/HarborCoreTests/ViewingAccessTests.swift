import Testing
import Foundation
@testable import HarborCore

@Test func qualityOffersFollowServerAndRespectPlayableStreams() throws {
    let response = try JSONDecoder().decode(JSON.self, from: Data(#"""
    {"support_formats":[{"quality":120,"need_vip":true},{"quality":80,"need_login":true},
    {"quality":64,"need_vip":true},{"quality":120},{"quality":125}],
    "dash":{"video":[{"id":64,"codecs":"avc1.640032","baseUrl":"https://cdn.bilivideo.com/v",
    "SegmentBase":{"Initialization":"0-9","indexRange":"10-19"}}]}}
    """#.utf8))
    let missing = PlaybackManifest(response).missingQualities
    #expect(missing.first?.hint(for:.guest) == "登录后检查")
    #expect(missing.first?.hint(for:.standard) == "可能需大会员")
    #expect(missing.first?.hint(for:.vip) == nil)
    #expect(missing.last?.hint(for:.guest) == nil)
    #expect(missing.map(\.id) == [125,120,80])
    #expect(missing.map { $0.restriction(for:.guest) } == [.unavailable,.login,.login])
    #expect(missing.map { $0.restriction(for:.standard) } == [.unavailable,.membership,.unavailable])
    #expect(missing.allSatisfy { $0.restriction(for:.vip) == .unavailable })
}

@Test func episodeConditionsAndPreview() throws {
    let vip: JSON = .object(["badge":.string("会员抢先")])
    let region: JSON = .object(["rights":.object(["area_limit":.number(1)])])
    #expect(ViewingIssue.episode(vip, season:region) == .membership)
    #expect(ViewingIssue.episode(vip, season:.null) == .membership)
    #expect(ViewingIssue.episode(.object(["badge":.string("会员限免")]), season:.null) == nil)
    #expect(ViewingIssue.episode(.object(["badge":.string("付费")]), season:.null) == .purchase)
    let manifest = PlaybackManifest(.null, context:.object(["is_preview":.number(1),"is_drm":.bool(true)]))
    #expect(manifest.preview && manifest.encrypted)
    #expect(ViewingIssue.missingStream(manifest,badge:"会员") == .protectedMedia)
    let trial = PlaybackManifest(.object(["is_preview":.bool(true)]))
    #expect(ViewingIssue.missingStream(trial,badge:"会员") == .membership)
    #expect(ViewingIssue.missingStream(trial,badge:"付费") == .purchase)
    #expect(ViewingIssue.missingStream(trial,badge:nil) == .preview)
    #expect(ViewingIssue.missingStream(PlaybackManifest(.null),badge:"会员") == .unavailable)
    #expect(Video.episode(vip, seasonID:1, seasonTitle:"测试").accessBadge == "会员抢先")
}

@Test func accessFailuresAvoidUnfoundedMembershipAdvice() {
    #expect(ViewingIssue.resolve(BiliError.server(-101, "")) == .login)
    #expect(ViewingIssue.resolve(BiliError.server(-352, "")) == .verification)
    #expect(ViewingIssue.resolve(BiliError.http(403)) == nil)
    #expect(ViewingIssue.resolve(URLError(.timedOut)) == .network)
    #expect(ViewingIssue.classify("当前所在地区无法观看") == .region)
    #expect(ViewingIssue.classify("开通大会员后观看") == .membership)
    #expect(ViewingIssue.classify("暂时没有可用线路") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HARBOR_LIVE_TESTS"] == "1"))
func guestQualityMetadata() async throws {
    let api = BiliAPI()
    let video = try #require(try await api.popular().first)
    let detail = try await api.detail(video.bvid)
    let cid = try #require(detail["pages"].array.first?["cid"].int)
    let manifest = try await api.playback(video.bvid, cid:cid)
    let available = Set(manifest.video.map(\.quality))
    #expect(!available.isEmpty)
    #expect(available.isDisjoint(with: manifest.missingQualities.map(\.id)))
    print("Guest quality",available, manifest.missingQualities.map { ($0.title, $0.hint(for:.guest) ?? $0.restriction(for:.guest).title) })
}
