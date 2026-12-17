import Testing
import Foundation
import AVFoundation
import HarborCore
@testable import HarborBili

@Test func exactIdentifiersAndSubtitleOverlap() throws {
    let raw=Data(#"{"rpid":2119654708850824193,"mid":"2119654708850824193","n":1.5}"#.utf8)
    let row=try JSONDecoder().decode(JSON.self,from:raw)
    #expect(row["rpid"].string==row["mid"].string)
    #expect(row["mid"].int==2119654708850824193)
    #expect(row["n"].double==1.5)
    let copy=try JSONDecoder().decode(JSON.self,from:JSONEncoder().encode(row))
    #expect(copy["rpid"].int==2119654708850824193)
    let cues=[SubtitleCue(id:0,json:.object(["from":.number(0),"to":.number(8),"content":.string("长句")])),
              SubtitleCue(id:1,json:.object(["from":.number(2),"to":.number(4),"content":.string("短句")]))]
    #expect(SubtitleCue.text(in:cues,at:2)=="短句")
    #expect(SubtitleCue.text(in:cues,at:4,prefixEnds:[8,8])=="长句")
    #expect(SubtitleCue.text(in:cues,at:8,prefixEnds:[8,8]).isEmpty)
}

@Test func advancedMetadataAndFrameRate() throws {
    func box(_ tag:String,_ bytes:[UInt8])->MediaMetadata {
        MediaMetadata(Data([0,0,0,UInt8(bytes.count+8)]+Array(tag.utf8)+bytes))
    }
    #expect(box("dec3",[24,0,32,15,0,1,16]).joc==16)
    #expect(box("dec3",[32,0,32,15,0,0]).joc==nil)
    #expect(box("dec3",[24,0,32]).joc==nil)
    let flac=box("dfLa",[0,0,0,0,128,0,0,34]+Array(repeating:0,count:10)+[0x17,0x70,3,0x70]+Array(repeating:0,count:20))
    #expect(flac.sampleRate==96000 && flac.bits==24 && flac.channels==2)
    let stream=try MediaTrack(.object(["id":.number(126),"baseUrl":.string("https://test.bilivideo.com/a"),"frame_rate":.string("60000/1001"),"codecs":.string("hvc1.2.4.L150.90"),"SegmentBase":.object(["Initialization":.string("0-99"),"indexRange":.string("100-199")])]),audio:false)
    let attrs=box("dvvC",[1,0,16,53,64]).attributes(for:stream)
    #expect(attrs.contains("FRAME-RATE=59.940"))
    #expect(attrs.contains("VIDEO-RANGE=HLG"))
    #expect(attrs.contains("dvh1.08.06/db4h"))
    #expect(box("dvcC",[1,0,10,53,0]).attributes(for:stream).contains("VIDEO-RANGE=PQ"))
}

@Test @MainActor func isolatedHistoryAndLegacyImport() async throws {
    let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    defer {try? FileManager.default.removeItem(at:dir)}
    let v=Video(.object(["bvid":.string("BVtest")]))
    try JSONEncoder().encode([WatchRecord(video:v,cid:22,seconds:42,updated:Date())]).write(to:dir.appendingPathComponent("history.json"))
    let lib=LocalLibrary(directory:dir)
    #expect(lib.records.isEmpty && lib.legacyAvailable)
    lib.select(2)
    try lib.importLegacy()
    lib.save(video:v,cid:22,seconds:0)
    #expect(lib.progress("BVtest",cid:22)==42)
    lib.select(3)
    #expect(lib.records.isEmpty)
    lib.select(2)
    let c=Catalog()
    c.localHistory=true
    await c.load(.history,keyword:"",account:AccountSession(),library:lib)
    #expect(c.videos.first?.resumeCID==22)
    lib.clear()
    await c.load(.history,keyword:"",account:AccountSession(),library:lib)
    #expect(c.videos.isEmpty)
}

@Test func gatewayConcurrentStartup() async throws {
    let gateway=MediaGateway()
    try await withThrowingTaskGroup(of:Void.self) {group in
        for _ in 0..<16 {group.addTask {try await gateway.start()}}
        try await group.waitForAll()
    }
    await gateway.stop()
}

@Test @MainActor func preferencesExcludeSecretsAndClassifyFailures() throws {
    let name="Regression."+UUID().uuidString
    let defaults=try #require(UserDefaults(suiteName:name))
    defer {defaults.removePersistentDomain(forName:name)}
    let prefs=AppPreferences(defaults:defaults)
    try prefs.storeToken("test-token-218")
    prefs.values.tmdbEnabled=true
    let data=try #require(defaults.data(forKey:"preferences.v1"))
    #expect(!String(decoding:data,as:UTF8.self).contains("test-token-218"))
    #expect(ViewingIssue.resolve(BiliError.http(412)) == .limited)
    #expect(ViewingIssue.resolve(BiliError.server(-352,"")) == .verification)
    #expect(UpdateController.releaseBuild("Build 218\n\n说明")==218)
    #expect(UpdateController.releaseBuild("旧版说明")==nil)
}

@Test(.enabled(if:ProcessInfo.processInfo.environment["BILI_LIVE_SWITCH"]=="1"))
@MainActor func liveTrialAndSwitch() async throws {
    let account=AccountSession()
    await account.restore()
    let rooms=try await BiliAPI.shared.liveRooms()
    let controller=PlaybackController()
    controller.player.isMuted=true
    defer {controller.stop()}
    for video in rooms.prefix(3) {
        await controller.open(video:video,cid:0,library:LocalLibrary())
        for _ in 0..<100 {
            if !controller.checkingLiveQualities && controller.player.currentItem?.status == .readyToPlay {break}
            try await Task.sleep(for:.milliseconds(100))
        }
        guard let next=controller.liveQualities.first(where:{$0.id != controller.liveQuality}) else {continue}
        await controller.chooseLiveQuality(next.id)
        try await Task.sleep(for:.seconds(3))
        #expect(controller.liveQuality==next.id)
        #expect(controller.player.currentItem?.status == .readyToPlay)
        #expect(controller.player.timeControlStatus == .playing)
        return
    }
    Issue.record("没有可供切换的直播间")
}

@Test @MainActor func channelPaginationPreservesResultsOnRestriction() async throws {
    var calls = [Int]()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:dir) }
    let library = LocalLibrary(directory:dir)
    let account = AccountSession()
    let channel = try #require(BiliChannel.find("douga"))
    let catalog = Catalog { _, page, _ in
        calls.append(page)
        if calls.count == 2 { throw BiliError.http(412) }
        return ([Video(.object(["bvid":.string("BVtest"+String(page))]))], page == 1)
    }
    await catalog.load(.channels,keyword:"",account:account,library:library,channel:channel)
    await catalog.load(.channels,keyword:"",account:account,library:library,more:true,channel:channel)
    #expect(catalog.error == ViewingIssue.limited.detail(for:.guest))
    #expect(catalog.retryingPage)
    #expect(catalog.videos.map(\.bvid) == ["BVtest1"])
    await catalog.load(.channels,keyword:"",account:account,library:library,more:catalog.retryingPage,channel:channel)
    #expect(calls == [1,2,2])
    #expect(catalog.error == nil && !catalog.retryingPage)
    #expect(catalog.videos.map(\.bvid) == ["BVtest1","BVtest2"])
}
