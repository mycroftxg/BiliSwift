import SwiftUI
import AVFoundation
import AppKit
import HarborCore
import OSLog

@MainActor @Observable final class PlaybackController {
    private static let trackLog = Logger(subsystem: "app.biliswift.mac", category: "AudioVideoSwitch")
    @ObservationIgnored let player=AVPlayer()
    @ObservationIgnored private var gateway=MediaGateway()
    @ObservationIgnored private var monitor:Task<Void,Never>?
    private var generation=UUID()
    private var fallbackAttempted=false
    private var refreshAttempted=false
    private var lastPlayableVideo:MediaTrack?
    @ObservationIgnored private var endObserver:NSObjectProtocol?
    init() {
        setPreventsSleepDuringPlayback(true)
        endObserver=NotificationCenter.default.addObserver(forName:.AVPlayerItemDidPlayToEndTime,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let duration=self.player.currentItem?.duration.seconds ?? 0
                let current=self.player.currentTime().seconds
                guard duration>0,current>=duration-0.5 else { return }
                self.ended=true;self.playing=false;self.seconds=duration
                if self.manifest?.preview != true, self.nextEpisode != nil {
                    withAnimation(.snappy(duration:0.2)) { self.showNextPreview=false }
                    Task { await self.playNextEpisode() }
                }
            }
        }
        NowPlayingCenter.shared.attach(self)
    }
    func setPreventsSleepDuringPlayback(_ enabled: Bool) {
        player.preventsDisplaySleepDuringVideoPlayback = enabled
    }

    /// 从头播放。
    func replay() {
        ended=false
        player.seek(to:.zero)
        player.playImmediately(atRate:rate)
        playing=true
    }
    private var lastPlayableAudio:MediaTrack?
    @ObservationIgnored private var switchingTracks: UUID?
    @ObservationIgnored private var queuedVideo: MediaTrack?
    @ObservationIgnored private var queuedAudio: MediaTrack?
    private(set) var switchStatus: String?
    struct LiveMessage:Identifiable,Sendable,Equatable { public let id:Int;public let user:String;public let text:String;public let emotes:[String:String] }
    var liveMessages:[LiveMessage]=[]
    var liveChatStatus="正在连接直播间聊天…"
    var commentsAid=0
    var commentsOpen=false
    var showNextPreview=false
    var minimized=false
    var miniBarHidden=false
    var nextCountdown:Int?
    @ObservationIgnored private var autoNextTask:Task<Void,Never>?
    @ObservationIgnored private var libraryRef:LocalLibrary?
    var currentEpisodeIndex:Int? { episodes.firstIndex { $0.cid == cid } }
    var nextEpisode:Episode? {
        guard let index=currentEpisodeIndex,index+1<episodes.count else { return nil }
        return episodes[index+1]
    }
    private var liveRecovery: UUID?
    private var liveURLs:[URL]=[]
    private var liveURLIndex=0
    @ObservationIgnored private var liveChat:LiveChat?
    @ObservationIgnored private var liveTicker:Task<Void,Never>?
    @ObservationIgnored private var liveDanmaku:[Danmaku]=[]
    @ObservationIgnored private var pendingLiveMessages:[LiveMessage]=[]
    private var liveSequence=0
    var liveQualities:[LiveQuality]=[]
    private(set) var checkingLiveQualities = false
    @ObservationIgnored private var liveQualityTask: Task<Void, Never>?
    @ObservationIgnored private var liveSource: LiveStream?
    @ObservationIgnored private var liveCheckedAt: Date?
    var liveQuality:Int=0
    private var liveRoomID:Int?
    var episodes:[Episode]=[]
    private var episodesLoading=false
    var manifest:PlaybackManifest?
    var selectedVideo:MediaTrack?
    var selectedAudio:MediaTrack?
    var seconds:Double=0
    var duration:Double=0
    var rate:Float=1
    var volume:Double=0.8
    var playing=false
    var ended=false
    var loading=false
    var viewingIssue: ViewingIssue?
    var error:String?
    var notice:String?
    var sourceDetails=[String:String]()
    func sourceName(_ track:MediaTrack)->String {
        sourceDetails[track.id] ?? MediaMetadata(Data()).title(for:track)
    }
    private func recordFormats(_ video:MediaTrack,_ audio:MediaTrack?,ticket:UUID) async {
        for track in [video,audio].compactMap({$0}) where track.advanced {
            let metadata=await gateway.info(track)
            guard ticket==generation else {return}
            sourceDetails[track.id]=metadata.title(for:track)
        }
    }
    var outputStatus="尚未播放"
    var syncStatus="本机续播"
    var danmaku:[Danmaku]=[] { didSet { danmakuRevision &+= 1 } }
    private(set) var danmakuRevision = 0
    private(set) var danmakuStatus = ""
    @ObservationIgnored private var danmakuTask: Task<Void, Never>?
    private var subtitleEnds:[Double]=[]
    var subtitles:[SubtitleCue]=[] {
        didSet {
            var end=0.0
            subtitleEnds=subtitles.map { end=max(end,$0.to);return end }
        }
    }
    var subtitleChoices: [SubtitleTrack] = []
    var subtitleStatus = ""
    var subtitleLoginRequired = false
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    var subtitleID=""
    private var subtitlesDisabledForVideo = false
    var showDanmaku=true
    var danmakuOpacity=0.85
    var video:Video?
    var cid=0
    private var historyOwner=0
    private var library:LocalLibrary?
    var preferences:AppPreferences?
    var currentLibrary:LocalLibrary? { library }
    var hdrEligible:Bool { AVPlayer.eligibleForHDRPlayback }
    var videoChoices:[MediaTrack] {
        let items=manifest?.video ?? []
        return items.sorted { a,b in a.quality==b.quality ? a.codec < b.codec : a.quality > b.quality }
    }
    var audioChoices:[MediaTrack] { (manifest?.audio ?? []).sorted { $0.bandwidth > $1.bandwidth } }
    var subtitle: String { SubtitleCue.text(in: subtitles, at: seconds, prefixEnds:subtitleEnds) }
    private struct PreloadKey: Equatable {
        let bvid: String
        let cid: Int
        let episode: Int?
        let quality: String
        let codec: String
        let format: String
    }

    private struct PreparedPlayback {
        let manifest: PlaybackManifest
        let video: MediaTrack
        let audio: MediaTrack
        let url: URL
    }

    @ObservationIgnored private var preload: (key: PreloadKey, created: ContinuousClock.Instant, task: Task<PreparedPlayback, Error>)?

    private func preloadKey(_ video: Video, cid: Int) -> PreloadKey {
        let values = preferences?.values
        return PreloadKey(bvid: video.bvid, cid: cid, episode: video.episodeID,
                          quality: values?.quality ?? "balanced", codec: values?.codec ?? "auto",
                          format: values?.preferredFormat ?? "auto")
    }

    func cancelPreload() {
        preload?.task.cancel()
        preload = nil
        Task { await gateway.clearWarmRanges() }
    }

    func preloadVideo(_ video: Video, cid: Int, position: Double) {
        guard video.roomID == nil, cid > 0, !loading, !playing,
              preferences?.values.lowPowerMode != true,
              !(self.video?.bvid == video.bvid && self.cid == cid && manifest != nil) else { return }
        let key = preloadKey(video, cid: cid)
        if let preload, preload.key == key, preload.created.duration(to: .now) < .seconds(45) { return }
        preload?.task.cancel()
        preload = (key, .now, Task(priority: .utility) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.preparePlayback(video, cid: cid, warmAt: position)
        })
    }

    private func preparePlayback(_ video: Video, cid: Int, warmAt: Double? = nil) async throws -> PreparedPlayback {
        let data = try await BiliAPI.shared.playback(video.bvid, cid: cid, episodeID: video.episodeID)
        try Task.checkCancellation()
        guard !data.encrypted else { throw ViewingIssue.protectedMedia }
        guard let chosen = compatibleVideo(data.video) else {
            throw ViewingIssue.missingStream(data, badge:video.accessBadge)
        }
        guard let audio = compatibleAudio(data.audio) else { throw ViewingIssue.missingStream(data, badge:video.accessBadge) }
        let videos = candidates(for:chosen, in:data, includeOriginal:true)
        let sounds = [audio] + data.audio.filter { $0.id != audio.id && $0.codec.hasPrefix("mp4a") }
            .sorted { $0.bandwidth > $1.bandwidth }
        var videoIndex = 0, audioIndex = 0
        while videoIndex < videos.count && audioIndex < sounds.count {
            try Task.checkCancellation()
            let v = videos[videoIndex], a = sounds[audioIndex]
            do {
                let url = try await gateway.prepare(video:v,audio:a,warmAt:warmAt)
                return PreparedPlayback(manifest:data,video:v,audio:a,url:url)
            } catch MediaGateway.TrackFailure.audio { audioIndex += 1 }
            catch MediaGateway.TrackFailure.video { videoIndex += 1 }
        }
        throw BiliError.invalid("没有读到有效的音视频索引，请重新加载播放线路。")
    }

    func open(video:Video,cid:Int,library:LocalLibrary,episodes:[Episode]=[], requestID: UUID = UUID()) async {
        stop();minimized=false;miniBarHidden=false;self.episodes=episodes;self.video=video;self.cid=cid;self.library=library;historyOwner=library.owner;libraryRef=library;error=nil;notice=nil;outputStatus="正在准备";showNextPreview=false;nextCountdown=nil
        fallbackAttempted=false;refreshAttempted=false;generation=requestID;let ticket=generation
        NowPlayingCenter.shared.update(from:self,force:true)
        loading=true;ended=false
        if let values=preferences?.values {
            volume=values.volume;rate=Float(values.rate);showDanmaku=values.danmaku;danmakuOpacity=values.danmakuOpacity
        }
        do {
            if let roomID=video.roomID {
                cancelPreload()
                liveRoomID=roomID
                let stream=try await BiliAPI.shared.liveStream(roomID)
                guard ticket == generation else { return }
                liveURLs=stream.urls;liveURLIndex=0
                var preparedURL: URL?
                for (index, candidate) in stream.urls.enumerated() {
                    preparedURL = try? await gateway.prepareLive(candidate)
                    guard ticket == generation else { return }
                    if preparedURL != nil { liveURLIndex = index; break }
                }
                guard let url = preparedURL else { throw BiliError.invalid("直播线路暂不可用") }
                guard ticket==generation else {return}
                updateLiveOptions(stream)
                commentsOpen = true
                startLiveChat(roomID:roomID)
                player.volume = Float(volume)
                replaceLiveItem(url)
                notice="直播播放 · 暂不支持进度拖动";startMonitor(ticket:ticket);return
            }
            let cached = preload
            preload = nil
            let prepared: PreparedPlayback
            if let cached, cached.key == preloadKey(video, cid: cid),
               cached.created.duration(to: .now) < .seconds(45) {
                do { prepared = try await cached.task.value }
                catch {
                    guard ticket == generation else { return }
                    try Task.checkCancellation()
                    prepared = try await preparePlayback(video, cid: cid)
                }
            } else {
                cached?.task.cancel()
                prepared = try await preparePlayback(video, cid: cid)
            }
            guard ticket == generation, !Task.isCancelled else { return }
            manifest = prepared.manifest
            duration = prepared.manifest.duration
            let resume = (preferences?.values.resume ?? true) ? library.progress(video.bvid, cid: cid) : 0
            try await configure(video: prepared.video, audio: prepared.audio, position: resume,
                                ticket: ticket, preparedURL: prepared.url)
            guard ticket==generation else { return }
            startMonitor(ticket:ticket)
            reloadDanmaku()
            reloadSubtitles(restorePosition: resume == 0 && (preferences?.values.resume ?? true))
            commentsAid = video.aid
        } catch is CancellationError {
            if ticket==generation { loading=false }
        } catch { if ticket==generation { self.viewingIssue=ViewingIssue.resolve(error);self.error=viewingIssue?.title ?? error.localizedDescription;loading=false;outputStatus="未能播放" } }
    }
    var qualityOptions:[MediaTrack] {
        let playable = (manifest?.video ?? []).filter {
            $0.quality > 0 && codecRank($0.codec) < 3 &&
            (hdrEligible || ![125,126].contains($0.quality) || $0.id == selectedVideo?.id)
        }
        let grouped=Dictionary(grouping:playable,by:\.quality)
        return grouped.keys.sorted(by:>).compactMap { quality in
            if let selectedVideo,selectedVideo.quality==quality { return selectedVideo }
            return grouped[quality]?.sorted { codecRank($0.codec)<codecRank($1.codec) }.first
        }
    }
    private func codecRank(_ codec:String,forceCompatible:Bool=false)->Int {
        let preference=forceCompatible ? "auto":preferences?.values.codec ?? "auto"
        if preference=="hevc",codec.hasPrefix("hvc1") || codec.hasPrefix("hev1") { return -1 }
        if preference != "auto",codec.hasPrefix(preference) { return -1 }
        if codec.hasPrefix("avc1") { return 0 }
        if codec.hasPrefix("dvh1") || codec.hasPrefix("dvhe") { return 1 }
        if codec.hasPrefix("hvc1") || codec.hasPrefix("hev1") { return 1 }
        if codec.hasPrefix("av01") { return 2 };return 3
    }
    /// 用户选择的默认高级格式（仅当片源确实提供时生效）。
    private func preferredAdvanced(_ tracks:[MediaTrack])->MediaTrack? {
        let mode=preferences?.values.preferredFormat ?? "auto"
        guard mode != "auto" else { return nil }
        let wanted:Int
        switch mode {
        case "dolbyVision": wanted=126
        case "hdr": wanted=125
        case "uhd": wanted=120
        default: return nil
        }
        let candidates=tracks.filter { $0.quality==wanted && codecRank($0.codec)<3 }
        return candidates.sorted { codecRank($0.codec)<codecRank($1.codec) }.first
    }
    private func compatibleVideo(_ tracks:[MediaTrack],forceCompatible:Bool=false)->MediaTrack? {
        if !forceCompatible,let advanced=preferredAdvanced(tracks) {
            if (advanced.quality==125 || advanced.quality==126),!hdrEligible {
                notice="当前系统未报告可用的 HDR 输出链路，仍按 \(advanced.label) 播放，画面将按 SDR 呈现。"
            }
            return advanced
        }
        let choice=forceCompatible ? "balanced":preferences?.values.quality ?? "balanced"
        let limit=choice=="data" ? 32:choice=="highest" ? 127:80
        let safe=tracks.filter { !$0.advanced && $0.quality<=limit && codecRank($0.codec,forceCompatible:forceCompatible)<3 }
        return safe.sorted { a,b in a.quality==b.quality ? codecRank(a.codec,forceCompatible:forceCompatible)<codecRank(b.codec,forceCompatible:forceCompatible) : a.quality>b.quality }.first
    }
    private func compatibleAudio(_ tracks:[MediaTrack])->MediaTrack? {
        tracks.filter { !$0.advanced && $0.codec.hasPrefix("mp4a") }.max { $0.bandwidth < $1.bandwidth }
    }
    private func configure(video:MediaTrack,audio:MediaTrack?,position:Double,ticket:UUID,preparedURL:URL?=nil) async throws {
        loading=true
        let url: URL
        if let preparedURL { url = preparedURL }
        else { url = try await gateway.prepare(video: video, audio: audio) }
        guard generation==ticket,!Task.isCancelled else { return }
        await gateway.retainCurrent(url)
        guard generation == ticket else { return }
        await recordFormats(video,audio,ticket:ticket)
        guard generation==ticket else {return}
        let item=AVPlayerItem(url:url)
        player.replaceCurrentItem(with:item);selectedVideo=video;selectedAudio=audio;ended=false
        player.volume=Float(volume)
        if position>0,position<duration-3 { await player.seek(to:CMTime(seconds:position,preferredTimescale:600)) }
        guard generation==ticket else { return }
        player.playImmediately(atRate:rate);playing=true
        outputStatus="等待系统解码"
    }
    /// 直播弹幕使用播放时间，聊天和画面弹幕都按批次刷新。
    private func startLiveChat(roomID:Int) {
        LiveLog.write("startLiveChat room=\(roomID)")
        stopLiveChat()
        liveDanmaku=[];liveSequence=0
        liveMessages=[]
        liveChatStatus="正在连接直播间聊天…"
        let chat=LiveChat(onStatus:{ [weak self] in self?.liveChatStatus=$0 }) { [weak self] user,text,color,emotes in
            guard let self else { return }
            self.liveDanmaku.append(Danmaku(id:self.liveSequence,time:self.seconds,text:text,mode:1,color:color))
            self.pendingLiveMessages.append(LiveMessage(id:self.liveSequence,user:user,text:text,emotes:emotes))
            self.liveSequence &+= 1
            if self.liveDanmaku.count>240 { self.liveDanmaku.removeFirst(self.liveDanmaku.count-240) }
            if self.pendingLiveMessages.count > 300 { self.pendingLiveMessages.removeFirst() }
        }
        liveChat=chat
        chat.connect(roomID: roomID)
        liveTicker=Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self,self.liveChat != nil else { return }
                if !self.pendingLiveMessages.isEmpty {
                    self.liveMessages = Array((self.liveMessages + self.pendingLiveMessages).suffix(300))
                    self.pendingLiveMessages.removeAll(keepingCapacity: true)
                }
                if self.danmaku.last?.id != self.liveDanmaku.last?.id { self.danmaku = self.liveDanmaku }
            }
        }
    }
    private func stopLiveChat() {
        liveChat?.disconnect();liveChat=nil
        liveTicker?.cancel();liveTicker=nil
        liveDanmaku=[];liveMessages=[];pendingLiveMessages=[]
    }
    private func updateLiveOptions(_ stream: LiveStream) {
        liveQualityTask?.cancel()
        liveSource = stream
        liveQuality = stream.current
        liveQualities = stream.qualities.filter { $0.id == stream.current }
        liveCheckedAt = nil
        checkingLiveQualities = false
        checkLiveOptions()
    }

    func checkLiveOptions() {
        guard let room = liveRoomID, let stream = liveSource, !checkingLiveQualities,
              liveCheckedAt.map({ Date().timeIntervalSince($0) > 45 }) ?? true else { return }
        let ticket = generation
        let refresh=liveCheckedAt != nil
        checkingLiveQualities = true
        liveQualityTask = Task { [weak self] in
            let current=refresh ? try? await BiliAPI.shared.liveStream(room,qn:stream.current):stream
            guard !Task.isCancelled else {return}
            let confirmed = await BiliAPI.shared.confirmedLiveQualities(roomID:room, stream:current ?? stream)
            guard let self, !Task.isCancelled, self.generation == ticket else { return }
            self.liveQualities = confirmed
            self.liveCheckedAt = Date()
            self.checkingLiveQualities = false
        }
    }

    /// 直播源失效时换下一个 CDN/编码候选，全部失败再重新取流。
    func retryLive() async {
        guard let roomID = liveRoomID, liveRecovery == nil else { return }
        let ticket = generation
        liveRecovery = ticket
        defer { if liveRecovery == ticket { liveRecovery = nil } }
        while liveURLIndex+1<liveURLs.count {
            liveURLIndex+=1
            let fallback = try? await gateway.prepareLive(liveURLs[liveURLIndex])
            guard ticket == generation else { return }
            if let url = fallback {
                replaceLiveItem(url)
                notice="直播已切换备用线路";return
            }
        }
        if let stream=try? await BiliAPI.shared.liveStream(roomID, qn:liveQuality > 0 ? liveQuality : nil) {
            guard ticket == generation else { return }
            liveURLs = stream.urls
            for (index, source) in liveURLs.enumerated() {
                let prepared = try? await gateway.prepareLive(source)
                guard ticket == generation else { return }
                if let prepared {
                    liveURLIndex = index
                    updateLiveOptions(stream)
                    replaceLiveItem(prepared)
                    notice = "直播已重新连接"
                    return
                }
            }
        }
        guard ticket == generation else { return }
        notice="直播连接失败，请稍后点重试"
    }
    /// 直播画质切换：重新取流并替换播放项，失败时保留当前直播。
    func chooseLiveQuality(_ qn:Int) async {
        guard let roomID=liveRoomID, liveRecovery == nil, qn != liveQuality, liveQualities.contains(where: { $0.id == qn }) else { return }
        let ticket = generation
        liveRecovery = ticket
        defer { if liveRecovery == ticket { liveRecovery = nil } }
        let keepLabel=liveQualities.first { $0.id==liveQuality }?.label ?? "当前画质"
        do {
            let stream=try await BiliAPI.shared.liveStream(roomID,qn:qn)
            guard ticket == generation else { return }
            liveQualityTask?.cancel()
            checkingLiveQualities = false
            guard stream.current == qn else {
                liveQualities.removeAll { $0.id == qn }
                notice = "该档位目前不可用，继续以 \(keepLabel) 播放"
                return
            }
            for (index, source) in stream.urls.enumerated() {
                let prepared = try? await gateway.prepareLive(source)
                guard ticket == generation else { return }
                if let prepared {
                    let item=AVPlayerItem(url:prepared)
                    let probe=AVPlayer(playerItem:item)
                    probe.isMuted=true
                    probe.play()
                    let deadline=ContinuousClock.now.advanced(by:.seconds(8))
                    while ticket==generation,!Task.isCancelled,item.status != .failed,ContinuousClock.now<deadline {
                        if item.status == .readyToPlay,item.presentationSize.width>0,probe.timeControlStatus == .playing {break}
                        try await Task.sleep(for:.milliseconds(80))
                    }
                    let ready=item.status == .readyToPlay && item.presentationSize.width>0 && probe.timeControlStatus == .playing
                    probe.pause()
                    probe.replaceCurrentItem(with:nil)
                    guard ticket==generation,!Task.isCancelled else {return}
                    guard ready else {continue}
                    // AVPlayerItem cannot move between players, even after detaching.
                    let previous=player.currentItem
                    let wasPaused=player.timeControlStatus == .paused
                    let next=AVPlayerItem(asset:item.asset)
                    player.replaceCurrentItem(with:next)
                    if !wasPaused {player.playImmediately(atRate:1)}
                    do {
                        try await waitForItem(next,ticket:ticket,timeout:10) {
                            next.status == .readyToPlay && (wasPaused || (next.presentationSize.width>0 && self.player.timeControlStatus == .playing))
                        }
                    } catch {
                        guard ticket==generation,player.currentItem === next else {return}
                        player.replaceCurrentItem(with:previous)
                        if !wasPaused {player.playImmediately(atRate:1)}
                        if Task.isCancelled {return}
                        continue
                    }
                    liveURLs = stream.urls
                    liveURLIndex = index
                    liveSource = stream
                    liveQuality = stream.current
                    seconds=0;liveDanmaku=[];danmaku=[]
                    playing = !wasPaused
                    let target = stream.qualities.first { $0.id == qn }?.label ?? "直播画质"
                    notice = "已更改为 \(target)"
                    return
                }
            }
            throw BiliError.invalid("所选画质暂无可用直播线路")
        } catch {
            guard ticket == generation else { return }
            notice="更改失败，目前仍以 \(keepLabel) 播放" }
    }
    private func replaceLiveItem(_ url: URL) {
        seconds = 0
        rate = 1
        liveDanmaku = []
        danmaku = []
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.playImmediately(atRate: 1)
        playing = true
    }
    private func shortLabel(_ label:String)->String {
        if let range=label.range(of:" 高码率") { return String(label[..<range.lowerBound])+"+" }
        if let range=label.range(of:" 60帧") { return String(label[..<range.lowerBound])+"60" }
        if let range=label.range(of:" ") { return String(label[..<range.lowerBound]) }
        return label
    }
    // Keep the chosen tier even when its preferred codec is unavailable.
    func candidates(for target: MediaTrack, in manifest: PlaybackManifest, includeOriginal: Bool) -> [MediaTrack] {
        var seen = Set<String>()
        let alternatives = manifest.video.filter { $0.quality == target.quality && codecRank($0.codec) < 3 }
            .sorted { lhs, rhs in
                if (lhs.id == target.id) != (rhs.id == target.id) { return lhs.id == target.id }
                return codecRank(lhs.codec) < codecRank(rhs.codec)
            }
        return ((includeOriginal ? [target] : []) + alternatives).filter { seen.insert($0.id).inserted }
    }

    func choose(video requestedVideo: MediaTrack? = nil, audio requestedAudio: MediaTrack? = nil) async {
        guard video?.roomID == nil, player.currentItem != nil else { return }
        if let requestedVideo { queuedVideo = requestedVideo }
        if let requestedAudio { queuedAudio = requestedAudio }
        guard switchingTracks == nil else { return }
        let ticket = generation
        switchingTracks = ticket
        defer { if switchingTracks == ticket { switchingTracks = nil; switchStatus = nil } }
        while generation == ticket, queuedVideo != nil || queuedAudio != nil {
            let changeVideo = queuedVideo, changeAudio = queuedAudio
            queuedVideo = nil; queuedAudio = nil
            guard let target = changeVideo ?? selectedVideo, let audio = changeAudio ?? selectedAudio else { return }
            if target.id == selectedVideo?.id && audio.id == selectedAudio?.id { continue }
            let label = [changeVideo.map { shortLabel($0.label) }, changeAudio?.label].compactMap { $0 }.joined(separator:" · ")
            switchStatus = "正在切换到 " + label
            let ok = await switchPair(target, audio, ticket:ticket, recovery:false)
            guard generation == ticket else { return }
            if ok {
                refreshAttempted = false; fallbackAttempted = false
                notice = "已切换到 " + [changeVideo.map { sourceName($0) },changeAudio.map { sourceName($0) }].compactMap{$0}.joined(separator:" · ")
            } else if !Task.isCancelled && queuedVideo == nil && queuedAudio == nil {
                notice = "暂时无法切换到\(label)，已保留原画质和音轨。"
            }
        }
    }

    private func switchPair(_ target: MediaTrack, _ audio: MediaTrack, ticket: UUID, recovery: Bool) async -> Bool {
        guard let source = video, let original = player.currentItem, let initial = manifest else { return false }
        let sourceCID = cid
        for refresh in recovery ? [true] : [false, true] {
            guard generation == ticket, !Task.isCancelled else { return false }
            let data: PlaybackManifest
            let sound: MediaTrack
            if refresh {
                switchStatus = "正在刷新播放线路…"
                guard let fresh = try? await BiliAPI.shared.playback(source.bvid, cid:sourceCID,
                    quality:target.quality, episodeID:source.episodeID),
                    generation == ticket, !fresh.encrypted, !fresh.preview || initial.preview,
                    let match = fresh.audio.first(where: { $0.quality == audio.quality && $0.hlsCodec == audio.hlsCodec })
                else { return false }
                data = fresh; sound = match
            } else {
                data = initial; sound = audio
            }
            let choices = candidates(for:target, in:data, includeOriginal:!refresh)
            for (index, candidate) in choices.enumerated() {
                guard generation == ticket, !Task.isCancelled, player.currentItem === original else { return false }
                if index > 0 { switchStatus = "正在尝试同画质的其他编码…" }
                var stage = "probe"
                var position = CMTime.invalid
                var resume = false
                do {
                    let url = try await gateway.prepare(video:candidate, audio:sound, validateAt:seconds)
                    guard generation == ticket, player.currentItem === original, !Task.isCancelled else { return false }
                    if !recovery, let newer = queuedAudio, newer.id != audio.id {
                        if queuedVideo == nil && selectedVideo?.id != target.id { queuedVideo = target }
                        return false
                    }
                    if !recovery, let newer = queuedVideo, newer.quality != target.quality {
                        if queuedAudio == nil && selectedAudio?.id != audio.id { queuedAudio = audio }
                        return false
                    }
                    let now = player.currentTime()
                    position = now.isNumeric && !recovery ? now : CMTime(seconds:seconds,preferredTimescale:600)
                    resume = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate || (recovery && !ended)
                    stage = "readiness"
                    let item = AVPlayerItem(url:url)
                    player.pause()
                    player.replaceCurrentItem(with:item)
                    loading = true
                    try await waitForItem(item, ticket:ticket, timeout:sound.advanced ? 12 : 8) { item.status == .readyToPlay }
                    stage = "seek"
                    if position.seconds > 0 {
                        let tolerance = CMTime(seconds:0.08,preferredTimescale:600)
                        let timeout = Task { @MainActor in
                            try await Task.sleep(for:.seconds(8))
                            item.cancelPendingSeeks()
                        }
                        defer { timeout.cancel() }
                        let completed = await item.seek(to:position,toleranceBefore:tolerance,toleranceAfter:tolerance)
                        guard completed else { throw BiliError.invalid("无法恢复播放进度") }
                    }
                    guard generation == ticket, player.currentItem === item else { return false }
                    stage = "output"
                    let start = item.currentTime().seconds
                    guard start.isFinite, abs(start - position.seconds) < 1.5 else {
                        throw BiliError.invalid("新片源的播放进度不匹配")
                    }
                    if resume { player.playImmediately(atRate:rate) }
                    try await waitForItem(item,ticket:ticket,timeout:8) {
                        let types = item.tracks.compactMap { $0.assetTrack?.mediaType }
                        let advanced = item.currentTime().seconds > start + 0.12
                        return types.contains(.video) && types.contains(.audio)
                            && (!resume || advanced || item.duration.seconds - start < 0.25)
                    }
                    await recordFormats(candidate,sound,ticket:ticket)
                    guard generation==ticket,player.currentItem === item else {return false}
                    manifest = data
                    selectedVideo = candidate; selectedAudio = sound
                    ended = false; loading = false; playing = player.timeControlStatus == .playing
                    await gateway.retainCurrent(url)
                    return true
                } catch {
                    guard generation == ticket else { return false }
                    // All codecs in this pass share the same audio URLs.
                    if case MediaGateway.TrackFailure.audio = error {
                        Self.trackLog.error("Audio probe failed quality=\(sound.quality); refreshing the track pair")
                        break
                    }
                    let failure = error as NSError
                    Self.trackLog.error("Switch failed stage=\(stage, privacy: .public) video=\(candidate.quality) audio=\(sound.quality) codec=\(candidate.codec, privacy: .public) domain=\(failure.domain, privacy: .public) code=\(failure.code)")
                    if player.currentItem !== original {
                        player.replaceCurrentItem(with:original)
                        if position.isNumeric && original.status != .failed { await player.seek(to:position) }
                        guard generation == ticket, player.currentItem === original else { return false }
                        if resume && original.status != .failed { player.playImmediately(atRate:rate) }
                        playing = player.rate > 0; loading = false
                    }
                }
            }
        }
        return false
    }

    private func waitForItem(_ item: AVPlayerItem, ticket: UUID, timeout: Int, ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(timeout))
        while generation == ticket, player.currentItem === item {
            try Task.checkCancellation()
            if item.status == .failed { throw item.error ?? BiliError.invalid("无法解码所选线路") }
            if ready() { return }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for:.milliseconds(60))
        }
        throw CancellationError()
    }
    private func startMonitor(ticket:UUID) {
        monitor?.cancel()
        monitor=Task { [weak self] in
            var ticks=0,unreadyTicks=0,stallTicks=0
            var healthyTicks = 0
            var monitored: AVPlayerItem?
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(300)) } catch { return }
                guard let self,self.generation==ticket,let item=self.player.currentItem else { return }
                if self.switchingTracks != nil {
                    let now=item.currentTime().seconds
                    if item.status == .readyToPlay,self.player.rate>0,now.isFinite,now>0 {self.seconds=now}
                    unreadyTicks=0;stallTicks=0;healthyTicks=0;continue
                }
                if monitored !== item {
                    monitored = item
                    healthyTicks=0; unreadyTicks=0; stallTicks=0
                }
                let time=self.player.currentTime().seconds
                if item.status != .failed, time.isFinite, self.seconds != max(0, time) { self.seconds = max(0, time) }
                let length=item.duration.seconds;if length.isFinite, length > 0, self.duration != length { self.duration = length }
                if self.manifest?.preview != true,self.nextEpisode != nil,length.isFinite,length>0 {
                    let remaining=length-self.seconds
                    if remaining<=20,!self.showNextPreview { withAnimation(.snappy(duration:0.25)) { self.showNextPreview=true } }
                    else if remaining>20,self.showNextPreview,!self.ended { withAnimation(.snappy(duration:0.2)) { self.showNextPreview=false } }
                    // 最后 5 秒显示倒计时，数字与剩余秒数对齐，归零即接下一集。
                    self.nextCountdown = (remaining>0.2 && remaining<=5) ? max(1,Int(ceil(remaining))) : nil
                }
                let isPlaying = self.player.timeControlStatus == .playing
                if self.playing != isPlaying { self.playing = isPlaying }
                NowPlayingCenter.shared.update(from:self)
                self.loading=self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate || item.status == .unknown
                if item.status == .readyToPlay {
                    unreadyTicks=0
                    healthyTicks = isPlaying && time.isFinite && time > 0 ? healthyTicks + 1 : 0
                    if healthyTicks == 5 {
                        self.lastPlayableVideo=self.selectedVideo; self.lastPlayableAudio=self.selectedAudio
                    }
                    if healthyTicks == 100 {
                        self.refreshAttempted=false; self.fallbackAttempted=false
                    }
                    let advanced=self.selectedVideo?.advanced == true || self.selectedAudio?.advanced == true
                    self.outputStatus=advanced ? "系统已就绪 · 高级输出待设备验证" : "系统已就绪 · 兼容播放"
                } else { unreadyTicks += 1 }
                if self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate { stallTicks += 1 } else { stallTicks=0 }
                let startupLimit = self.liveRoomID == nil ? 40 : 100
                let stallLimit = self.liveRoomID == nil ? 40 : 120
                if item.status == .failed || unreadyTicks >= startupLimit || stallTicks >= stallLimit {
                    await self.recover(item.error ?? BiliError.invalid("媒体加载超时"),ticket:ticket)
                    unreadyTicks=0;stallTicks=0
                    if self.error != nil { return }
                }
                ticks += 1
                if ticks % 20 == 0 { self.persist() }
                if ticks % 100 == 0,(self.preferences?.values.syncHistory ?? true),let video=self.video,video.roomID==nil,self.seconds>0 {
                    let cid=self.cid,time=Int(self.seconds)
                    Task {
                        guard !(await BiliAPI.shared.csrf()).isEmpty else { self.syncStatus=self.preferences?.values.saveHistory == false ? "未登录 · 本地保存已关闭":"未登录 · 本机续播";return }
                        do {
                            try await BiliAPI.shared.heartbeat(bvid:video.bvid,cid:cid,seconds:time)
                            if self.generation==ticket { self.syncStatus="云端进度已同步" }
                        } catch {
                            if self.generation==ticket { self.syncStatus=self.preferences?.values.saveHistory == false ? "云端同步失败 · 本地保存已关闭":"云端同步暂不可用" }
                        }
                    }
                }
            }
        }
    }
    private func recover(_ failure:Error,ticket:UUID) async {
        guard ticket==generation else { return }
        if liveRoomID != nil { await retryLive();return }
        guard switchingTracks == nil else { return }
        switchingTracks = ticket
        defer {
            if switchingTracks == ticket {
                switchingTracks = nil; switchStatus = nil
                if queuedVideo != nil || queuedAudio != nil {
                    Task { if ticket == self.generation { await self.choose() } }
                }
            }
        }
        if !refreshAttempted, let selectedVideo, let selectedAudio {
            refreshAttempted = true
            if await switchPair(selectedVideo, selectedAudio, ticket:ticket, recovery:true) {
                if ticket == generation { notice = "已重新连接，画质和音轨保持不变。" }
                return
            }
            guard generation == ticket, !Task.isCancelled else { return }
        }
        if let remembered=lastPlayableVideo, remembered.id != selectedVideo?.id || lastPlayableAudio?.id != selectedAudio?.id {
            lastPlayableVideo=nil
            do { try await configure(video:remembered,audio:lastPlayableAudio,position:seconds,ticket:ticket);notice="已回到上一组可播放的片源。";return }
            catch { guard generation == ticket else { return } }
        }
        if !fallbackAttempted,let manifest,let compatible=compatibleVideo(manifest.video,forceCompatible:true) {
            fallbackAttempted=true
            notice="所选片源未能播放，正在回退到兼容画质和音轨。"
            do { try await configure(video:compatible,audio:compatibleAudio(manifest.audio),position:seconds,ticket:ticket);return }
            catch { guard generation == ticket else { return } }
        }
        guard generation == ticket else { return }
        player.pause();loading=false;playing=false;outputStatus="播放失败";error="播放失败：\(failure.localizedDescription)"
    }
    func toggle() { if player.rate>0 { player.pause() } else { player.playImmediately(atRate:rate) };NowPlayingCenter.shared.update(from:self,force:true) }
    func resumeFromRemote() { player.playImmediately(atRate:rate);playing=true;NowPlayingCenter.shared.update(from:self,force:true) }
    /// 离开播放界面时立即停声，避免窗口已切走但视频还在后台解码发热。
    func pause() {
        guard player.rate>0 || playing else { return }
        player.pause();playing=false;NowPlayingCenter.shared.update(from:self,force:true)
    }
    func seek(_ value:Double) {
        guard video?.roomID==nil,value.isFinite else { return }
        seconds=max(0,min(value,duration))
        if showNextPreview { withAnimation(.snappy(duration:0.2)) { showNextPreview=false } }
        player.seek(to:CMTime(seconds:seconds,preferredTimescale:600))
        NowPlayingCenter.shared.update(from:self,force:true)
    }
    func setRate(_ value:Float) { rate=value;if player.rate>0 { player.rate=value } }
    func setVolume(_ value:Double) { volume=value;player.volume=Float(value) }
    func persist() { if video?.roomID != nil {return};if preferences?.values.saveHistory == false { return };if let video,cid>0,seconds>0,historyOwner==library?.owner,player.currentItem?.status == .readyToPlay { library?.save(video:video,cid:cid,seconds:seconds) } }
    func beginAutoNext() {
        guard manifest?.preview != true, nextEpisode != nil else { return }
        Task { await playNextEpisode() }
    }
    func cancelAutoNext() {
        autoNextTask?.cancel();autoNextTask=nil;nextCountdown=nil
    }
    func playEpisode(_ episode:Episode) async {
        guard let video,let library=libraryRef else { return }
        await open(video:episode.video ?? video,cid:episode.cid,library:library,episodes:episodes)
    }
    func playPreviousEpisode() async {
        guard let video else { return }
        guard let index=currentEpisodeIndex,index>0,let library=libraryRef else { seek(0);return }
        let episode=episodes[index-1]
        await open(video:episode.video ?? video,cid:episode.cid,library:library,episodes:episodes)
    }
    func playNextEpisode() async {
        guard let next=nextEpisode,let library=libraryRef else { return }
        cancelAutoNext();withAnimation(.snappy(duration:0.25)) { showNextPreview=false };ended=false
        let target=next.video ?? video
        guard let target else { return }
        await open(video:target,cid:next.cid,library:library,episodes:episodes)
    }
    func reloadForAccount() {
        guard let video, let library = currentLibrary else { return }
        let ticket = generation, position = seconds, paused = player.rate == 0 && !loading && error == nil
        let wasMinimized = minimized
        cancelPreload()
        Task {
            guard self.generation == ticket else { return }
            let requestID = UUID()
            await self.open(video: video, cid: self.cid, library: library, episodes: self.episodes, requestID: requestID)
            guard self.generation == requestID, self.error == nil else { return }
            self.minimized = wasMinimized
            if video.roomID == nil, position > 0 { self.seek(position) }
            if paused { self.pause() }
        }
    }
    func stop() {
        switchStatus=nil;queuedVideo=nil;queuedAudio=nil
        liveQualityTask?.cancel(); liveQualityTask=nil; liveSource=nil; liveCheckedAt=nil; checkingLiveQualities=false
        viewingIssue=nil; subtitleLoginRequired=false; error=nil
        persist();generation=UUID();switchingTracks=nil;lastPlayableVideo=nil;lastPlayableAudio=nil;monitor?.cancel();monitor=nil;player.pause();player.replaceCurrentItem(with:nil)
        sourceDetails.removeAll();syncStatus=preferences?.values.saveHistory == false ? "本地保存已关闭":"本机续播"
        seconds=0;duration=0;playing=false;loading=false;ended=false;manifest=nil;selectedVideo=nil;selectedAudio=nil
        video=nil;cid=0
        cancelAutoNext();showNextPreview=false;minimized=false;miniBarHidden=false;liveQualities=[];liveQuality=0;liveRoomID=nil;liveRecovery=nil;liveURLs=[];liveURLIndex=0;stopLiveChat()
        danmakuTask?.cancel(); danmakuTask=nil; danmakuStatus=""
        metadataTask?.cancel(); subtitleTask?.cancel(); subtitleStatus = ""; subtitlesDisabledForVideo = false
        danmaku=[];subtitles=[];subtitleChoices=[];subtitleID="";episodes=[];episodesLoading=false;commentsAid=0;commentsOpen=false
        NowPlayingCenter.shared.clear()
    }
    func shutdown() async { cancelPreload();stop();await gateway.stop() }
    func reloadDanmaku() {
        guard video?.roomID == nil, cid > 0 else { return }
        danmakuTask?.cancel()
        danmakuStatus = "正在加载弹幕…"
        danmakuTask = Task { [weak self, cid, ticket = generation] in
            do {
                let items = try await DanmakuLoader.load(cid: cid)
                guard let self, self.generation == ticket, !Task.isCancelled else { return }
                self.danmaku = items
                self.danmakuStatus = items.isEmpty ? "暂无可显示的弹幕" : "已加载 \(items.count) 条弹幕"
            } catch {
                guard let self, self.generation == ticket, !Task.isCancelled else { return }
                self.danmakuStatus = self.danmaku.isEmpty ? "弹幕加载失败" : "刷新失败，保留已有弹幕"
            }
        }
    }

    func reloadSubtitles(restorePosition: Bool = false) {
        guard let video, video.roomID == nil else { return }
        metadataTask?.cancel()
        subtitleTask?.cancel()
        subtitleLoginRequired = false
        subtitleStatus = "正在获取字幕列表…"
        metadataTask = Task { [weak self, ticket = generation, cid] in
            do {
                let info = try await BiliAPI.shared.subtitleInfo(bvid: video.bvid, cid: cid)
                guard let self, ticket == self.generation, !Task.isCancelled else { return }
                if restorePosition, info["last_play_cid"].int == cid, self.seconds < 3 {
                    let position = info["last_play_time"].double / 1000
                    if position > 3 { self.seek(position) }
                }
                let tracks = SubtitleTrack.list(info)
                self.subtitleChoices = tracks
                if tracks.isEmpty {
                    self.subtitleLoginRequired = info["need_login_subtitle"].bool || info["subtitle"]["need_login_subtitle"].bool
                    self.subtitleStatus = self.subtitleLoginRequired ? "请登录哔哩哔哩后刷新字幕。" : "此视频暂无可用字幕。"
                    return
                }
                self.subtitleStatus = ""
                if let current = tracks.first(where: { $0.id == self.subtitleID }) {
                    self.chooseSubtitle(current)
                } else if !self.subtitlesDisabledForVideo, self.preferences?.values.autoSubtitles == true {
                    self.chooseSubtitle(tracks.first)
                }
            } catch {
                guard let self, ticket == self.generation, !Task.isCancelled else { return }
                self.subtitleLoginRequired = ViewingIssue.resolve(error) == .login
                self.subtitleStatus = self.subtitleLoginRequired ? "请先登录后查看字幕。" : "字幕列表加载失败，请刷新。"
            }
        }
    }

    func ensureEpisodes() async throws {
        if !episodes.isEmpty {return}
        guard let video,video.roomID==nil else {return}
        let ticket=generation
        if video.isSeason,let seasonID=video.seasonID {
            let data=try await BiliAPI.shared.season(seasonID)
            guard ticket==generation else {throw CancellationError()}
            episodes=data["episodes"].array.enumerated().map {index,item in
                Episode(video:Video.episode(item,seasonID:seasonID,seasonTitle:data["title"].string),cid:item["cid"].int,title:item["show_title"].string.isEmpty ? item["title"].string+" "+item["long_title"].string:item["show_title"].string,page:index+1)
            }
        } else {
            let data=try await BiliAPI.shared.detail(video.bvid)
            guard ticket==generation else {throw CancellationError()};episodes=data["pages"].array.map(Episode.init)
        }
    }
    func chooseSubtitle(_ track: SubtitleTrack?) {
        subtitleTask?.cancel()
        subtitlesDisabledForVideo = track == nil
        subtitleID = track?.id ?? ""
        subtitles = []
        guard let track else { subtitleStatus = ""; return }
        subtitleStatus = "正在加载 " + track.title
        subtitleTask = Task { [weak self, ticket = generation] in
            do {
                let cues = try await track.load()
                guard let self, ticket == self.generation, !Task.isCancelled else { return }
                self.subtitles = cues
                self.subtitleStatus = ""
            } catch {
                guard let self, ticket == self.generation, !Task.isCancelled else { return }
                self.subtitleStatus = "字幕加载失败，请刷新或切换语言。"
                self.subtitleID = ""
            }
        }
    }
}
// The sole AppKit view is a rendering surface. It contains no controls or event handlers.
struct VideoSurface:NSViewRepresentable {
    let player:AVPlayer
    var onWindow:(NSWindow?)->Void = { _ in }
    final class Surface:NSView {
        var onWindow:(NSWindow?)->Void = { _ in }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow();onWindow(window);syncLayer() }
        let videoLayer=AVPlayerLayer()
        override init(frame:NSRect) {
            super.init(frame:frame)
            wantsLayer=true
            videoLayer.videoGravity = .resizeAspect
            videoLayer.backgroundColor=NSColor.black.cgColor
        }
        required init?(coder:NSCoder) { nil }
        override func makeBackingLayer()->CALayer {
            let backing=CALayer()
            backing.backgroundColor=NSColor.black.cgColor
            backing.addSublayer(videoLayer)
            return backing
        }
        override func layout() { super.layout();syncLayer() }
        override func setFrameSize(_ newSize:NSSize) { super.setFrameSize(newSize);syncLayer() }
        override func setBoundsSize(_ newSize:NSSize) { super.setBoundsSize(newSize);syncLayer() }
        private func syncLayer() {
            guard let backing=layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.frame=backing.bounds
            CATransaction.commit()
        }
    }
    func makeNSView(context:Context)->Surface { let view=Surface(frame:.zero);view.onWindow=onWindow;view.videoLayer.player=player;return view }
    func updateNSView(_ view:Surface,context:Context) { view.videoLayer.player=player;view.onWindow=onWindow;if view.window != nil { onWindow(view.window) } }
    static func dismantleNSView(_ view:Surface,coordinator:()) { view.videoLayer.player=nil }
}
