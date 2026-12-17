import Testing
import Foundation
import AVFoundation
import HarborCore
@testable import HarborBili

@Test(.enabled(if:ProcessInfo.processInfo.environment["BILI_SWITCH_CHECK"] == "1"))
@MainActor func signedTrackSwitches() async throws {
    let account = AccountSession()
    await account.restore()
    try #require(account.loggedIn)
    let api = BiliAPI.shared
    let video = try #require(try await api.popular().first)
    let detail = try await api.detail(video.bvid)
    let cid = try #require(detail["pages"].array.first?["cid"].int)
    let name = "SwitchTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:name))
    defer { defaults.removePersistentDomain(forName:name) }
    let prefs = AppPreferences(defaults:defaults)
    prefs.values.quality="balanced"; prefs.values.preferredFormat="auto"; prefs.values.codec="auto"
    prefs.values.resume=false; prefs.values.syncHistory=false; prefs.values.saveHistory=false
    let p = PlaybackController()
    p.preferences = prefs
    p.player.isMuted = true
    defer { p.stop() }
    await p.open(video:video,cid:cid,library:LocalLibrary())
    print("Video", p.videoChoices.map { ($0.quality,$0.codec) }, "Audio",p.audioChoices.map { ($0.quality,$0.codec) })
    try #require(p.manifest != nil)
    func verify(_ q:Int, _ a:Int?) async throws {
        let start = p.player.currentTime().seconds
        for _ in 0..<100 {
            try await Task.sleep(for:.milliseconds(100))
            if p.player.currentTime().seconds > start + 1 || p.error != nil { break }
        }
        let current = p.player.currentTime().seconds
        print("Switch",q,a ?? 0,"actual",p.selectedVideo?.quality ?? 0,p.selectedAudio?.quality ?? 0,"time",start,current,"notice",p.notice ?? "-")
        #expect(current > start + 0.8)
        #expect(p.selectedVideo?.quality == q)
        #expect(p.selectedAudio?.quality == a)
        let types = p.player.currentItem?.tracks.compactMap { $0.assetTrack?.mediaType } ?? []
        #expect(types.contains(.audio) && types.contains(.video))
    }
    try await verify(try #require(p.selectedVideo?.quality),p.selectedAudio?.quality)
    p.seek(23)
    try await Task.sleep(for:.seconds(1))
    let originalAudio = p.selectedAudio?.quality
    for v in p.qualityOptions.filter({$0.quality != p.selectedVideo?.quality}).prefix(3) {
        await p.choose(video:v)
        try await verify(v.quality,originalAudio)
        #expect(p.player.currentTime().seconds > 20)
    }
    let q = try #require(p.selectedVideo?.quality)
    for a in p.audioChoices.filter({$0.id != p.selectedAudio?.id}).prefix(3) {
        await p.choose(audio:a)
        try await verify(q,a.quality)
    }
    // A known-good CDN URL but an invalid sidx range simulates a stale manifest.
    func broken(_ track:MediaTrack, quality:Int? = nil) throws -> MediaTrack {
        let json = JSON.object(["id":.number(Double(quality ?? track.quality)), "codecs":.string(track.codec),
            "baseUrl":.string(track.url.absoluteString),
            "SegmentBase":.object(["Initialization":.string("0-7"),"indexRange":.string("0-7")])])
        return try MediaTrack(json,audio:track.audio)
    }
    if let target = p.qualityOptions.first(where: { option in
        option.quality != q && option.quality <= 80 && p.videoChoices.filter { $0.quality == option.quality }.count > 1
    }) {
        let oldAudio = p.selectedAudio?.quality
        await p.choose(video:try broken(target))
        try await verify(target.quality,oldAudio)
        print("备用编码",target.codec,"->",p.selectedVideo?.codec ?? "-")
        #expect(p.selectedVideo?.codec != target.codec)
    }
    if let sound = p.audioChoices.first(where:{ $0.id != p.selectedAudio?.id && !$0.advanced }) {
        let oldQuality = try #require(p.selectedVideo?.quality)
        await p.choose(audio:try broken(sound))
        try await verify(oldQuality,sound.quality)
    }
    let tiers = p.qualityOptions.filter { $0.quality != p.selectedVideo?.quality }
    if tiers.count >= 2 {
        let oldAudio = p.selectedAudio?.quality
        let task = Task { await p.choose(video:tiers[0]) }
        await Task.yield()
        await p.choose(video:tiers[1])
        await task.value
        try await verify(tiers[1].quality,oldAudio)
    }
    // A nonexistent audio tier must not cause a downgrade or replace the working item.
    let current = try #require(p.player.currentItem)
    let goodSound = try #require(p.selectedAudio)
    let goodVideo = try #require(p.selectedVideo)
    await p.choose(audio:try broken(goodSound,quality:99999))
    #expect(p.player.currentItem === current)
    try await verify(goodVideo.quality,goodSound.quality)
    p.pause()
    let pos = p.player.currentTime().seconds
    if let v = p.qualityOptions.first(where:{$0.quality != p.selectedVideo?.quality}) {
        await p.choose(video:v)
        #expect(p.selectedVideo?.quality == v.quality)
        #expect(p.player.rate == 0)
        #expect(abs(p.player.currentTime().seconds-pos) < 1)
    }
    await p.shutdown()
}

@Test @MainActor func sameQualityRetriesKeepUserTierAndUseFreshURLs() throws {
    func manifest(_ host:String) -> PlaybackManifest {
        let codecs = [(80,"avc1.640032"),(80,"hvc1.1.6.L120"),(80,"av01.0.08M.08"),(80,"avc1.640032"),(64,"avc1.640032"),(80,"unknown")]
        let tracks = codecs.map { q, codec in
            JSON.object(["id":.number(Double(q)), "codecs":.string(codec),
                         "baseUrl":.string("https://\(host).bilivideo.com/video"),
                         "SegmentBase":.object(["Initialization":.string("0-9"),"indexRange":.string("10-19")])])
        }
        return PlaybackManifest(.object(["dash":.object(["video":.array(tracks)])]))
    }
    let old = manifest("old")
    let target = try #require(old.video.first { $0.codec.hasPrefix("hvc1") })
    let player = PlaybackController()
    let choices = player.candidates(for:target,in:manifest("fresh"),includeOriginal:false)
    #expect(choices.map(\.codec) == ["hvc1.1.6.L120","avc1.640032","av01.0.08M.08"])
    #expect(choices.allSatisfy { $0.quality == 80 && $0.url.host == "fresh.bilivideo.com" })
    #expect(player.candidates(for:target,in:PlaybackManifest(.null),includeOriginal:false).isEmpty)
}
