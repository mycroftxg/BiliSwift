import AppKit
import AVFoundation
import HarborCore
import Testing
@testable import HarborBili

@Test @MainActor func danmakuClockReusesVisibleGlyphsWhileMenuUpdates() throws {
    let overlay=DanmakuLayerView(frame:NSRect(x:0,y:0,width:720,height:405))
    let player=AVPlayer()
    let schedule=DanmakuTimeline(comments:[
        Danmaku(id:1,time:1,text:"弹幕连续滚动",mode:1,color:0xffffff),
        Danmaku(id:2,time:1,text:"顶部弹幕",mode:5,color:0x88ccff)
    ],viewport:720,fontSize:17,density:12,lanes:4)
    let id=UUID()
    overlay.apply(player:player,timeline:schedule,id:id,pausedTime:2,playing:false,fps:60,fontSize:17)
    let before=try #require(overlay.layer?.sublayers)
    #expect(before.count==2)
    let positions=before.map(\.position)
    for i in 1...120 {
        if i.isMultiple(of:15) {
            // Native popover updates the host without changing comment data or the video.
            overlay.apply(player:player,timeline:schedule,id:id,pausedTime:0,playing:true,fps:60,fontSize:17)
        }
        overlay.drawFrame(at:2+Double(i)/60)
    }
    let after=try #require(overlay.layer?.sublayers)
    try #require(after.count==2)
    #expect(after[0] === before[0] && after[1] === before[1])
    #expect(after[0].position.x < positions[0].x)
    #expect(after[1].position == positions[1])
    overlay.drawFrame(at:100)
    #expect(overlay.layer?.sublayers?.isEmpty != false)
}
