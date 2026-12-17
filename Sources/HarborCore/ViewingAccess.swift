import Foundation

public enum Viewer: Sendable {
    case guest, standard, vip
    public var title: String {
        switch self { case .guest: "未登录"; case .standard: "普通账号"; case .vip: "大会员" }
    }
}

public struct QualityOffer: Identifiable, Sendable {
    public let id: Int
    public let title: String
    let login, vip, hasFlags: Bool

    init?(_ json: JSON) {
        id = json["quality"].int
        guard id > 0 else { return nil }
        title = [json["new_description"], json["display_desc"], json["description"]]
            .map(\.string).first { !$0.isEmpty } ?? MediaTrack.qualityName(id, audio: false)
        if case .null = json["need_login"], case .null = json["need_vip"] { hasFlags = false }
        else { hasFlags = true }
        login = json["need_login"].bool
        vip = json["need_vip"].bool
    }

    // Only apply restrictions to formats missing from the playable stream list.
    public func restriction(for viewer: Viewer) -> ViewingIssue {
        if viewer == .guest && (login || vip) { return .login }
        if viewer == .standard && vip { return .membership }
        return .unavailable
    }
    // UGC can omit both flags. Hints are not enforced and never hide a returned stream.
    public func hint(for viewer: Viewer) -> String? {
        guard !hasFlags else { return nil }
        if viewer == .guest && [64,74,80,112,116,120,125,126,127].contains(id) { return "登录后检查" }
        if viewer == .standard && [112,116,120,125,126,127].contains(id) { return "可能需大会员" }
        return nil
    }
    public var requiresVIP: Bool { vip }
}

public enum ViewingIssue: Error, Sendable, Equatable {
    case login, membership, purchase, region, protectedMedia, preview, unavailable, network, limited, verification, offline

    public static func classify(_ message: String) -> Self? {
        if ["地区限制","所在地区","本地区","当前地区","您所在的地区","区域限制","仅限中国"].contains(where: message.contains) { return .region }
        if ["未登录","请登录","请先登录","登录后","账号未登陆","登录失效"].contains(where: message.contains) { return .login }
        if ["单独购买","付费观看","购买后","需要购买","付费内容","付费电影"].contains(where: message.contains) { return .purchase }
        if ["大会员专享","开通大会员","需要大会员","仅限大会员","会员专属","会员抢先"].contains(where: message.contains) { return .membership }
        if message.contains("未开播") || message.contains("直播已结束") { return .offline }
        return nil
    }

    public static func resolve(_ error: Error) -> Self? {
        if let issue = error as? Self { return issue }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost: return .network
            default: return nil
            }
        }
        switch error as? BiliError {
        case .loginRequired, .server(-101, _): return .login
        case .server(-352, _): return .verification
        case .http(412), .http(429), .server(-412,_): return .limited
        case .server(_, let text), .invalid(let text): return classify(text)
        default: return nil
        }
    }

    public static func episode(_ item: JSON, season: JSON) -> Self? {
        // rights.area_limit can be set even for accounts that receive the full stream.
        // Only show a region denial when playback actually reports one.
        let badge = item["badge"].string
        if badge.contains("免费") || badge.contains("限免") { return nil }
        if badge.contains("付费") || badge.contains("购买") { return .purchase }
        if badge.contains("会员") { return .membership }
        if badge.isEmpty, season["episodes"].array.count == 1 {
            return classify(season["badge"].string)
        }
        return nil
    }

    public static func missingStream(_ manifest: PlaybackManifest, badge: String?) -> Self {
        if manifest.encrypted { return .protectedMedia }
        if let restriction = manifest.restriction { return restriction }
        guard manifest.preview else { return .unavailable }
        if let badge, let condition = episode(.object(["badge":.string(badge)]), season:.null) { return condition }
        return .preview
    }

    public var title: String {
        switch self {
        case .login: "需要登录"
        case .membership: "大会员专享"
        case .purchase: "单独付费"
        case .region: "当前地区不可观看"
        case .protectedMedia: "请在官方播放器观看"
        case .preview: "当前为试看版"
        case .unavailable: "暂无兼容片源"
        case .limited: "访问暂时受限"
        case .network: "暂时连不上哔哩哔哩"
        case .verification: "需要完成安全验证"
        case .offline: "主播暂未开播"
        }
    }

    public func detail(for viewer: Viewer) -> String {
        switch self {
        case .login: return viewer == .guest ? "登录后可检查这个账号的观看权限。" : "登录状态可能已过期，请重新登录后再试。"
        case .membership:
            switch viewer {
            case .guest: return "已有大会员？登录后即可核对账号权益。"
            case .standard: return "当前账号未显示有效大会员。已开通或续费？请刷新权益。"
            case .vip: return "当前账号已是大会员。请刷新权益，或到官方页面核对本片的观看条件。"
            }
        case .purchase: return viewer == .guest ? "本片标有付费要求。已购买请先登录，核对订单对应的账号。" : "本片标有付费要求。请在官方页面核对是否已购及观看期限。"
        case .region: return "受版权范围限制，请到官方页面查看当地可播放的版本。"
        case .protectedMedia: return "此视频使用受保护的播放格式，BiliSwift 暂不支持解密播放。"
        case .preview: return viewer == .guest ? "目前只提供试看片段。登录后再检查完整版权限。" : "当前片源只提供试看片段，请到官方页面查看完整版的观看条件。"
        case .unavailable: return "当前没有返回可直接播放的音视频流。可以重试，或在官方页面观看。"
        case .limited: return "哔哩哔哩暂时限制了这次请求，请稍后重试。"
        case .network: return "请检查网络连接，稍后重新加载。"
        case .verification: return "请前往哔哩哔哩完成验证，然后返回重试。"
        case .offline: return "可以稍后再来，或到直播间查看开播安排。"
        }
    }
}
