import SwiftUI
import AppKit
import AVFoundation
import HarborCore

private enum PlayerPopover:String { case quality,speed,subtitles,episodes,danmaku,info,more }
struct PlayerPanel:View {
    @Environment(AccountSession.self) private var account
    @State private var login = false
    private func requestLogin() { popover = nil; login = true }
    @Environment(PlaybackController.self) private var controller
    @Environment(AppPreferences.self) private var preferences
    @Environment(WindowPresentation.self) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var immersive=false
    var onBack:()->Void = {}
    var onMinimize:()->Void = {}
    @State private var scrubbing=false
    @State private var scrub:Double=0
    @State private var controlsVisible=true
    @State private var lastInteraction=Date()
    @State private var popover:PlayerPopover?
    @State private var draft=""
    @State private var draftTicket=UUID()
    private var draftTarget:String { "\(account.mid)|\(controller.video?.bvid ?? "")|\(controller.video?.roomID ?? 0)|\(controller.cid)" }
    private var editingText:Bool { NSApp.keyWindow?.firstResponder is NSTextView }
    @State private var sending=false
    @State private var toast:String?
    @State private var toastTask:Task<Void,Never>?
    @State private var fetchingEpisodes=false
    @State private var episodeFailure:String?
    @State private var liking=false
    @State private var liked=false
    @GestureState private var likePointerDown = false
    @State private var likePress: Task<Void, Never>?
    @State private var likePressCancelled = false
    @State private var likePressSubmitted = false
    @State private var holdProgress: CGFloat = 0
    @State private var triplePending = false
    @State private var likeRevision = UUID()
    private let likeHoldDuration = 0.85
    @FocusState private var focused:Bool
    var body:some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                VideoSurface(player:controller.player,onWindow:{presentation.attach($0)})
                    .frame(width:geometry.size.width,height:geometry.size.height)
                    .clipped()
                if controller.showDanmaku {
                    DanmakuOverlay(items:controller.danmaku,revision:controller.danmakuRevision,player:controller.player,seconds:controller.seconds,playing:controller.playing,reduceMotion:reduceMotion,lowPower:preferences.values.lowPowerMode,fontSize:preferences.values.danmakuSize,density:preferences.values.danmakuDensity,speed:preferences.values.danmakuSpeed)
                        .id(controller.cid).opacity(preferences.values.danmakuOpacity).allowsHitTesting(false).accessibilityHidden(true)
                }
                if let next=controller.nextEpisode,controller.showNextPreview {
                    VStack { Spacer()
                        HStack { Spacer()
                            NextEpisodeCard(title:next.title,cover:next.video?.cover ?? "",countdown:controller.nextCountdown) {
                                Task { await controller.playNextEpisode() }
                            }
                        }
                    }.padding(.trailing,24).padding(.bottom,132)
                    .transition(.asymmetric(
                        insertion:.move(edge:.trailing).combined(with:.opacity),
                        removal:.move(edge:.trailing).combined(with:.opacity)
                    ))
                    .animation(reduceMotion ? nil : .spring(response:0.42,dampingFraction:0.93),value:controller.showNextPreview)
                }
                VStack { Spacer();if !controller.subtitle.isEmpty {
                    Text(controller.subtitle).font(.system(size:preferences.values.subtitleSize,weight:.medium))
                        .foregroundStyle(.white).multilineTextAlignment(.center).padding(10)
                        .background(.black.opacity(0.7),in:.rect(cornerRadius:8))
                        .padding(.horizontal,40).padding(.bottom,controlsVisible ? 125:26)
                } }.allowsHitTesting(false)
                if controller.loading,!controlsVisible { ProgressView().controlSize(.large).tint(.white).frame(width:76,height:76).glassEffect(.regular,in:.circle).overlay { Circle().strokeBorder(.white.opacity(0.08),lineWidth:1) } }
                if let error = controller.error {
                    ViewingNotice(issue: controller.viewingIssue, fallback: error, video: controller.video,
                                  login: requestLogin, retry: retry, back: onBack)
                } else if controller.manifest?.preview == true && controller.ended {
                    ViewingNotice(issue: .preview, fallback: "", video: controller.video,
                                  login: requestLogin, retry: retry, back: onBack)
                } else if controlsVisible {
                    controls(size:geometry.size)
                        .foregroundStyle(.white)
                        .transition(reduceMotion ? .identity:.opacity)
                }
            }
            .frame(width:geometry.size.width,height:geometry.size.height)
            .clipped()
            .overlay(alignment:.bottomLeading) {
                if let toast = controller.switchStatus ?? toast {
                    Text(toast)
                        .font(.system(size:13,weight:.medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(.horizontal,16).padding(.vertical,9)
                        .glassEffect(.regular,in:.capsule)
                        .shadow(color:.black.opacity(0.25),radius:12,y:5)
                        .padding(.leading,32).padding(.bottom,186)
                        .transition(.asymmetric(
                            insertion:.move(edge:.leading).combined(with:.opacity),
                            removal:.move(edge:.leading).combined(with:.opacity)
                        ))
                        .allowsHitTesting(false)
                }
            }
            .environment(\.colorScheme,.dark)
            .animation(reduceMotion ? nil : .easeInOut(duration:0.18),value:controlsVisible)
            .onChange(of:controller.notice,initial:true) { _, value in
                if let value,!value.isEmpty { showToast(value);Task { @MainActor in controller.notice=nil } }
            }
                .contentShape(.rect)
                .onContinuousHover { phase in if case .active = phase { reveal() } }
                .onHover { inside in if !inside { hideControls() } }
                .simultaneousGesture(TapGesture().onEnded { reveal() })
                .focusable().focused($focused).focusEffectDisabled()
                .onKeyPress(.space) { guard !editingText else {return .ignored};controller.toggle();reveal();return .handled }
                .onKeyPress(.leftArrow) { guard !editingText else {return .ignored};controller.seek(controller.seconds-10);reveal();return .handled }
                .onKeyPress(.rightArrow) { guard !editingText else {return .ignored};controller.seek(controller.seconds+10);reveal();return .handled }
                .onExitCommand { if presentation.fullScreen { presentation.exitFullScreen() } else { onBack() } }
        }
        .modifier(PlayerSizing(immersive:immersive))
            .task {
                if immersive { focused=true }
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(300)) } catch { return }
                    let hide=preferences.values.autoHide && controller.playing && !controller.loading && controller.error==nil && !scrubbing && !likePointerDown && !liking && popover==nil && Date().timeIntervalSince(lastInteraction)>1.0
                    if hide,controlsVisible { hideControls() }
                    if !controller.playing,!controlsVisible { controlsVisible=true }
                }
            }
            .task(id:"\(controller.video?.bvid ?? "")|\(account.mid)") {
                resetLikePress()
                liked=false
                let revision = likeRevision
                if let video=controller.video,video.roomID==nil {
                    do {let value=try await BiliAPI.shared.request("/x/web-interface/archive/has/like",["bvid":video.bvid]);if !Task.isCancelled, controller.video?.bvid == video.bvid, likeRevision == revision { liked = value.int == 1 }} catch {}
                }
            }
            .onChange(of:draftTarget) { _,_ in
                draftTicket=UUID();draft="";sending=false
            }
            .onChange(of: likePointerDown) { _, down in
                if !down { resetLikePress() }
            }
            .sheet(isPresented:$login) { LoginSheet().environment(account) }
            .onDisappear { resetLikePress() }
            .onChange(of:preferences.values.danmaku) { _,value in controller.showDanmaku=value }
    }
    private func controls(size:CGSize)->some View {
        ZStack {
            VStack { LinearGradient(colors:[.black.opacity(0.3),.clear],startPoint:.top,endPoint:.bottom).frame(height:100);Spacer();LinearGradient(colors:[.clear,.black.opacity(0.72),.black.opacity(0.85)],startPoint:.top,endPoint:.bottom).frame(height:210) }.allowsHitTesting(false)
            VStack(spacing:0) {
                HStack(alignment:.center,spacing:12) {
                    if immersive,preferences.values.backgroundPlayback {
                        roundButton("收起播放器，继续播放",symbol:"chevron.down",size:36,action:onMinimize)
                    } else {
                        backButton
                    }
                    if controller.manifest?.preview == true {
                        AccessBadge(issue: .preview, text: "试看")
                    }
                    Spacer()
                    if controller.video?.roomID == nil {
                        likeButton
                    }
                    HStack(spacing:10) {
                        Button { controller.setVolume(controller.volume>0 ? 0:preferences.values.volume) } label:{ Image(systemName:controller.volume==0 ? "speaker.slash.fill":"speaker.wave.2.fill") }.buttonStyle(.plain).accessibilityLabel("静音或恢复音量")
                        Slider(value:Binding(get:{controller.volume},set:{controller.setVolume($0)}),in:0...1).tint(.white).frame(width:100).accessibilityLabel("音量")
                    }
                    .padding(.horizontal,14)
                    .frame(height:36)
                    .glassEffect(.regular,in:.capsule)
                }
                Spacer()
                HStack(spacing:32) {
                    if controller.video?.roomID==nil {roundButton("后退 10 秒",symbol:"gobackward.10",size:52) { controller.seek(controller.seconds-10) }}
                    if controller.ended {
                        Button { controller.replay() } label:{
                            VStack(spacing:4) {
                                Image(systemName:"arrow.counterclockwise").font(.system(size:26,weight:.medium))
                                Text("从头播放").font(.caption.weight(.semibold))
                            }.frame(width:96,height:96)
                        }.buttonStyle(.glass).buttonBorderShape(.circle).help("从头播放").accessibilityLabel("从头播放")
                    } else if controller.loading {
                        ProgressView().controlSize(.large).tint(.white).frame(width:76,height:76).glassEffect(.regular,in:.circle).overlay { Circle().strokeBorder(.white.opacity(0.08),lineWidth:1) }
                    } else {
                        roundButton(controller.playing ? "暂停":"播放",symbol:controller.playing ? "pause.fill":"play.fill",size:76) { controller.toggle() }
                    }
                    if controller.video?.roomID==nil {roundButton("前进 10 秒",symbol:"goforward.10",size:52) { controller.seek(controller.seconds+10) }}
                }
                Spacer()
                let compact = size.width < 1320
                let tight = size.width < 720
                let titleSize = min(23,max(14,size.width/60))
                VStack(alignment:.leading,spacing:12) {
                    HStack(alignment:.bottom,spacing:12) {
                        if !tight { titleBlock(compact:compact,titleSize:titleSize) }
                        else { Spacer(minLength:0) }
                        controlButtons(tight:tight)
                            .fixedSize(horizontal:true,vertical:false)
                            .layoutPriority(1)
                    }
                    if controller.video?.roomID != nil {
                        HStack(spacing:10) {
                            Circle().fill(.red).frame(width:6,height:6)
                            Text("直播中").font(.system(size:11,weight:.semibold))
                            Text("已观看 "+time(controller.seconds)).font(.system(size:11)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                            Spacer()
                            if controller.loading { Text("缓冲中…").font(.system(size:11)).foregroundStyle(.white.opacity(0.7)) }
                        }.padding(.horizontal,14).padding(.vertical,8).frame(width:immersive ? 360:300).glassEffect(.regular,in:.capsule)
                    } else {
                        HStack(spacing:10) {
                            Text(time(scrubbing ? scrub:controller.seconds)).font(.system(size:11,weight:.medium)).monospacedDigit().foregroundStyle(.white.opacity(0.75)).frame(minWidth:34).contentTransition(.numericText()).animation(.snappy(duration:0.18),value:time(scrubbing ? scrub:controller.seconds))
                            Slider(value:Binding(get:{scrubbing ? scrub:controller.seconds},set:{scrub=$0}),in:0...max(1,controller.duration),onEditingChanged:{ editing in
                                if editing { scrub=controller.seconds;scrubbing=true } else { controller.seek(scrub);scrubbing=false };reveal()
                            }).tint(.white).controlSize(.small).accessibilityLabel("播放进度")
                            Text("−"+time(max(0,controller.duration-(scrubbing ? scrub:controller.seconds)))).font(.system(size:11,weight:.medium)).monospacedDigit().foregroundStyle(.white.opacity(0.75)).frame(minWidth:40).contentTransition(.numericText(countsDown:true)).animation(.snappy(duration:0.18),value:time(max(0,controller.duration-(scrubbing ? scrub:controller.seconds))))
                        }.padding(.horizontal,14).padding(.vertical,8).glassEffect(.regular,in:.capsule)
                    }
                }
            }
            .padding(immersive ? 24:18)
        }
    }
    @ViewBuilder
    private func titleBlock(compact:Bool,titleSize:CGFloat)->some View {
        VStack(alignment:.leading,spacing:3) {
            Text(controller.video?.author ?? "")
                .font(.system(size:max(10,titleSize*0.55),weight:.medium))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1).truncationMode(.tail)
            MarqueeText(text:controller.video?.title ?? "",
                        font:.system(size:titleSize,weight:.semibold),
                        height:titleSize*1.4,fadeEdges:true)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .shadow(color:.black.opacity(0.9),radius:3,y:1)
    }

    private func controlButtons(tight:Bool) -> some View {
        PlayerToolbar(live:controller.video?.roomID != nil, comments:controller.commentsOpen,
                      danmaku:controller.showDanmaku, quality:qualityButtonTitle,
                      fullScreen:presentation.fullScreen, tight:tight) {
            reveal()
            withAnimation(reduceMotion ? nil : .snappy(duration:0.25)) { controller.commentsOpen.toggle() }
        } toggleDanmaku: {
            reveal()
            controller.showDanmaku.toggle()
            showToast(controller.showDanmaku ? "已显示画面弹幕" : "已隐藏画面弹幕")
        } openQuality: {
            reveal(); controller.checkLiveOptions(); popover = .quality
        } openMore: {
            reveal(); popover = .more
        } toggleFullScreen: {
            reveal()
            if !immersive { presentation.immersive = true }
            presentation.toggleFullScreen()
        }
        .popover(isPresented:Binding(get:{popover != nil},set:{if !$0 {popover=nil; reveal()}})) {
            if let panel = popover {
                VStack(alignment:.leading,spacing:12) {
                    if panel != .more && panel != .quality {
                        Button { popover = .more } label: { Label("更多播放选项",systemImage:"chevron.left") }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    }
                    if panel == .quality {
                        ViewThatFits(in:.vertical) {
                            popoverContent(panel).fixedSize(horizontal:false,vertical:true)
                            ScrollView { popoverContent(panel) }
                        }.frame(maxHeight:460)
                    } else { popoverContent(panel) }
                }.padding(18).frame(width:panel == .info || panel == .episodes ? 400:320)
                    .environment(\.colorScheme,preferences.colorScheme ?? .dark)
            }
        }
    }

    private var backButton:some View {
        roundButton(immersive ? "返回视频详情":"停止播放并返回详情",symbol:"chevron.left",size:36,action:onBack)
    }
    private func roundButton(_ title:String,symbol:String,size:CGFloat,action:@escaping()->Void)->some View {
        Button { reveal();action() } label:{ Image(systemName:symbol).font(.system(size:size>60 ? 30: size>45 ? 23:16,weight:.medium)).frame(width:size,height:size) }
            .buttonStyle(.glass).buttonBorderShape(.circle).help(title).accessibilityLabel(title)
    }
    private func option(_ title:String, _ symbol:String, _ panel:PlayerPopover, value:String = "") -> some View {
        Button {
            popover = panel
        } label: {
            HStack(spacing:10) {
                Image(systemName:symbol).frame(width:20).foregroundStyle(.secondary)
                Text(title)
                Spacer()
                Text(value).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName:"chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
            }.frame(height:32).contentShape(.rect)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func popoverContent(_ panel:PlayerPopover)->some View {
        @Bindable var prefs=preferences
        switch panel {
        case .more:
            VStack(alignment:.leading,spacing:6) {
                Text("播放选项").font(.headline).padding(.bottom,4)
                if controller.video?.roomID == nil {
                    option("播放速度","speedometer",.speed,value:"\(controller.rate.formatted())×")
                    option("字幕","captions.bubble",.subtitles,value:controller.subtitleChoices.first { $0.id == controller.subtitleID }?.title ?? "关闭")
                    if controller.episodes.count != 1 { option("选集","list.bullet",.episodes) }
                } else {
                    Button { popover=nil; Task { await controller.retryLive() } } label: {
                        Label("重新连接直播",systemImage:"arrow.clockwise").frame(height:32)
                    }.buttonStyle(.plain)
                }
                option("弹幕设置与发送","text.alignleft",.danmaku,value:controller.showDanmaku ? "显示":"隐藏")
                Divider()
                option("播放信息","info.circle",.info)
            }
        case .quality:
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Label(account.viewer.title, systemImage: account.vip ? "crown.fill" : "person.crop.circle")
                        .font(.caption.bold()).foregroundStyle(account.vip ? Color.pink : Color.secondary)
                    Spacer()
                    if !account.loggedIn { Button("登录查看可用画质", action: requestLogin).buttonStyle(.glassProminent).controlSize(.small) }
                }
                if controller.manifest?.preview == true {
                    AccessBadge(issue: .preview)
                    Text(ViewingIssue.preview.detail(for: account.viewer)).font(.caption).foregroundStyle(.secondary)
                }
                if controller.video?.roomID != nil {
                    Text("直播画质").font(.headline)
                    ForEach(controller.liveQualities) { quality in
                        choice(quality.label,selected:controller.liveQuality==quality.id) { Task { await controller.chooseLiveQuality(quality.id) };popover=nil }
                    }
                    if controller.checkingLiveQualities {
                        HStack { ProgressView().controlSize(.mini); Text("正在检查其他线路…") }.font(.caption)
                    } else {
                        Text(controller.liveQualities.count > 1 ? "切换画质时会短暂重连。" : "当前仅有一条可用画质线路。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("画质").font(.headline)
                    ForEach(controller.qualityOptions) { track in
                        choice(qualityMenuTitle(track.label),selected:controller.selectedVideo?.quality==track.quality,dolby:track.label.contains("杜比")) { Task { await controller.choose(video:track) };popover=nil }

                    }
                    if controller.qualityOptions.isEmpty { Text("暂无可切换的画质").foregroundStyle(.secondary) }
                    QualityAccessList {
                        popover = nil
                        Task {
                            if await account.refreshAccess() { controller.reloadForAccount() }
                            else { showToast(account.message ?? "暂时无法刷新权益") }
                        }
                    }
                    Divider();Text("音轨").font(.headline)
                    ForEach(controller.audioChoices) { track in
                        choice(controller.sourceName(track),selected:controller.selectedAudio?.id==track.id,dolby:track.label.contains("杜比")) { Task { await controller.choose(audio:track) };popover=nil }
                    }
                    Text("仅列出当前片源提供的音轨。实际输出取决于设备和系统。").font(.caption).foregroundStyle(.secondary)
                }
            }
        case .speed:
            VStack(alignment:.leading,spacing:12) { Text("播放速度").font(.headline);ForEach([Float(0.5),0.75,1,1.25,1.5,2],id:\.self) { value in choice("\(value.formatted())×",selected:controller.rate==value) { controller.setRate(value);popover=nil } } }
        case .subtitles:
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("字幕").font(.headline)
                    Spacer()
                    Button("刷新") { controller.reloadSubtitles() }.font(.caption)
                }
                Toggle("播放时自动加载字幕", isOn: $prefs.values.autoSubtitles)
                    .onChange(of: prefs.values.autoSubtitles) { _, enabled in
                        if enabled, let first = controller.subtitleChoices.first { controller.chooseSubtitle(first) }
                    }
                if !controller.subtitleStatus.isEmpty {
                    Text(controller.subtitleStatus).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if controller.subtitleLoginRequired {
                    Button(account.loggedIn ? "重新登录" : "登录查看字幕", action: requestLogin).buttonStyle(.glassProminent)
                }
                if !controller.subtitleChoices.isEmpty {
                    choice("关闭本次字幕", selected:controller.subtitleID.isEmpty) { controller.chooseSubtitle(nil) }
                    ScrollView {
                        VStack(spacing:12) {
                            ForEach(controller.subtitleChoices) { track in
                                choice(track.title, selected: controller.subtitleID == track.id) {
                                    controller.chooseSubtitle(track)
                                }
                            }
                        }
                    }.frame(height:min(240, CGFloat(controller.subtitleChoices.count) * 34))
                }
            }
        case .episodes:
            VStack(alignment:.leading,spacing:8) {
                if fetchingEpisodes { ProgressView("正在获取选集…") }
                else if controller.episodes.count > 1 {
                    EpisodePicker(episodes:controller.episodes,currentIndex:controller.currentEpisodeIndex) { episode in
                        playEpisode(episode);popover=nil
                    }
                } else if episodeFailure == nil { Text("当前视频没有其他分集").foregroundStyle(.secondary) }
                if let episodeFailure { Text(episodeFailure).font(.caption).foregroundStyle(.secondary).padding(.horizontal,14).padding(.bottom,10) }
            }.task(id:controller.video?.bvid) {
                fetchingEpisodes=true; episodeFailure=nil
                defer { fetchingEpisodes=false }
                do { try await controller.ensureEpisodes() }
                catch { if !Task.isCancelled { episodeFailure=error.localizedDescription } }
            }
        case .danmaku:
            VStack(alignment:.leading,spacing:14) {
                Text("画面弹幕").font(.headline)
                Toggle("本次播放显示弹幕",isOn:Binding(get:{controller.showDanmaku},set:{controller.showDanmaku=$0}))
                if controller.video?.roomID == nil {
                    HStack {
                        Text(controller.danmakuStatus).foregroundStyle(.secondary)
                        Spacer()
                        Button("重新加载") { controller.reloadDanmaku() }
                    }.font(.caption)
                }
                LabeledContent("不透明度") { Slider(value:$prefs.values.danmakuOpacity,in:0.2...1).frame(width:140) }
                if !account.loggedIn {
                    Button("登录后发送弹幕", action: requestLogin).buttonStyle(.glassProminent)
                } else {
                TextField("发送一条弹幕",text:$draft).textFieldStyle(.roundedBorder)
                HStack { Spacer();Button("发送") { sendDanmaku() }.buttonStyle(.glassProminent).disabled(sending || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) }
                }
            }
        case .info: PlaybackInfo()
        }
    }
    private func choice(_ title:String,selected:Bool,dolby:Bool=false,action:@escaping()->Void)->some View {
        Button(action:action) {
            HStack(spacing:10) {
                if dolby { DolbyGlyph().frame(width:18,height:11) }
                Text(title).lineLimit(2)
                Spacer()
                if selected { Image(systemName:"checkmark").foregroundStyle(.tint) }
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(.rect)
        }.buttonStyle(.plain).font(.callout)
    }
    private var qualityButtonTitle:String {
        if controller.video?.roomID != nil {
            return controller.liveQualities.first { $0.id==controller.liveQuality }?.label ?? "直播画质"
        }
        let raw=controller.selectedVideo?.label ?? "画质"
        if let range=raw.range(of:" 高码率") { return String(raw[..<range.lowerBound])+"+" }
        if let range=raw.range(of:" 60帧") { return String(raw[..<range.lowerBound])+"60" }
        if let range=raw.range(of:" ") { return String(raw[..<range.lowerBound]) }
        return raw
    }
    private func qualityMenuTitle(_ raw:String)->String {
        if let range=raw.range(of:" 高码率") { return String(raw[..<range.lowerBound])+"+（高码率）" }
        return raw
    }
    private var likeButton: some View {
        Button { submitLike(triple: false) } label: {
            ZStack {
                if liking {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(liked ? Color.pink : Color.white)
                }

                if holdProgress > 0, !liking {
                    Circle().trim(from: 0, to: reduceMotion ? 1 : holdProgress)
                        .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(2)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help("单击点赞，长按一键三连")
        .accessibilityLabel(liked ? "取消点赞" : "点赞")
        .accessibilityValue(triplePending ? "正在三连" : "")
        .accessibilityAction(named: Text("一键三连")) { submitLike(triple: true) }
        .contextMenu {
            Button("一键三连", systemImage: "hand.thumbsup.fill") { submitLike(triple: true) }
        }
        .highPriorityGesture(likePressGesture)
    }

    private var likePressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($likePointerDown) { _, down, _ in down = true }
            .onChanged { value in
                guard !liking, !likePressCancelled, !likePressSubmitted else { return }
                guard hypot(value.translation.width, value.translation.height) <= 10 else {
                    resetLikePress()
                    likePressCancelled = true
                    return
                }
                guard likePress == nil, let video = controller.video else { return }
                reveal()
                withAnimation(reduceMotion ? nil : .linear(duration: likeHoldDuration)) { holdProgress = 1 }
                likePress = Task {
                    do { try await Task.sleep(for: .seconds(likeHoldDuration)) } catch { return }
                    guard !Task.isCancelled, controller.video?.bvid == video.bvid else { return }
                    likePressSubmitted = true
                    submitLike(triple: true)
                }
            }
            .onEnded { value in
                let shouldLike = likePress != nil && !likePressSubmitted && !likePressCancelled
                    && hypot(value.translation.width, value.translation.height) <= 10
                    && CGRect(x: 0, y: 0, width: 36, height: 36).contains(value.location)
                resetLikePress()
                if shouldLike { submitLike(triple: false) }
            }
    }

    private func resetLikePress() {
        likePress?.cancel()
        likePress = nil
        likePressCancelled = false
        likePressSubmitted = false
        holdProgress = 0
    }

    private func submitLike(triple: Bool) {
        guard !liking, let video = controller.video, video.roomID == nil else { return }
        guard account.loggedIn else { requestLogin(); return }
        let wasLiked = liked
        likeRevision = UUID()
        liking = true
        triplePending = triple
        reveal()
        Task {
            defer { liking = false; triplePending = false }
            do {
                let response: JSON
                if triple {
                    response = try await BiliAPI.shared.request("/x/web-interface/archive/like/triple", ["bvid": video.bvid], post: true)
                } else {
                    response = try await BiliAPI.shared.request("/x/web-interface/archive/like", ["bvid": video.bvid, "like": wasLiked ? "2" : "1"], post: true)
                }
                guard controller.video?.bvid == video.bvid else { return }
                if triple {
                    liked = response["like"].bool
                    let coin = response["coin"].bool
                    let favorite = response["fav"].bool
                    var remaining: [String] = []
                    if !liked { remaining.append("点赞") }
                    if !coin { remaining.append("投币") }
                    if !favorite { remaining.append("收藏") }
                    controller.notice = remaining.isEmpty ? "三连成功" : "未完成：\(remaining.joined(separator: "、"))"
                } else {
                    liked = !wasLiked
                }
            } catch {
                guard controller.video?.bvid == video.bvid else { return }
                controller.notice = error.localizedDescription
            }
        }
    }
    private func reveal() {
        lastInteraction=Date()
        controlsVisible=true
    }
    private func showToast(_ text:String) {
        guard !text.isEmpty else { return }
        toastTask?.cancel()
        withAnimation(.spring(response:0.55,dampingFraction:0.88)) { toast=text }
        toastTask=Task { @MainActor in
            try? await Task.sleep(for:.seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration:0.45)) { toast=nil }
        }
    }
    private func hideControls() {
        guard preferences.values.autoHide,controller.playing,popover==nil,!scrubbing,!likePointerDown,!liking else { return }
        withAnimation(reduceMotion ? nil:.easeOut(duration:0.22)) { controlsVisible=false }
        if immersive || presentation.fullScreen {
            // 用系统"隐藏直到鼠标移动"：指针不会在全局卡死，任何移动都会自动恢复。
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
    private func time(_ value:Double)->String { let s=Int(value.isFinite ? max(0,value):0);return s>=3600 ? String(format:"%d:%02d:%02d",s/3600,(s/60)%60,s%60):String(format:"%d:%02d",s/60,s%60) }
    private func retry() { guard let video=controller.video,let library=controller.currentLibrary else { return };let cid=controller.cid,list=controller.episodes;Task { await controller.open(video:video,cid:cid,library:library,episodes:list) } }
    private func playEpisode(_ episode:Episode) {
        guard let current=controller.video,let library=controller.currentLibrary else{return}
        let list=controller.episodes
        Task {await controller.open(video:episode.video ?? current,cid:episode.cid,library:library,episodes:list)}
    }
    private func sendDanmaku() {
        guard !sending, let video = controller.video else { return }
        guard account.loggedIn else { requestLogin(); return }
        let ticket=draftTicket
        let submittedDraft = draft
        let text = submittedDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 100 else { showToast("最多 100 字"); return }
        sending = true
        let cid = controller.cid
        let progress = Int(controller.seconds * 1000)
        Task {
            guard ticket==draftTicket else {return}
            defer { if ticket==draftTicket {sending=false} }
            do {
                if let roomID = video.roomID {
                    try await BiliAPI.shared.sendLiveDanmaku(roomID: roomID, text: text)
                } else {
                    _ = try await BiliAPI.shared.request("/x/v2/dm/post", [
                        "type": "1", "oid": String(cid), "msg": text, "progress": String(progress),
                        "color": "16777215", "fontsize": "25", "pool": "0", "mode": "1",
                        "rnd": String(Int(Date().timeIntervalSince1970 * 1_000_000))
                    ], post: true)
                }
                guard ticket==draftTicket else {return}
                if draft == submittedDraft { draft = "" }
                showToast("弹幕已发送")
            } catch {
                guard ticket==draftTicket else {return}
                showToast("发送失败：\(error.localizedDescription)")
            }
        }
    }
}
struct PlaybackInfo:View {
    @State private var decoded=""
    @State private var outputRate:Int?
    @Environment(PlaybackController.self) private var p
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("播放状态").font(.title2.bold())
            LabeledContent("系统状态",value:p.outputStatus)
            LabeledContent("观看进度",value:p.syncStatus)
            LabeledContent("视频片源",value:p.selectedVideo.map { p.sourceName($0) } ?? "—")
            LabeledContent("视频编码",value:p.selectedVideo?.codec ?? "—")
            LabeledContent("音频片源",value:p.selectedAudio.map { p.sourceName($0) } ?? "—")
            LabeledContent("音频编码",value:p.selectedAudio?.codec ?? "—")
            LabeledContent("系统 HDR 能力",value:p.hdrEligible ? "具备播放条件":"未报告可用链路")
            Divider()
            Text("具备 HDR 条件或系统解码成功，不代表已确认当前屏幕的 HDR／杜比视界输出。Hi-Res 与杜比全景声的实际输出也需要设备验证。")
                .font(.caption).foregroundStyle(.secondary)
            if let rate=outputRate { LabeledContent("默认音频设备",value:"\(rate) Hz") }
            if !decoded.isEmpty { LabeledContent("系统音轨",value:decoded) }
        }.textSelection(.enabled)
        .task(id:p.selectedAudio?.url) {
            decoded=""
            if let track=p.player.currentItem?.tracks.compactMap({$0.assetTrack}).first(where:{$0.mediaType == .audio}),
               let desc=try? await track.load(.formatDescriptions).first,
               let format=CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,!Task.isCancelled {
                decoded="\(Int(format.mSampleRate)) Hz · \(format.mChannelsPerFrame) 声道"
            }
            while !Task.isCancelled {
                outputRate=AudioDeviceInfo.rate()
                try? await Task.sleep(for:.seconds(2))
            }
        }
    }
}
struct DanmakuOverlay:View {
    let items:[Danmaku],revision:Int,player:AVPlayer,seconds:Double,playing:Bool,reduceMotion:Bool
    var lowPower:Bool=false
    var fontSize:Double=17
    var density:Int=24
    var speed:Double=1
    @State private var schedule:DanmakuTimeline?
    var body:some View {
        GeometryReader { geometry in
            let lineHeight=fontSize+10
            let laneCount=max(1,min(12,Int(max(1,min(geometry.size.height*0.48,geometry.size.height-220))/lineHeight)))
            TimelineView(.animation(minimumInterval:reduceMotion ? 0.5:((lowPower || ProcessInfo.processInfo.isLowPowerModeEnabled) ? 1.0/30.0:1.0/60.0),paused:!playing)) { _ in
                let current = player.currentTime().seconds
                let time = playing && current.isFinite ? current : seconds
                Canvas(rendersAsynchronously:true) { context,size in
                    for entry in schedule?.active(at:time) ?? [] {
                        let color=entry.item.color
                        let text=Text(entry.item.text).font(.system(size:fontSize,weight:.semibold))
                            .foregroundStyle(Color(red:Double((color>>16)&255)/255,green:Double((color>>8)&255)/255,blue:Double(color&255)/255))
                        var layer=context
                        layer.addFilter(.shadow(color:.black.opacity(0.9),radius:1.5,x:0.5,y:1))
                        // 顶部/底部固定弹幕按屏幕中线居中；之前被画成左对齐，视觉上像错位。
                        let y=entry.item.mode==4 ? size.height-135-Double(entry.lane)*lineHeight : entry.item.mode==5 ? 64+Double(entry.lane)*lineHeight:110+Double(entry.lane)*lineHeight
                        layer.draw(layer.resolve(text),at:CGPoint(x:entry.centerX(viewport:size.width,at:time),y:y),anchor:.center)
                    }
                }
            }.clipped()
                .task(id:"\(Int(geometry.size.width))|\(laneCount)|\(fontSize)|\(density)|\(speed)|\(reduceMotion)|\(revision)") {
                    if schedule != nil { do {try await Task.sleep(for:.milliseconds(90))} catch {return} }
                    let build=Task.detached(priority:.userInitiated) { [items, reduceMotion, width = geometry.size.width, fontSize, density, speed] in
                        let comments=reduceMotion ? items.map {Danmaku(id:$0.id,time:$0.time,text:$0.text,mode:$0.mode==4 ? 4:5,color:$0.color)}:items
                        return DanmakuTimeline(comments:comments,viewport:width,fontSize:fontSize,density:density,lanes:laneCount,speedMultiplier:speed)
                    }
                    let timeline=await withTaskCancellationHandler(operation:{await build.value},onCancel:{build.cancel()})
                    guard !Task.isCancelled else {return};schedule=timeline
                }
        }.clipped()
    }
}

private struct PlayerSizing:ViewModifier {
    let immersive:Bool
    @ViewBuilder func body(content:Content)->some View {
        if immersive { content.frame(maxWidth:.infinity,maxHeight:.infinity) }
        else { content.aspectRatio(16/9,contentMode:.fit) }
    }
}

private struct PlayerCommentSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background(Color(white: 0.11).opacity(reduceTransparency ? 1 : 0.72))
            .glassEffect(.regular.tint(.black.opacity(0.12)), in: .rect(cornerRadius: 16))
            .clipShape(.rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.09)) }
            .environment(\.colorScheme, .dark)
    }
}

