import Foundation
import Testing

@testable import BltServerCore

@Suite struct CompanyIconCacheTests {
    private actor Counter {
        var calls = 0
        func hit() { calls += 1 }
    }

    @Test func slowFetchReturnsWithoutIconThenFillsLater() async {
        let cache = CompanyIconCache(ttl: 600, waitBudget: .milliseconds(50))
        let started = Date()
        let first = await cache.urls(for: ["7203"]) { _ in
            try? await Task.sleep(for: .milliseconds(400))
            return ["7203": "https://i/7203.png"]
        }
        #expect(first.isEmpty)
        #expect(Date().timeIntervalSince(started) < 0.3)  // Neon の起動待ちを待たない
        try? await Task.sleep(for: .milliseconds(600))
        let second = await cache.urls(for: ["7203"]) { _ in nil }
        #expect(second["7203"] == "https://i/7203.png")  // 裏の取得で埋まる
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
        try? await Task.sleep(for: .milliseconds(300))
        let after = await cache.urls(for: ["7203"]) { _ in nil }
        #expect(after["7203"] == "https://i/new.png")  // 後から更新される
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.lock(); defer { lock.unlock() }; return t }
        func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
    }
}
