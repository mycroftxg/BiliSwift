import Foundation
import Testing
@testable import HarborCore

@Test func danmakuFallbackAfterInvalidBody() async throws {
    var hosts: [String] = []
    let items = try await DanmakuLoader.load(cid: 42) { request in
        hosts.append(request.url!.host!)
        if hosts.count == 1 { return Data("<html>error</html>".utf8) }
        return Data(#"<i><d p="1.5,1,25,16777215">测试</d></i>"#.utf8)
    }
    #expect(hosts == ["comment.bilibili.com", "api.bilibili.com"])
    #expect(items.first?.text == "测试")
}

@Test func danmakuEmptyIsSuccess() async throws {
    var attempts = 0
    let items = try await DanmakuLoader.load(cid: 42) { _ in
        attempts += 1
        return Data("<i></i>".utf8)
    }
    #expect(items.isEmpty && attempts == 1)
}

@Test func danmakuFailuresAndCancellation() async {
    await #expect(throws: URLError.self) {
        try await DanmakuLoader.load(cid: 42) { _ in throw URLError(.timedOut) }
    }
    await #expect(throws: CancellationError.self) {
        try await DanmakuLoader.load(cid: 42) { _ in throw CancellationError() }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["HARBOR_LIVE_TESTS"] == "1"))
func danmakuPublicSample() async throws {
    let items = try await DanmakuLoader.load(cid: 279786)
    let schedule = DanmakuTimeline(comments: items, viewport: 1200, fontSize: 17, density: 24, lanes: 10)
    let first = try #require(schedule.items.first)
    #expect(!schedule.active(at: first.start + 1).isEmpty)
    print("Danmaku sample: \(items.count) parsed, \(schedule.items.count) scheduled")
}
