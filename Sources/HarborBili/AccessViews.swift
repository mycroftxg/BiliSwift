import SwiftUI
import HarborCore

extension AccountSession {
    var viewer: Viewer { !loggedIn ? .guest : vip ? .vip : .standard }
}

extension ViewingIssue {
    var icon: String {
        switch self {
        case .login: "person.crop.circle.badge.checkmark"
        case .membership: "crown.fill"
        case .purchase: "ticket.fill"
        case .region: "globe.asia.australia.fill"
        case .preview: "clock.fill"
        case .protectedMedia: "lock.shield.fill"
        case .limited: "clock.badge.exclamationmark"
        case .network: "wifi.exclamationmark"
        case .verification: "checkmark.shield.fill"
        case .offline: "moon.zzz.fill"
        case .unavailable: "play.slash.fill"
        }
    }
    var tint: Color {
        switch self {
        case .membership: .pink
        case .purchase, .preview: .orange
        case .network, .limited, .verification, .region: .yellow
        default: .cyan
        }
    }
}

struct AccessBadge: View {
    let issue: ViewingIssue
    var text: String? = nil
    var body: some View {
        Label(text ?? issue.title, systemImage: issue.icon)
            .font(.caption.weight(.semibold)).lineLimit(1)
            .foregroundStyle(issue.tint).padding(.horizontal, 9).padding(.vertical, 5)
            .background(.black.opacity(0.68), in: .capsule)
            .overlay(Capsule().stroke(issue.tint.opacity(0.32)))
    }
}

struct LoginInvitation: View {
    let route: Destination
    let login: () -> Void
    private var detail: String {
        switch route {
        case .dynamic: "查看关注的 UP 主最近发布的视频、图文和转发。"
        case .later: "在手机上添加的视频，登录后也能在这里继续看。"
        case .favorites: "浏览你的收藏夹，找回保存的视频。"
        case .messages: "查看收到的回复、提及和点赞。"
        case .following: "浏览你关注的 UP 主，前往他们的个人空间。"
        default: "查看你的个人空间和账号资料。"
        }
    }
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: route.symbol).font(.system(size: 32, weight: .medium))
                .foregroundStyle(Color.accentColor.gradient).frame(width: 76, height: 76)
                .background(Color.accentColor.opacity(0.12), in: .circle)
            Text("登录后查看" + route.rawValue).font(.title2.bold())
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("登录哔哩哔哩", action: login).buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule).controlSize(.large).padding(.top, 6)
        }.padding(36).frame(maxWidth: 440).glassEffect(.regular, in: .rect(cornerRadius: 28))
            .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ViewingNotice: View {
    @Environment(AccountSession.self) private var account
    @Environment(\.openURL) private var openURL
    let issue: ViewingIssue?
    let fallback: String
    let video: Video?
    let login: () -> Void
    let retry: () -> Void
    let back: () -> Void

    private var heading: String {
        if issue == .preview { return fallback.isEmpty ? "试看已结束" : "暂无可播放的完整版" }
        if issue == .login && account.loggedIn { return "请重新登录" }
        if issue == .membership && account.vip { return "请核对本片观看权益" }
        return issue?.title ?? "暂时无法播放"
    }

    private var official: URL? {
        guard let video else { return nil }
        if let room = video.roomID { return URL(string: "https://live.bilibili.com/\(room)") }
        if let episode = video.episodeID { return URL(string: "https://www.bilibili.com/bangumi/play/ep\(episode)") }
        return URL(string: "https://www.bilibili.com/video/" + video.bvid)
    }
    var body: some View {
        let promptLogin = issue == .login || (!account.loggedIn && [.membership, .purchase, .preview].contains(issue))
        let accent = issue?.tint ?? Color.white
        VStack(spacing: 14) {
            Image(systemName: issue?.icon ?? "exclamationmark.circle").font(.system(size: 30))
                .foregroundStyle(issue?.tint ?? .white).frame(width: 60, height: 60)
                .background((issue?.tint ?? .white).opacity(0.13), in: .circle)
            Text(heading).font(.title2.bold()).foregroundStyle(.white)
            Text(issue?.detail(for: account.viewer) ?? fallback).font(.callout).foregroundStyle(.white.opacity(0.82)).lineSpacing(3)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("返回详情", action: back)
                if promptLogin {
                    Button(account.loggedIn ? "重新登录" : "登录", action: login).buttonStyle(.borderedProminent).tint(.blue)
                } else if issue == .membership && account.loggedIn {
                    Button("刷新权益并重试") {
                        Task { if await account.refreshAccess() { retry() } }
                    }.disabled(account.busy)
                } else if issue != .protectedMedia && issue != .region {
                    Button("重新加载", action: retry)
                }
                if let official { Button("官方页面 ↗") { openURL(official) } }
            }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            if let message = account.message, issue == .membership { Text(message).font(.caption) }
        }.padding(26).frame(maxWidth: 460)
            .background {
                RoundedRectangle(cornerRadius:26).fill(Color(white:0.115).opacity(0.97))
                    .overlay(RoundedRectangle(cornerRadius:26).fill(LinearGradient(colors:[accent.opacity(0.13), .clear],startPoint:.topLeading,endPoint:.bottomTrailing)))
                    .overlay(RoundedRectangle(cornerRadius:26).stroke(.white.opacity(0.14)))
            }.shadow(color:.black.opacity(0.3),radius:18,y:8)
            .environment(\.colorScheme, .dark).padding()
    }
}

struct QualityAccessList: View {
    @Environment(\.openURL) private var openURL
    @Environment(AccountSession.self) private var account
    @Environment(PlaybackController.self) private var player
    let refresh: () -> Void
    var body: some View {
        let missing = player.manifest?.missingQualities ?? []
        if account.viewer == .standard && missing.contains(where: { $0.restriction(for: .standard) == .membership || $0.hint(for:.standard) != nil }) {
            Button("查看大会员权益 ↗") { openURL(URL(string:"https://account.bilibili.com/big")!) }
                .buttonStyle(.plain).foregroundStyle(.pink)
        }
        if account.loggedIn {
            Button("刷新权益与播放线路", action: refresh).disabled(account.busy)
        }
    }
}
