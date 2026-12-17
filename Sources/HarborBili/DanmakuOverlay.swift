import SwiftUI
import AppKit
import AVFoundation
import QuartzCore
import HarborCore

/// Playback and glyph positions have their own clock, independent of SwiftUI
/// menu layout. Only newly visible comments allocate text layers.
struct DanmakuOverlay: View {
    let items:[Danmaku],revision:Int,player:AVPlayer,seconds:Double,playing:Bool,reduceMotion:Bool
    var lowPower:Bool=false
    var fontSize:Double=17
    var density:Int=24
    var speed:Double=1
    @State private var schedule:DanmakuTimeline?
    @State private var scheduleID=UUID()

    var body:some View {
        GeometryReader { geometry in
            let lineHeight=fontSize+10
            let laneCount=max(1,min(12,Int(max(1,min(geometry.size.height*0.48,geometry.size.height-220))/lineHeight)))
            DanmakuLayerHost(player:player,schedule:schedule,scheduleID:scheduleID,seconds:seconds,playing:playing,
                             fps:reduceMotion ? 2 : (lowPower || ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60),
                             fontSize:fontSize)
                .task(id:"\(Int(geometry.size.width))|\(laneCount)|\(fontSize)|\(density)|\(speed)|\(reduceMotion)|\(revision)") {
                    if schedule != nil { do {try await Task.sleep(for:.milliseconds(90))} catch {return} }
                    let build=Task.detached(priority:.userInitiated) { [items, reduceMotion, width = geometry.size.width, fontSize, density, speed] in
                        let comments=reduceMotion ? items.map {Danmaku(id:$0.id,time:$0.time,text:$0.text,mode:$0.mode==4 ? 4:5,color:$0.color)}:items
                        return DanmakuTimeline(comments:comments,viewport:width,fontSize:fontSize,density:density,lanes:laneCount,speedMultiplier:speed)
                    }
                    let timeline=await withTaskCancellationHandler(operation:{await build.value},onCancel:{build.cancel()})
                    guard !Task.isCancelled else {return}
                    schedule=timeline
                    scheduleID=UUID()
                }
        }.clipped()
    }
}

private struct DanmakuLayerHost: NSViewRepresentable {
    let player:AVPlayer
    let schedule:DanmakuTimeline?
    let scheduleID:UUID
    let seconds:Double
    let playing:Bool
    let fps:Float
    let fontSize:Double

    func makeNSView(context:Context)->DanmakuLayerView { DanmakuLayerView(frame:.zero) }
    func updateNSView(_ view:DanmakuLayerView,context:Context) {
        view.apply(player:player,timeline:schedule,id:scheduleID,pausedTime:seconds,playing:playing,fps:fps,fontSize:fontSize)
    }
    static func dismantleNSView(_ view:DanmakuLayerView,coordinator:()) { view.stopTicks() }
}

final class DanmakuLayerView:NSView {
    private struct Key:Hashable { let id:Int; let start:Double; let lane:Int; let mode:Int }
    private var displayed:[Key:CATextLayer]=[:]
    private var timeline:DanmakuTimeline?
    private var scheduleID:UUID?
    private weak var player:AVPlayer?
    private var link:CADisplayLink?
    private var playing=false
    private var fps:Float=60
    private var pausedTime:Double=0
    private var fontSize:Double=17
    private var lastTime:Double?
    private var lastSize:CGSize = .zero
    private var lastScale:CGFloat=0

    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        layer?.masksToBounds=true
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point:NSPoint)->NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopTicks()
        lastTime=nil
        syncTicks()
        drawFrame(at:playing ? (player?.currentTime().seconds ?? pausedTime) : pausedTime)
    }

    func apply(player:AVPlayer,timeline:DanmakuTimeline?,id:UUID,pausedTime:Double,playing:Bool,fps:Float,fontSize:Double) {
        if scheduleID != id || self.fontSize != fontSize || self.player !== player {
            for text in displayed.values { text.removeFromSuperlayer() }
            displayed.removeAll()
            self.timeline=timeline
            scheduleID=id
            lastTime=nil
        }
        self.player=player
        self.pausedTime=pausedTime
        self.playing=playing
        self.fontSize=fontSize
        if self.fps != fps { self.fps=fps; stopTicks() }
        syncTicks()
        // Active video uses only the display link; paused seeks must repaint too.
        if !playing { drawFrame(at:pausedTime) }
    }

    private func syncTicks() {
        guard playing,window != nil else { stopTicks();return }
        guard link == nil else {return}
        let display=displayLink(target:self,selector:#selector(tick))
        display.preferredFrameRateRange=CAFrameRateRange(minimum:fps,maximum:fps,preferred:fps)
        display.add(to:.main,forMode:.common)
        display.add(to:.main,forMode:.eventTracking)
        link=display
    }
    func stopTicks() { link?.invalidate();link=nil }
    @objc private func tick(_ sender:CADisplayLink) {
        guard let player else {return}
        drawFrame(at:player.currentTime().seconds)
    }

    override func layout() {
        super.layout()
        if !playing { drawFrame(at:pausedTime) }
    }

    func drawFrame(at time:Double) {
        guard time.isFinite, let root=layer,bounds.width>0,bounds.height>0 else {return}
        let scale=window?.backingScaleFactor ?? 2
        guard lastTime != time || lastSize != bounds.size || lastScale != scale else {return}
        lastTime=time;lastSize=bounds.size;lastScale=scale
        let entries=timeline?.active(at:time) ?? []
        var visible=Set<Key>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in entries {
            let k=Key(id:entry.item.id,start:entry.start,lane:entry.lane,mode:entry.item.mode)
            visible.insert(k)
            let text:CATextLayer
            if let existing=displayed[k] { text=existing }
            else {
                text=CATextLayer()
                text.alignmentMode = .center
                text.truncationMode = .none
                let rgb=entry.item.color
                let color=NSColor(srgbRed:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255,alpha:1)
                text.string=NSAttributedString(string:entry.item.text,attributes:[
                    .font:NSFont.systemFont(ofSize:fontSize,weight:.semibold),.foregroundColor:color
                ])
                text.bounds=CGRect(x:0,y:0,width:max(1,entry.width),height:fontSize+6)
                text.shadowColor=NSColor.black.cgColor
                text.shadowOpacity=0.9
                text.shadowRadius=1.5
                text.shadowOffset=CGSize(width:0.5,height:-1)
                displayed[k]=text
                root.addSublayer(text)
            }
            if text.contentsScale != scale {text.contentsScale=scale}
            let lane=Double(entry.lane)*(fontSize+10)
            let y=entry.item.mode==4 ? 135+lane : bounds.height-(entry.item.mode==5 ? 64+lane:110+lane)
            text.position=CGPoint(x:entry.centerX(viewport:bounds.width,at:time),y:y)
        }
        for k in displayed.keys.filter({ !visible.contains($0) }) { displayed.removeValue(forKey:k)?.removeFromSuperlayer() }
        CATransaction.commit()
    }
}