private struct PlayerCommentCloseButton: View {
    let onClose: () -> Void

    var body: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help("收起评论")
        .accessibilityLabel("收起评论")
    }
}

struct LiveChatPanel: View {
    let messages: [PlaybackController.LiveMessage]
    let status: String
    var onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("实时评论").font(.title3.bold()).foregroundStyle(.white)
                Spacer()
                PlayerCommentCloseButton(onClose: onClose)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            Divider().opacity(0.25)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if messages.isEmpty {
                        Text(status).font(.callout).foregroundStyle(.white.opacity(0.6))
                    }
                    ForEach(messages) { message in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(message.user.isEmpty ? "观众" : message.user)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                            CommentTextView(text: message.text, emotes: message.emotes)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    }
                }.padding(16)
            }
            .defaultScrollAnchor(.bottom)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: messages.last?.id)
        }
        .frame(maxHeight: .infinity)
        .modifier(PlayerCommentSurface())
        .padding(.vertical, 8).padding(.trailing, 8)
    }
}

struct CommentSidebar: View {
    let aid: Int
    let bvid: String
    var onClose: () -> Void
    @State private var store = CommentStore()
    @State private var order = BiliAPI.CommentOrder.hot
    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?
    @State private var showLogin = false
    @Environment(AccountSession.self) private var account

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("评论").font(.title3.bold())
                Spacer()
                CommentOrderPicker(order: $order)
                PlayerCommentCloseButton(onClose: onClose)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            Divider().opacity(0.25)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(store.comments, id: \.commentIdentity) { comment in
                        PlayerCommentRow(comment: comment, replies: store.replies[comment["rpid"].int] ?? [],
                                         loading: store.loadingReplies.contains(comment["rpid"].int), aid: store.aid,
                                         onExpand: { root in Task { await store.loadReplies(root: root) } },
                                         onReplied: { root in Task { await store.loadReplies(root: root, refresh: true) } })
                    }
                    if let error = store.error {
                        HStack {
                            Text(error).font(.callout).foregroundStyle(.secondary)
                            Button("重试") {
                                Task {
                                    if store.aid > 0 { await store.loadMore() }
                                    else { await store.start(aid: aid, bvid: bvid, order: order) }
                                }
                            }
                        }
                    } else if !store.loading, store.comments.isEmpty {
                        Text("暂无评论").font(.callout).foregroundStyle(.secondary)
                    } else {
                        AutoLoadFooter(hasMore: store.hasMore, loading: store.loading) { await store.loadMore() }
                    }
                }.padding(16)
            }
            .id(order)

            Divider().opacity(0.25)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("写评论…", text: $draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Button("发送") { Task { await send() } }
                        .buttonStyle(.glassProminent)
                        .disabled(store.aid == 0 || sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let sendError { Text(sendError).font(.callout).foregroundStyle(.red) }
            }
            .padding(12)
        }
        .foregroundStyle(.white)
        .modifier(PlayerCommentSurface())
        .padding(.vertical, 8).padding(.trailing, 8)
        .onChange(of:"\(aid)|\(bvid)|\(account.mid)") { _,_ in draft="";sendError=nil }
        .onReceive(NotificationCenter.default.publisher(for:CommentStore.changed)) { event in
            if event.object as? Int == store.aid {Task {await store.start(aid:aid,bvid:bvid,order:order)}}
        }
        .task(id: "\(aid)|\(bvid)|\(order)|\(account.mid)") {
            await store.start(aid: aid, bvid: bvid, order: order)
        }
        .sheet(isPresented: $showLogin) { LoginSheet().environment(account) }
    }

    private func send() async {
        guard !sending else { return }
        guard account.loggedIn else { showLogin = true; return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, store.aid > 0 else { return }
        sending = true
        sendError = nil
        defer { sending = false }
        do {
            let target=store.aid
            _ = try await BiliAPI.shared.postVideoComment(aid: target, text: text)
            guard store.aid==target else {return}
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            NotificationCenter.default.post(name:CommentStore.changed,object:target)
        } catch {
            sendError = error.localizedDescription
        }
    }
}

