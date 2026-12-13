import Foundation
import Testing

@testable import BltServerCore

@Suite struct CompanyIconCacheTests {
    private actor Gate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            opened = true
            for w in waiters { w.resume() }
            waiters = []
        }
    }

    private actor Counter {
        var calls = 0
        func hit() { calls += 1 }
    }

    @Test func slowFetchReturnsWithoutIconThenFillsLater() async {
        let cache = CompanyIconCache(ttl: 600, waitBudget: .milliseconds(50))
        let gate = Gate()
        // 取得は gate が開くまで終わらない。待ち時間の上限で戻ってくること自体が「待たない」の検証
        // （実時間の比較は負荷の高い CI で不安定なので使わない）。
        let first = await cache.urls(for: ["7203"]) { _ in
            await gate.wait()
            return ["7203": "https://i/7203.png"]
        }
        #expect(first.isEmpty)
        await gate.open()
        var filled: [String: String] = [:]
        for _ in 0..<200 where filled.isEmpty {  // 裏の取得が終わるまで最大約10秒
            try? await Task.sleep(for: .milliseconds(50))
            filled = await cache.urls(for: ["7203"]) { _ in nil }
        }
        #expect(filled["7203"] == "https://i/7203.png")  // 裏の取得で埋まる
    }

    @Test func failedFetchIsNotCachedAsNegative() async {
        let cache = CompanyIconCache(ttl: 600, waitBudget: .milliseconds(200))
        let counter = Counter()
        _ = await cache.urls(for: ["7203"]) { _ in
            await counter.hit()
            return nil
        }
        let retry = await cache.urls(for: ["7203"]) { _ in
            await counter.hit()
            return ["7203": "https://i/7203.png"]
        }
        #expect(await counter.calls == 2)
        #expect(retry["7203"] == "https://i/7203.png")
    }

    @Test func staleEntryIsServedImmediatelyAndRefreshed() async {
        let clock = Clock()
        let cache = CompanyIconCache(ttl: 60, waitBudget: .milliseconds(200), now: { clock.now })
        _ = await cache.urls(for: ["7203"]) { _ in ["7203": "https://i/old.png"] }
        clock.advance(120)
        let served = await cache.urls(for: ["7203"]) { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return ["7203": "https://i/new.png"]
        }
        #expect(served["7203"] == "https://i/old.png")  // 期限切れでも待たずに古い値
        var after: [String: String] = [:]
        for _ in 0..<200 where after["7203"] != "https://i/new.png" {
            try? await Task.sleep(for: .milliseconds(50))
            after = await cache.urls(for: ["7203"]) { _ in nil }
        }
        #expect(after["7203"] == "https://i/new.png")  // 後から更新される
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.lock(); defer { lock.unlock() }; return t }
        func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
    }
}
