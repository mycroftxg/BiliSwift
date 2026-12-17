import Foundation
import SwiftUI
import HarborCore

struct WatchRecord:Codable,Identifiable {
    var id:String { "\(video.bvid)|\(cid)" }
    var video:Video, cid:Int, seconds:Double, updated:Date
}
@MainActor @Observable final class LocalLibrary {
    var records:[WatchRecord]=[]
    var notice:String?
    private let base:URL
    private(set) var owner=0
    private var url:URL { base.appendingPathComponent("history-\(owner).json") }
    private var legacy:URL { base.appendingPathComponent("history.json") }
    var legacyAvailable=false
    init(directory:URL?=nil) {
        base=directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("HarborBili",isDirectory:true)
        legacyAvailable=FileManager.default.fileExists(atPath:legacy.path)
        reload()
    }
    func select(_ mid:Int) {
        guard mid != owner else {return}
        owner=mid
        reload()
    }
    func importLegacy() throws {
        let old=try JSONDecoder().decode([WatchRecord].self,from:Data(contentsOf:legacy))
        var seen=Set<String>()
        let merged=Array((records+old).sorted{$0.updated > $1.updated}.filter{seen.insert($0.id).inserted}.prefix(300))
        try JSONEncoder().encode(merged).write(to:url,options:[.atomic,.completeFileProtection])
        records=merged
        try FileManager.default.moveItem(at:legacy,to:base.appendingPathComponent("history-imported-\(UUID()).json"))
        legacyAvailable=false
    }
    private func reload() {
        records=[];notice=nil
        do {
            try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:url.path) { records=try JSONDecoder().decode([WatchRecord].self,from:Data(contentsOf:url)) }
        } catch { notice="本地历史记录读取失败：\(error.localizedDescription)" }
    }
    func progress(_ bvid:String,cid:Int)->Double { records.first { $0.video.bvid==bvid && $0.cid==cid }?.seconds ?? 0 }
    func save(video:Video,cid:Int,seconds:Double) {
        guard seconds.isFinite,seconds>0 else { return }
        records.removeAll { $0.video.bvid == video.bvid && $0.cid == cid };records.insert(WatchRecord(video:video,cid:cid,seconds:seconds,updated:Date()),at:0)
        records=Array(records.prefix(300))
        persist()
    }
    func clear() { records=[];persist() }
    private func persist() {
        do { try JSONEncoder().encode(records).write(to:url,options:[.atomic,.completeFileProtection]) }
        catch { notice="本地历史记录保存失败：\(error.localizedDescription)" }
    }
}
enum Destination:String,CaseIterable,Identifiable {
    case website="Web 版",home="首页",search="搜索",dynamic="动态",channels="分区",messages="消息",following="我的关注",space="个人空间",history="观看历史",later="稍后再看",favorites="收藏夹",live="直播",shows="番剧与影视"
    var id:String { rawValue }
    var symbol:String {
        switch self { case .website:"globe";case .home:"house";case .search:"magnifyingglass";case .dynamic:"rectangle.stack";case .history:"clock";case .later:"text.badge.plus";case .favorites:"star";case .live:"dot.radiowaves.left.and.right";case .shows:"tv";case .channels:"square.grid.2x2";case .messages:"bubble.left.and.bubble.right";case .following:"person.2";case .space:"person.crop.rectangle" }
    }
    var requiresLogin:Bool { [.dynamic,.later,.favorites].contains(self) }
}
@MainActor @Observable final class Catalog {
    var videos:[Video]=[]
    var dynamics:[DynamicItem]=[]
    var loading=false
    var error:String?
    private(set) var retryingPage = false
    typealias ChannelLoader = @MainActor (BiliChannel, Int, Int) async throws -> (videos:[Video],hasMore:Bool)
    private let channelLoader: ChannelLoader

    convenience init() {
        self.init { channel, page, fresh in
            try await BiliAPI.shared.channel(channel,page:page,fresh:fresh)
        }
    }

    init(channelLoader: @escaping ChannelLoader) {
        self.channelLoader = channelLoader
    }