struct CommentOrderPicker: View {
    @Binding var order: BiliAPI.CommentOrder

    var body: some View {
        Picker("评论排序", selection: $order) {
            Text("按热度").tag(BiliAPI.CommentOrder.hot)
            Text("按时间").tag(BiliAPI.CommentOrder.latest)
        }
        .labelsHidden()
        .fixedSize()
    }
}

extension JSON {
    var commentIdentity: String {
        let exactID = self["rpid_str"].string
        return exactID.isEmpty ? self["rpid"].string : exactID
    }
}

struct PlayerCommentRow:View {
    @Environment(AccountSession.self) private var account
    @State private var login = false
    let comment:JSON
    let replies:[JSON]
    let loading:Bool
    let aid:Int
    let onExpand:(Int)->Void
    var onReplied:(Int)->Void = { _ in }
    @State private var liked:Bool
    @State private var likeCount:Int
    @State private var busy=false
    @State private var showReply=false
    @State private var draft=""
    @State private var sending=false
    @State private var message:String?

    init(comment:JSON,replies:[JSON],loading:Bool,aid:Int,onExpand:@escaping (Int)->Void,onReplied:@escaping (Int)->Void = { _ in }) {
        self.comment=comment;self.replies=replies;self.loading=loading;self.aid=aid
        self.onExpand=onExpand;self.onReplied=onReplied
        _liked=State(initialValue: comment["action"].int == 1)
        _likeCount=State(initialValue: comment["like"].int)
    }
    private var rpid:Int { comment["rpid"].int }
    private var rcount:Int { comment["rcount"].int }
    private var uname:String { comment["member"]["uname"].string.isEmpty ? "用户":comment["member"]["uname"].string }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(alignment:.top,spacing:10) {
                CoverImage(source:comment["member"]["avatar"].string,width:96,showsPlaceholderIcon:false)
                    .frame(width:34,height:34).clipShape(.circle).clipped()
                VStack(alignment:.leading,spacing:5) {
                    Text(uname).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.65))
                    CommentTextView(text:comment["content"]["message"].string,emotes:comment["content"].commentEmoteURLs)
                    if !comment["content"].commentPictureURLs.isEmpty {
                        CommentPictures(urls:comment["content"].commentPictureURLs)
                    }
                    HStack(spacing:14) {
                        Button { Task { await toggleLike() } } label:{
                            Label("\(likeCount)",systemImage:liked ? "hand.thumbsup.fill":"hand.thumbsup")
                                .foregroundStyle(liked ? Color.pink : Color.white.opacity(0.55))
                        }
                        .buttonStyle(.plain).disabled(busy)
                        .help(liked ? "取消点赞":"点赞")
                        .accessibilityLabel(liked ? "取消点赞":"点赞")

                        Button { if account.loggedIn { withAnimation(.snappy(duration:0.2)) { showReply.toggle() } } else { login = true } } label:{
                            Label(rcount>0 ? "\(rcount)" : "回复",systemImage:"bubble.right")
                                .foregroundStyle(showReply ? Color.cyan : Color.white.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .help("回复这条评论")
                        .accessibilityLabel("回复这条评论")
                    }.font(.caption2)
                    if let message { Text(message).font(.caption2).foregroundStyle(.white.opacity(0.6)) }
                    if showReply {
                        HStack(spacing:8) {
                            TextField("回复 @\(uname)",text:$draft,axis:.vertical)
                                .textFieldStyle(.plain)
                                .lineLimit(1...4)
                                .padding(.horizontal,10).padding(.vertical,7)
                                .background(.white.opacity(0.08),in:.rect(cornerRadius:8))
                                .onSubmit { Task { await sendReply() } }
                            Button(sending ? "发送中…":"发送") { Task { await sendReply() } }
                                .buttonStyle(.glass).controlSize(.small)
                                .disabled(sending || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            if !replies.isEmpty {
                VStack(alignment:.leading,spacing:10) {
                    ForEach(Array(replies.enumerated()),id:\.offset) { _,reply in
                        PlayerReplyRow(reply:reply,rootRpid:rpid,aid:aid,onReplied:onReplied)
                    }
                }
            } else if rcount>0 {
                Button(loading ? "加载回复…":"展开 \(rcount) 条回复") { onExpand(rpid) }
                    .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(.cyan).padding(.leading,44)
                    .disabled(loading)
            }
        }.sheet(isPresented:$login) { LoginSheet().environment(account) }
    }

    private func toggleLike() async {
        guard account.loggedIn else { login = true; return }
        guard !busy,rpid>0 else { return }
        busy=true;defer { busy=false }
        let target = !liked
        withAnimation(.snappy(duration:0.18)) {
            liked=target
            likeCount=max(0,likeCount+(target ? 1 : -1))
        }
        do {
            _=try await BiliAPI.shared.request("/x/v2/reply/action",["oid":"\(aid)","type":"1","rpid":"\(rpid)","action":target ? "1":"0"],post:true)
            message=nil
        } catch {
            withAnimation(.snappy(duration:0.18)) {
                liked = !target
                likeCount=max(0,likeCount+(target ? -1 : 1))
            }
            if case BiliError.loginRequired = error { message="请先登录后再点赞" }
            else { message="点赞失败：\(error.localizedDescription)" }
        }
    }

    private func sendReply() async {
        let text=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !sending,!text.isEmpty,rpid>0 else { return }
        sending=true;defer { sending=false }
        do {
            _=try await BiliAPI.shared.request("/x/v2/reply/add",["oid":"\(aid)","type":"1","root":"\(rpid)","parent":"\(rpid)","message":text,"plat":"1"],post:true)
            draft="";showReply=false;message="已回复"
            onReplied(rpid)
        } catch {
            if case BiliError.loginRequired = error { message="请先登录后再回复" }
            else { message="回复失败：\(error.localizedDescription)" }
        }
    }
}

/// 楼中楼回复：同样支持点赞与继续回复（root 用楼层根评论，parent 用当前回复）。
struct PlayerReplyRow:View {
    @Environment(AccountSession.self) private var account
    @State private var login = false
    let reply:JSON
    let rootRpid:Int
    let aid:Int
    var onReplied:(Int)->Void = { _ in }
    @State private var liked:Bool
    @State private var likeCount:Int
    @State private var busy=false
    @State private var showReply=false
    @State private var draft=""
    @State private var sending=false
    @State private var message:String?

    init(reply:JSON,rootRpid:Int,aid:Int,onReplied:@escaping (Int)->Void = { _ in }) {
        self.reply=reply;self.rootRpid=rootRpid;self.aid=aid;self.onReplied=onReplied
        _liked=State(initialValue: reply["action"].int == 1)
        _likeCount=State(initialValue: reply["like"].int)
    }
    private var rpid:Int { reply["rpid"].int }
    private var uname:String { reply["member"]["uname"].string.isEmpty ? "用户":reply["member"]["uname"].string }

    var body:some View {
        HStack(alignment:.top,spacing:8) {
            CoverImage(source:reply["member"]["avatar"].string,width:64,showsPlaceholderIcon:false)
                .frame(width:24,height:24).clipShape(.circle).clipped()
            VStack(alignment:.leading,spacing:3) {
                Text(uname).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.55))
                CommentTextView(text:reply["content"]["message"].string,emotes:reply["content"].commentEmoteURLs,font:.caption)
                if !reply["content"].commentPictureURLs.isEmpty {
                    CommentPictures(urls:reply["content"].commentPictureURLs)
                }
                HStack(spacing:12) {
                    Button { Task { await toggleLike() } } label:{
                        Label("\(likeCount)",systemImage:liked ? "hand.thumbsup.fill":"hand.thumbsup")
                            .foregroundStyle(liked ? Color.pink : Color.white.opacity(0.5))
                    }.buttonStyle(.plain).disabled(busy).accessibilityLabel(liked ? "取消点赞":"点赞")
                    Button { if account.loggedIn { withAnimation(.snappy(duration:0.2)) { showReply.toggle() } } else { login = true } } label:{
                        Label("回复",systemImage:"bubble.right").foregroundStyle(showReply ? Color.cyan : Color.white.opacity(0.5))
                    }.buttonStyle(.plain).accessibilityLabel("回复这条回复")
                }.font(.caption2)
                if let message { Text(message).font(.caption2).foregroundStyle(.white.opacity(0.6)) }
                if showReply {
                    HStack(spacing:8) {
                        TextField("回复 @\(uname)",text:$draft,axis:.vertical)
                            .textFieldStyle(.plain).lineLimit(1...4)
                            .padding(.horizontal,10).padding(.vertical,7)
                            .background(.white.opacity(0.08),in:.rect(cornerRadius:8))
                            .onSubmit { Task { await sendReply() } }
                        Button(sending ? "发送中…":"发送") { Task { await sendReply() } }
                            .buttonStyle(.glass).controlSize(.small)
                            .disabled(sending || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }.padding(.leading,44).sheet(isPresented:$login) { LoginSheet().environment(account) }
    }

    private func toggleLike() async {
        guard account.loggedIn else { login = true; return }
        guard !busy,rpid>0 else { return }
        busy=true;defer { busy=false }
        let target = !liked
        withAnimation(.snappy(duration:0.18)) {
            liked=target
            likeCount=max(0,likeCount+(target ? 1 : -1))
        }
        do {
            _=try await BiliAPI.shared.request("/x/v2/reply/action",["oid":"\(aid)","type":"1","rpid":"\(rpid)","action":target ? "1":"0"],post:true)
            message=nil
        } catch {
            withAnimation(.snappy(duration:0.18)) {
                liked = !target
                likeCount=max(0,likeCount+(target ? -1 : 1))
            }
            if case BiliError.loginRequired = error { message="请先登录后再点赞" }
            else { message="点赞失败：\(error.localizedDescription)" }
        }
    }

    private func sendReply() async {
        let text=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !sending,!text.isEmpty,rpid>0 else { return }
        sending=true;defer { sending=false }
        do {
            _=try await BiliAPI.shared.request("/x/v2/reply/add",["oid":"\(aid)","type":"1","root":"\(rootRpid)","parent":"\(rpid)","message":text,"plat":"1"],post:true)
            draft="";showReply=false;message="已回复"
            onReplied(rootRpid)
        } catch {
            if case BiliError.loginRequired = error { message="请先登录后再回复" }
            else { message="回复失败：\(error.localizedDescription)" }
        }
    }
}

/// 播放器/播放条共用的选集列表：自动滚到当前集，并高亮"正在播放"。
struct EpisodePicker:View {
    let episodes:[Episode]
    let currentIndex:Int?
    let onSelect:(Episode)->Void

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Text("选集").font(.headline)
                Text("\(episodes.count) 集").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let currentIndex,episodes.indices.contains(currentIndex) {
                    Text("正在播放 P\(episodes[currentIndex].page)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tint)
                }
            }.padding(.horizontal,14).padding(.vertical,12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(Array(episodes.enumerated()),id:\.offset) { index,episode in
                            let current = index == currentIndex
                            Button { onSelect(episode) } label:{
                                HStack(spacing:10) {
                                    Text("P\(episode.page)")
                                        .font(.caption2.weight(.bold))
                                        .frame(width:38,height:24)
                                        .background(current ? AnyShapeStyle(.tint.opacity(0.25)):AnyShapeStyle(.white.opacity(0.08)),in:.rect(cornerRadius:6))
                                    VStack(alignment:.leading, spacing:3) {
                                        Text(episode.title).font(.callout).lineLimit(2)
                                        if let badge = episode.video?.accessBadge {
                                            Text(badge).font(.caption2.bold()).foregroundStyle(.secondary)
                                        }
                                    }
                                        .frame(width:190,alignment:.leading)
                                        .fixedSize(horizontal:false,vertical:true)
                                        .foregroundStyle(current ? Color.primary:Color.secondary)
                                    Spacer(minLength:4)
                                    HStack(spacing:4) {
                                        if current {
                                            Image(systemName:"waveform").font(.caption).foregroundStyle(.tint)
                                            Text("正在播放").font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                                        } else {
                                            Image(systemName:"play.fill").font(.caption2).foregroundStyle(.tertiary)
                                        }
                                    }.frame(width:66,alignment:.trailing)
                                }
                                .frame(width:344,alignment:.leading)
                                .padding(.horizontal,8).padding(.vertical,7)
                                .background(current ? AnyShapeStyle(.tint.opacity(0.14)):AnyShapeStyle(.clear),in:.rect(cornerRadius:8))
                                .contentShape(.rect)
                            }.buttonStyle(.plain)
                            .id(index)
                        }
                    }.frame(width:360,alignment:.leading).padding(.vertical,8)
                }
                .frame(width:360)
                .onAppear { scroll(proxy) }
                .onChange(of:currentIndex) { _,_ in scroll(proxy) }
            }
            .frame(height:min(340,max(64,CGFloat(episodes.count)*48)))
        }
        .frame(width:360)
    }

    private func scroll(_ proxy:ScrollViewProxy) {
        guard let currentIndex,episodes.indices.contains(currentIndex) else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration:0.32)) {
                proxy.scrollTo(currentIndex,anchor:.center)
            }
        }
    }
}

