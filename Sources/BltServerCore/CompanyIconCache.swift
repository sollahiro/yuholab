// 会社アイコンURLのプロセス内キャッシュ（companies 検索用）。
//
// 検索の本体は DB 非依存（メモリ上の master CSV）だが、応答に載せる `icon_url` のために Neon へ
// 問い合わせていた。Neon が suspend 中だと、その起動待ち（接続確立を含め数秒）が検索の遅さに直結する。
// ここでは次の方針で検索を Neon の状態から切り離す。
//  - キャッシュにある code は即返す（期限切れでも古い値で返し、裏で更新する）。
//  - 未取得の code があるときだけ `waitBudget` まで待つ。間に合わなければ icon_url: null で返す。
//  - DB への問い合わせは待ちをやめても裏で続け、完了したらキャッシュを埋める。
//    次の検索（入力のたびに走る）には icon_url が載る。
//  - DB エラーは負のキャッシュにしない（次回また取りに行く）。

import Foundation

actor CompanyIconCache {
    private struct Entry {
        var url: String?
        var fetchedAt: Date
    }

    typealias Fetch = @Sendable ([String]) async -> [String: String]?

    private var entries: [String: Entry] = [:]
    private var refreshing: [String: Task<Void, Never>] = [:]
    private let ttl: TimeInterval
    private let waitBudget: Duration
    private let now: @Sendable () -> Date

    init(
        ttl: TimeInterval = 600, waitBudget: Duration = .milliseconds(300),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.waitBudget = waitBudget
        self.now = now
    }

    /// `codes` の icon URL（無いものは辞書に含めない）。`fetch` は DB 問い合わせ（失敗時 nil）。
    func urls(for codes: [String], fetch: @escaping Fetch) async -> [String: String] {
        let current = now()
        var stale: [String] = []
        var missingTasks: [Task<Void, Never>] = []
        var needsWait = false
        for code in Set(codes) {
            let entry = entries[code]
            let fresh = entry.map { current.timeIntervalSince($0.fetchedAt) < ttl } ?? false
            if !fresh, refreshing[code] == nil { stale.append(code) }
            if entry == nil { needsWait = true }
        }
        if !stale.isEmpty {
            let batch = stale
            let task = Task { [weak self] in
                let result = await fetch(batch)
                await self?.apply(result, for: batch)
            }
            for code in batch { refreshing[code] = task }
        }
        if needsWait {
            for code in Set(codes) where entries[code] == nil {
                if let task = refreshing[code] { missingTasks.append(task) }
            }
            await Self.wait(for: missingTasks, upTo: waitBudget)
        }
        var out: [String: String] = [:]
        for code in codes {
            if let url = entries[code]?.url { out[code] = url }
        }
        return out
    }

    private func apply(_ result: [String: String]?, for batch: [String]) {
        let stamp = now()
        for code in batch {
            refreshing[code] = nil
            if let result { entries[code] = Entry(url: result[code], fetchedAt: stamp) }
        }
    }

    /// すべての task の完了か `duration` の経過の早いほうまで待つ（task 自体は止めない）。
    private static func wait(for tasks: [Task<Void, Never>], upTo duration: Duration) async {
        guard !tasks.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once(continuation)
            Task {
                for task in tasks { await task.value }
                once.fire()
            }
            Task {
                try? await Task.sleep(for: duration)
                once.fire()
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func fire() {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume()
        }
    }
}
