import Foundation
import Testing
@testable import HarborCore

@Test func liveMenuUsesOnlyRoutableHLSQualities() throws {
    let json = try JSONDecoder().decode(JSON.self, from:Data(#"""
    {"g_qn":999,"g_qn_desc":[{"qn":999,"desc":"不可用"},{"qn":400,"desc":"蓝光"},{"qn":150,"desc":"高清"}],
     "stream":[{"protocol_name":"http_stream","format":[{"codec":[{"codec_name":"avc","accept_qn":[999]}]}]},
       {"protocol_name":"http_hls","format":[{"codec":[
        {"codec_name":"avc","current_qn":150,"accept_qn":[150,150,0],"base_url":"/a.m3u8","url_info":[{"host":"https://live.bilivideo.com"}]},
        {"codec_name":"hevc","current_qn":400,"accept_qn":[150,400],"base_url":"/b.m3u8","url_info":[{"host":"https://live.bilivideo.com"}]},
        {"codec_name":"avc","current_qn":999,"accept_qn":[999],"base_url":"/c.m3u8","url_info":[{"host":"https://invalid.example"}]},
        {"codec_name":"av1","current_qn":300,"accept_qn":[300],"base_url":"/d.m3u8","url_info":[{"host":"https://live.bilivideo.com"}]}
       ]}]}]}
    """#.utf8))
    let live = try BiliAPI.liveOptions(json,requested:400)
    #expect(live.qualities.map(\.id) == [400,150])
    #expect(live.qualities.map(\.label) == ["蓝光","高清"])
    #expect(live.current == 400)
    #expect(live.urls.map(\.path) == ["/b.m3u8"])
    let fallback = try BiliAPI.liveOptions(json,requested:999)
    #expect(fallback.current == 150)
    #expect(fallback.urls.map(\.path) == ["/a.m3u8"])
    #expect(throws:BiliError.self) { try BiliAPI.liveOptions(.null,requested:nil) }
}

@Test(.enabled(if:ProcessInfo.processInfo.environment["HARBOR_LIVE_TESTS"] == "1"))
func currentLiveMenu() async throws {
    let api = BiliAPI()
    let rooms = try await api.liveRooms()
    var checked = 0
    for room in rooms.prefix(5) {
        guard let id = room.roomID, let stream = try? await api.liveStream(id) else { continue }
        let menu = await api.confirmedLiveQualities(roomID:id,stream:stream)
        print("HLS options",menu.map { ($0.id,$0.label) },"current",stream.current)
        #expect(stream.qualities.contains { $0.id == stream.current })
        #expect(Set(stream.qualities.map(\.id)).count == stream.qualities.count)
        #expect(menu.contains { $0.id == stream.current })
        if let alternate = menu.last(where: { $0.id != stream.current }) {
            let next = try await api.liveStream(id,qn:alternate.id)
            print("HLS switch",alternate.id,next.current)
            #expect(next.current == alternate.id)
        }
        checked += 1
        if checked == 2 { break }
    }
    #expect(checked > 0)
}

@Test func liveMenuRejectsSilentDowngrades() async {
    let tiers = [10000,400,250,150].map { LiveQuality(id:$0,label:String($0)) }
    let stream = LiveStream(urls:[],qualities:tiers,current:250)
    let menu = await BiliAPI.confirmedOptions(stream) { tier in
        if tier == 10000 { throw URLError(.timedOut) }
        return tier == 400 ? 250 : tier
    }
    #expect(menu.map(\.id) == [250,150])
}