private struct MarqueeWidthKey:PreferenceKey { static let defaultValue:CGFloat=0;static func reduce(value:inout CGFloat,nextValue:()->CGFloat){value=max(value,nextValue())} }

/// 标题过长时水平循环滚动，短标题保持静止。
struct MarqueeText:View {
    let text:String
    var font:Font = .body
    var height:CGFloat=22
    var fadeEdges:Bool=false
    @State private var textWidth:CGFloat=0
    @State private var animate=false
    var body:some View {
        GeometryReader { geo in
            let over=textWidth>geo.size.width+1
            HStack(spacing:28) {
                Text(text).font(font).fixedSize()
                    .background { GeometryReader { proxy in Color.clear.preference(key:MarqueeWidthKey.self,value:proxy.size.width) } }
                if over { Text(text).font(font).fixedSize() }
            }
            .offset(x:animate ? -(textWidth+28):0)
            .frame(width:geo.size.width,alignment:.leading)
            .clipped()
            .mask(
                LinearGradient(stops:(over && fadeEdges) ? [
                    .init(color:.clear,location:0),
                    .init(color:.black,location:0.06),
                    .init(color:.black,location:0.94),
                    .init(color:.clear,location:1)
                ] : [
                    .init(color:.black,location:0),
                    .init(color:.black,location:1)
                ],startPoint:.leading,endPoint:.trailing)
            )
            .animation(over ? .linear(duration:max(8,Double(textWidth)/45)).repeatForever(autoreverses:false):.default,value:animate)
            .onPreferenceChange(MarqueeWidthKey.self) { textWidth=$0 }
            .onAppear { animate=over }
            .onChange(of:over) { _,value in animate=value }
            .onChange(of:text) { _,_ in animate=false;DispatchQueue.main.async { animate=over } }
        }
        .frame(height:height)
    }
}

