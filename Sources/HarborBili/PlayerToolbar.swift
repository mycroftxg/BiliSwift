import SwiftUI

struct PlayerToolbar: View {
    let live: Bool
    let comments: Bool
    let danmaku: Bool
    let quality: String
    let fullScreen: Bool
    let tight: Bool
    let toggleComments, toggleDanmaku, openQuality, openMore, toggleFullScreen: () -> Void

    private var name: String { live ? "聊天" : "评论区" }

    var body: some View {
        HStack(spacing: tight ? 6 : 10) {
            HStack(spacing: 2) {
                action(name, icon:"sidebar.right", active:comments, perform:toggleComments)
                    .help((comments ? "收起" : "展开") + (live ? "直播聊天侧栏" : "评论侧栏"))
                action("弹幕", icon:"text.line.first.and.arrowtriangle.forward", active:danmaku, perform:toggleDanmaku)
                    .help(danmaku ? "隐藏画面弹幕" : "显示画面弹幕")
            }.padding(3).playerPill()
            HStack(spacing: 0) {
                Button(action:openQuality) {
                    HStack(spacing:4) {
                        Text(quality).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.76)
                        Image(systemName:"chevron.up").font(.system(size:9,weight:.bold))
                    }.padding(.horizontal,10).frame(maxWidth:tight ? 86 : 108).frame(height:32).contentShape(.rect)
                }.help("选择画质和音轨").accessibilityLabel("画质，" + quality)
                Rectangle().fill(.white.opacity(0.22)).frame(width:1,height:14)
                Button(action:openMore) {
                    Image(systemName:"ellipsis").font(.system(size:15,weight:.bold))
                        .frame(width:38,height:32).contentShape(.rect)
                }.help("更多播放选项").accessibilityLabel("更多播放选项")
            }.padding(3).playerPill()
            Button(action:toggleFullScreen) {
                Image(systemName:fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .frame(width:38,height:38).contentShape(.circle)
            }.playerPill().help(fullScreen ? "退出全屏":"全屏播放")
                .accessibilityLabel(fullScreen ? "退出全屏":"全屏播放")
        }.buttonStyle(.plain).font(.system(size:13,weight:.medium)).foregroundStyle(.white)
    }

    private func action(_ title:String, icon:String, active:Bool, perform:@escaping () -> Void) -> some View {
        Button(action:perform) {
            HStack(spacing:5) {
                if !tight { Image(systemName:icon) }
                Text(title).fixedSize()
                if active { Circle().frame(width:5,height:5).accessibilityHidden(true) }
            }.foregroundStyle(active ? Color.black : Color.white)
                .frame(width:(title == "评论区" ? 12 : 0) + (tight ? 56 : 78),height:32)
                .background(active ? Color.white.opacity(0.94) : .clear,in:.capsule).contentShape(.capsule)
        }.accessibilityLabel(title).accessibilityValue(active ? "已开启" : "已关闭")
    }
}

private extension View {
    func playerPill() -> some View {
        background(.black.opacity(0.46), in:.capsule)
            .background(.ultraThinMaterial, in:.capsule)
            .overlay(Capsule().strokeBorder(.white.opacity(0.19),lineWidth:0.8).allowsHitTesting(false))
    }
}
