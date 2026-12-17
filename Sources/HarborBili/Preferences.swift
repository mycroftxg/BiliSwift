import SwiftUI
import HarborCore

struct PreferenceValues:Codable,Equatable {
    var appearance="system"
    var quality="balanced"
    var preferredFormat="auto"
    var codec="auto"
    var volume=0.8
    var rate=1.0
    var resume=true
    var autoPlay=false
    var backgroundPlayback=true
    var preventSleepDuringPlayback = true
    var autoHide=true
    var lowPowerMode=false
    var updateSource="auto"
    var hideDelay=3.0
    var danmaku=true
    var danmakuOpacity=0.85
    var danmakuSize=17.0
    var danmakuSpeed=1.0
    var danmakuDensity=24
    var autoSubtitles=false
    var subtitleSize=20.0
    var syncHistory=true
    var saveHistory=true
    var channelIDs=BiliChannel.defaultIDs
    var tmdbToken=""
    var tmdbEnabled = false
    var activeTMDBToken: String { tmdbEnabled ? tmdbToken : "" }
    init() {}
    enum CodingKeys:String,CodingKey {case appearance,quality,preferredFormat,codec,volume,rate,resume,autoPlay,backgroundPlayback,preventSleepDuringPlayback,autoHide,lowPowerMode,hideDelay,updateSource,danmaku,danmakuOpacity,danmakuSize,danmakuSpeed,danmakuDensity,autoSubtitles,subtitleSize,syncHistory,saveHistory,channelIDs,tmdbToken,tmdbEnabled}
    init(from decoder:Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        appearance=try c.decodeIfPresent(String.self,forKey:.appearance) ?? "system"
        quality=try c.decodeIfPresent(String.self,forKey:.quality) ?? "balanced"
        preferredFormat=try c.decodeIfPresent(String.self,forKey:.preferredFormat) ?? "auto"
        codec=try c.decodeIfPresent(String.self,forKey:.codec) ?? "auto"
        volume=try c.decodeIfPresent(Double.self,forKey:.volume) ?? 0.8
        rate=try c.decodeIfPresent(Double.self,forKey:.rate) ?? 1.0
        resume=try c.decodeIfPresent(Bool.self,forKey:.resume) ?? true
        autoPlay=try c.decodeIfPresent(Bool.self,forKey:.autoPlay) ?? false
        backgroundPlayback=try c.decodeIfPresent(Bool.self,forKey:.backgroundPlayback) ?? true
        preventSleepDuringPlayback = try c.decodeIfPresent(Bool.self, forKey: .preventSleepDuringPlayback) ?? true
        autoHide=try c.decodeIfPresent(Bool.self,forKey:.autoHide) ?? true
        lowPowerMode=try c.decodeIfPresent(Bool.self,forKey:.lowPowerMode) ?? false
        updateSource=try c.decodeIfPresent(String.self,forKey:.updateSource) ?? "auto"
        hideDelay=try c.decodeIfPresent(Double.self,forKey:.hideDelay) ?? 3.0
        danmaku=try c.decodeIfPresent(Bool.self,forKey:.danmaku) ?? true
        danmakuOpacity=try c.decodeIfPresent(Double.self,forKey:.danmakuOpacity) ?? 0.85
        danmakuSize=try c.decodeIfPresent(Double.self,forKey:.danmakuSize) ?? 17.0
        danmakuSpeed=try c.decodeIfPresent(Double.self,forKey:.danmakuSpeed) ?? 1.0
        danmakuDensity=try c.decodeIfPresent(Int.self,forKey:.danmakuDensity) ?? 24
        autoSubtitles=try c.decodeIfPresent(Bool.self,forKey:.autoSubtitles) ?? false
        subtitleSize=try c.decodeIfPresent(Double.self,forKey:.subtitleSize) ?? 20.0
        syncHistory=try c.decodeIfPresent(Bool.self,forKey:.syncHistory) ?? true
        saveHistory=try c.decodeIfPresent(Bool.self,forKey:.saveHistory) ?? true
        channelIDs=try c.decodeIfPresent([String].self,forKey:.channelIDs) ?? BiliChannel.defaultIDs
        tmdbToken=try c.decodeIfPresent(String.self,forKey:.tmdbToken) ?? ""
        tmdbEnabled = try c.decodeIfPresent(Bool.self, forKey: .tmdbEnabled) ?? !tmdbToken.isEmpty
    }

}
@MainActor @Observable final class AppPreferences {
    var artworkRevision = UUID()