struct NextEpisodeCard:View {
    let title:String
    let cover:String
    let countdown:Int?
    var action:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Text("下一集").font(.system(size:11,weight:.semibold)).foregroundStyle(.white.opacity(0.65))
            if !cover.isEmpty {
                Thumbnail(source:cover).frame(width:228,height:128).clipShape(.rect(cornerRadius:10))
            }
            Text(title).font(.system(size:13,weight:.semibold)).foregroundStyle(.white).lineLimit(2)
            HStack(spacing:10) {
                if let countdown {
                    Text("\(countdown) 秒后自动播放").font(.system(size:11)).foregroundStyle(.white.opacity(0.7))
                        .contentTransition(.numericText()).animation(.snappy(duration:0.2),value:countdown)
                }
                Spacer()
                Button("立即播放") { action() }.buttonStyle(.glassProminent).controlSize(.small)
            }
        }
        .padding(12)
        .frame(width:252,alignment:.leading)
        .glassEffect(.regular.tint(.black.opacity(0.3)),in:.rect(cornerRadius:14))
        .environment(\.colorScheme,.dark)
    }
}

/// 简易 Dolby 双 D 标志（不使用官方图形资源，避免浅色玻璃下发虚）。
struct DolbyGlyph:View {
    var body:some View {
        HStack(spacing:1) {
            DolbyD().fill(.white)
            DolbyD().fill(.white).scaleEffect(x:-1,y:1)
        }
        .accessibilityLabel("杜比")
    }
}
private struct DolbyD:Shape {
    func path(in rect:CGRect)->Path {
        var path=Path()
        let radius=rect.height/2
        let straight=rect.width-radius
        path.move(to:CGPoint(x:rect.minX,y:rect.minY))
        path.addLine(to:CGPoint(x:rect.minX+straight,y:rect.minY))
        path.addArc(center:CGPoint(x:rect.minX+straight,y:rect.minY+radius),radius:radius,startAngle:.degrees(-90),endAngle:.degrees(90),clockwise:false)
        path.addLine(to:CGPoint(x:rect.minX,y:rect.maxY))
        path.closeSubpath()
        return path
    }
}