    var page=1
    var canLoadMore=true
    var folders:[JSON]=[]
    var folderID=0
    var localHistory=false
    private var historyMax="0"
    private var historyAt="0"
    private var dynamicOffset=""
    private var feedFresh=0
    private var generation=UUID()
    private struct Snapshot { let videos:[Video];let hasMore:Bool;let page:Int;let date:Date }
    private var snapshots:[String:Snapshot]=[:]
    private func cacheKey(_ destination:Destination,keyword:String,channel:BiliChannel?)->String {
        "\(destination.rawValue)|\(keyword)|\(channel?.id ?? "")"
    }
    func load(_ destination:Destination,keyword:String,account:AccountSession,library:LocalLibrary,more:Bool=false,channel:BiliChannel?=nil,forceRefresh:Bool=false) async {
        let ticket:UUID
        let key=cacheKey(destination,keyword:keyword,channel:channel)+"|\(account.mid)|\(folderID)|\(localHistory)"
        if more { guard !loading,canLoadMore else { return }; ticket=generation }
        else {
            feedFresh &+= 1; ticket=UUID();generation=ticket;loading=false;error=nil;videos=[];dynamics=[];page=1;canLoadMore=true;historyMax="0";historyAt="0";dynamicOffset=""
            if destination != .history,!forceRefresh,let hit=snapshots[key],!hit.videos.isEmpty,Date().timeIntervalSince(hit.date)<60 {
                videos=hit.videos;canLoadMore=hit.hasMore;page=hit.page
                return
            }
        }
        loading=true;error=nil;retryingPage=false
        defer { if generation==ticket { loading=false } }
        do {
            if destination.requiresLogin && !account.loggedIn { throw BiliError.loginRequired }
            var result:[Video]=[]
            var reportedMore:Bool?
            if let channel {
                let response=try await channelLoader(channel,page,feedFresh)
                result=response.videos;reportedMore=response.hasMore
            } else {
            switch destination {
            case .home:
                // 首页推荐一次取多页，保证「热门精选 / 继续发现 / 为你发现更多」三段都有内容。
                var seen=Set(videos.map(\.id))
                if more {
                    let batch=try await BiliAPI.shared.homeFeed(page:page,fresh:feedFresh)
                    for video in batch where !video.bvid.isEmpty && !seen.contains(video.id) {
                        seen.insert(video.id);result.append(video)
                    }
                } else {
                    // 首屏三页并发请求，避免串行等待 3 次往返。
                    async let first=try? BiliAPI.shared.homeFeed(page:1,fresh:feedFresh)
                    async let second=try? BiliAPI.shared.homeFeed(page:2,fresh:feedFresh)
                    async let third=try? BiliAPI.shared.homeFeed(page:3,fresh:feedFresh)
                    let batches=await [first,second,third].compactMap { $0 }
                    guard !batches.isEmpty else { throw BiliError.invalid("首页暂时无法加载，请稍后刷新。") }
                    for batch in batches {
                        for video in batch where !video.bvid.isEmpty && !seen.contains(video.id) {
                            seen.insert(video.id);result.append(video)
                        }
                    }
                }
            case .search:
                if !keyword.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { result=try await BiliAPI.shared.search(keyword,page:page) }
            case .history:
                if !account.loggedIn || localHistory {
                    var seen = Set<String>()
                    result = library.records.map { record in var video=record.video;video.resumeCID=record.cid;return video }.filter { seen.insert($0.bvid).inserted }
                }
                else {
                    let data=try await BiliAPI.shared.request("/x/web-interface/history/cursor",["max":historyMax,"view_at":historyAt,"business":"archive","ps":"20"])
                    guard generation==ticket else { return }
                    historyMax=data["cursor"]["max"].string;historyAt=data["cursor"]["view_at"].string
                    result=data["list"].array.compactMap { entry in
                        guard entry["history"]["business"].string=="archive" else { return nil }
                        var video=Video(.object(["bvid":entry["history"]["bvid"],"aid":entry["history"]["oid"],"title":entry["title"],"pic":entry["cover"],"author":entry["author_name"],"mid":entry["author_mid"],"duration":entry["duration"]]))
                        video.resumeCID=entry["history"]["cid"].int
                        return video
                    }
                }
            case .later:
                result=try await BiliAPI.shared.request("/x/v2/history/toview")["list"].array.map { Video($0) }
            case .favorites:
                if folders.isEmpty {
                    let fetched=try await BiliAPI.shared.request("/x/v3/fav/folder/created/list-all",["up_mid":"\(account.mid)"])["list"].array
                    guard generation==ticket else { return }
                    folders=fetched
                }
                if folderID==0 { folderID=folders.first?["id"].int ?? 0 }
                if folderID != 0 {
                    result=try await BiliAPI.shared.request("/x/v3/fav/resource/list",["media_id":"\(folderID)","pn":"\(page)","ps":"20","platform":"web"])["medias"].array.map { Video($0) }
                }
            case .dynamic:
                let data=try await BiliAPI.shared.dynamics(offset:dynamicOffset)
                guard generation==ticket else { return }
                dynamicOffset=data["offset"].string
                let items=data["items"].array.compactMap(DynamicItem.init)
                let known=Set(dynamics.map(\.id))
                dynamics += items.filter { !known.contains($0.id) }
                canLoadMore = !dynamicOffset.isEmpty && !items.isEmpty
                page += 1
                return
            case .live: result=try await BiliAPI.shared.liveRooms(page:page);reportedMore = !result.isEmpty
            case .website,.shows,.channels,.messages,.following,.space: break
            }
            }
            guard generation==ticket else { return }
            var existing=Set(videos.map(\.id));let fresh=result.filter { !$0.bvid.isEmpty && existing.insert($0.id).inserted };videos += fresh
            canLoadMore = ([.home,.search,.favorites].contains(destination) && result.count>=(destination == .home ? 12:20))
                || (destination == .history && account.loggedIn && !localHistory && result.count>=20)
                || (destination == .dynamic && !dynamicOffset.isEmpty && !result.isEmpty)
            if let reportedMore { canLoadMore=reportedMore }
            if more && fresh.isEmpty { canLoadMore=false }
            // 首页首屏已消费 1-3 页，下一页应从 4 开始。
            if !more,destination == .home,channel == nil { page=3 }
            if destination != .history,!more,!videos.isEmpty { snapshots[key]=Snapshot(videos:videos,hasMore:canLoadMore,page:page+1,date:Date()) }
            page += 1
        } catch is CancellationError {
            return
        } catch {
            guard generation==ticket else { return }
            retryingPage=more
            if ViewingIssue.resolve(error) == .limited {
                self.error=ViewingIssue.limited.detail(for:account.loggedIn ? .standard : .guest)
            } else {
                self.error=error.localizedDescription
            }
        }
    }
    func resetAccountData() { generation=UUID();dynamics=[];error=nil;retryingPage=false;videos=[];folders=[];folderID=0;loading=false;snapshots.removeAll() }
}