    func refreshArtwork() {
        TMDBPosters.shared.retryUnmatched()
        artworkRevision = UUID()
    }

    func clearArtworkCaches() throws {
        RemoteImageStore.shared.clearCache()
        defer { artworkRevision = UUID() }
        try TMDBPosters.shared.clearCache()
    }

    private static let tokenAccount = "tmdb"
    var credentialError:String?
    private var migrating=false
    func storeToken(_ token:String) throws {
        if defaults === UserDefaults.standard {
            if token.isEmpty { try CredentialVault.delete(account:Self.tokenAccount) }
            else {
                let data=Data(token.utf8)
                try CredentialVault.save(data,account:Self.tokenAccount)
                guard CredentialVault.read(account:Self.tokenAccount)==data else { throw BiliError.invalid("令牌保存校验失败") }
            }
        }
        migrating=false
        credentialError=nil
        values.tmdbToken=token
    }
    var values:PreferenceValues { didSet { save() } }
    private let defaults:UserDefaults
    init(defaults:UserDefaults = .standard) {
        self.defaults=defaults
        if let data=defaults.data(forKey:"preferences.v1"),let saved=try? JSONDecoder().decode(PreferenceValues.self,from:data) { values=saved }
        else if let data=Self.legacyContainerData() ,let saved=try? JSONDecoder().decode(PreferenceValues.self,from:data) {
            // 从沙盒容器迁移到非沙盒后的标准偏好，避免升级后设置丢失。
            defaults.set(data,forKey:"preferences.v1")
            values=saved
        }
        else { values=PreferenceValues() }
        if defaults === UserDefaults.standard {
            if !values.tmdbToken.isEmpty {
                migrating=true
                do { try storeToken(values.tmdbToken) }
                catch { credentialError="钥匙串不可用，旧设置已保留，请解锁后重试。" }
            } else if let data=CredentialVault.read(account:Self.tokenAccount) {
                values.tmdbToken=String(decoding:data,as:UTF8.self)
            }
        }
    }
    var colorScheme:ColorScheme? { values.appearance=="dark" ? .dark : values.appearance=="light" ? .light:nil }
    var channels:[BiliChannel] { values.channelIDs.compactMap(BiliChannel.find) }
    func reset() {
        do { try storeToken(""); values=PreferenceValues() }
        catch { credentialError=error.localizedDescription }
    }
    func toggleChannel(_ id:String,_ visible:Bool) {
        guard BiliChannel.find(id) != nil else { return }
        var ids=values.channelIDs.filter { $0 != id }
        if visible { ids.append(id) };values.channelIDs=ids
    }
    func moveChannel(_ id:String,by offset:Int) {
        guard let index=values.channelIDs.firstIndex(of:id) else { return }
        let target=index+offset
        guard values.channelIDs.indices.contains(target) else { return }
        values.channelIDs.swapAt(index,target)
    }
    private func save() {
        guard !migrating else { return }
        var safe=values
        safe.tmdbToken=""
        if let data=try? JSONEncoder().encode(safe) { defaults.set(data,forKey:"preferences.v1") } }
    private static func legacyContainerData()->Data? {
        let path=NSHomeDirectory()+"/Library/Containers/app.biliswift.mac/Data/Library/Preferences/app.biliswift.mac.plist"
        guard let dict=NSDictionary(contentsOfFile:path) else { return nil }
        return dict["preferences.v1"] as? Data
    }
}
