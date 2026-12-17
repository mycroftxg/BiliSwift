import SwiftUI

enum PlayerToolbarMenu: Hashable { case quality, episodes, compose, more }

struct PlayerToolbar<Panel: View>: View {
    let live, comments, danmaku: Bool
    let quality: String
    let fullScreen, tight, iconOnlyQuality, showEpisodes: Bool
    @Binding var activeMenu: PlayerToolbarMenu?
    let toggleComments, toggleDanmaku, toggleFullScreen: () -> Void
    let open: (PlayerToolbarMenu) -> Void
    @ViewBuilder let panel: (PlayerToolbarMenu) -> Panel

    private var size: CGFloat { tight ? 34 : 38 }
    private var spacing: CGFloat { tight ? 5 : 7 }
    private var commentTitle: String { live ? "直播聊天" : "评论区" }
    private var danmakuTitle: String { danmaku ? "隐藏画面弹幕" : "显示画面弹幕" }

    var body: some View {
        GlassEffectContainer(spacing: 2) {
            HStack(spacing: spacing) {
                HStack(spacing: 2) {
                    icon(commentTitle, "sidebar.right", active: comments, action: toggleComments)
                        .accessibilityValue(comments ? "已展开" : "已收起")
                    icon(danmakuTitle, "text.line.first.and.arrowtriangle.forward", active: danmaku, action: toggleDanmaku)
                        .accessibilityValue(danmaku ? "已开启" : "已关闭")
                }
                HStack(spacing: 2) {
                    if !live && showEpisodes {
                        icon("选集", "list.bullet", active:activeMenu == .episodes) { open(.episodes) }
                            .modifier(anchor(.episodes))
                    }
                    icon(live ? "发直播弹幕" : "发弹幕", "paperplane", active:activeMenu == .compose) { open(.compose) }
                        .modifier(anchor(.compose))
                }
                Button { open(.quality) } label: {
                    Group {
                        if iconOnlyQuality {
                            Image(systemName:"slider.horizontal.3").frame(width:size)
                        } else {
                            HStack(spacing:4) {
                                Text(quality).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                                Image(systemName:"chevron.up").font(.system(size:8,weight:.bold))
                            }.padding(.horizontal,9).frame(maxWidth:89)
                        }
                    }.frame(height:size).contentShape(.capsule)
                }
                .glassEffect(glass(activeMenu == .quality),in:.capsule)
                .help("选择画质和音轨").accessibilityLabel("画质，" + quality)
                .modifier(anchor(.quality))
                icon("更多播放选项","ellipsis",active:activeMenu == .more) { open(.more) }
                    .modifier(anchor(.more))
                icon(fullScreen ? "退出全屏" : "全屏播放",
                     fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                     action:toggleFullScreen)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size:13,weight:.medium))
        .foregroundStyle(.white)
        .environment(\.colorScheme,.dark)
    }

    private func glass(_ active: Bool) -> Glass {
        let styled: Glass = active ? .regular.tint(.blue.opacity(0.55)) : .regular.tint(.black.opacity(0.24))
        return styled.interactive()
    }

    private func icon(_ title:String, _ symbol:String, active:Bool=false, action:@escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:15,weight:active ? .semibold : .medium))
                .frame(width:size,height:size).contentShape(.circle)
        }
        .glassEffect(glass(active),in:.circle)
        .help(title).accessibilityLabel(title)
    }

    private func anchor(_ menu: PlayerToolbarMenu) -> PlayerToolbarPopover<Panel> {
        PlayerToolbarPopover(menu:menu,activeMenu:$activeMenu,panel:panel)
    }
}

private struct PlayerToolbarPopover<Panel:View>: ViewModifier {
    let menu:PlayerToolbarMenu
    @Binding var activeMenu:PlayerToolbarMenu?
    let panel:(PlayerToolbarMenu)->Panel
    func body(content:Content) -> some View {
        content.popover(isPresented:Binding(
            get:{ activeMenu == menu },
            set:{ shown in if !shown && activeMenu == menu { activeMenu = nil } }
        ),attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) {
            panel(menu)
        }
    }
}

struct PlayerMenuBackButton: View {
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            HStack(spacing:8) {
                Image(systemName:"chevron.left").font(.system(size:11,weight:.semibold))
                Text("更多播放选项").font(.callout.weight(.medium))
                Spacer(minLength:0)
            }
            .padding(.horizontal,10)
            .frame(minHeight:40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(),in:.capsule)
        .accessibilityLabel("返回更多播放选项")
    }
}
