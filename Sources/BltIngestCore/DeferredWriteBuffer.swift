// 取り込みの DB 書き込みをメモリに溜め、短時間にまとめて流すバッファ。
//
// 背景: 各 stage は「1 書類ごとに DB find → XBRL 取得・解析（長い）→ upsert」を繰り返していた。
// Neon（無料枠）は最後のクエリから 5 分で suspend するため、数十秒おきに DB を触ると取り込み
// サイクルの間じゅう compute が起き続ける（CU-hours を消費する）。抽出（ネットワーク・CPU・LLM）は
// DB を触らずに進め、結果をここへ積み、しきい値（件数または経過時間）でまとめて書く。
//
// - 書き込みは 1 件ずつ `withDbRetry`（60 秒・最大 5 回）で包む。全件を 1 つの retry で包まない
//   （.agents/skills/production-ingest/SKILL.md「異常時対応」）。
// - プロセスが途中で落ちると未 flush 分は失われるが、skip 条件は DB 側の行なので次回に再抽出される（冪等）。
// - 1 本の async ループからだけ使う（排他は呼び出し側。取り込みは `flock` で同時 1 プロセス）。

import BltStoreCore
import FluentKit
import Foundation
import Logging

/// flush のしきい値。env で調整できる（既定は件数 200 / 30 分）。
public struct DeferredWriteBufferConfig: Sendable, Equatable {
    public var maxItems: Int
    public var maxAgeSeconds: Double

    public static let defaultMaxItems = 200
    public static let defaultMaxAgeSeconds: Double = 1800

    public init(maxItems: Int = defaultMaxItems, maxAgeSeconds: Double = defaultMaxAgeSeconds) {
        self.maxItems = max(1, maxItems)
        self.maxAgeSeconds = max(0, maxAgeSeconds)
    }

    /// `BLT_INGEST_FLUSH_MAX_ITEMS` / `BLT_INGEST_FLUSH_INTERVAL_SEC`（未設定・不正値は既定）。
    public static func fromEnvironment() -> DeferredWriteBufferConfig {
        let items = bltEnvironmentValue("BLT_INGEST_FLUSH_MAX_ITEMS").flatMap(Int.init)
        let age = bltEnvironmentValue("BLT_INGEST_FLUSH_INTERVAL_SEC").flatMap(Double.init)
        return DeferredWriteBufferConfig(
            maxItems: items ?? defaultMaxItems, maxAgeSeconds: age ?? defaultMaxAgeSeconds)
    }
}

public final class DeferredWriteBuffer: @unchecked Sendable {
    public typealias Operation = @Sendable (Database) async throws -> Void

    private struct Pending {
        let context: String
        let operation: Operation
    }

    private let db: Database
    private let logger: Logger?
    private let label: String
    private let config: DeferredWriteBufferConfig
    private let now: @Sendable () -> Date
    private var pending: [Pending] = []
    private var oldestEnqueuedAt: Date?
    /// flush で withDbRetry が再試行した回数（ステージの「DB 不安定」判定用）。
    public private(set) var retryCount = 0
    public private(set) var flushedCount = 0

    public init(
        db: Database, label: String, logger: Logger? = nil,
        config: DeferredWriteBufferConfig = .fromEnvironment(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.db = db
        self.label = label
        self.logger = logger
        self.config = config
        self.now = now
    }

    public var pendingCount: Int { pending.count }

    /// 書き込みを積む。件数または経過時間がしきい値を超えたらその場で flush する。
    public func add(context: String, _ operation: @escaping Operation) async throws {
        if pending.isEmpty { oldestEnqueuedAt = now() }
        pending.append(Pending(context: context, operation: operation))
        if shouldFlush() { try await flush() }
    }

    func shouldFlush() -> Bool {
        if pending.count >= config.maxItems { return true }
        if let oldest = oldestEnqueuedAt, !pending.isEmpty,
            now().timeIntervalSince(oldest) >= config.maxAgeSeconds
        {
            return true
        }
        return false
    }

    /// 積んだ書き込みを積んだ順に流す。1 件失敗したらそこで投げる（残りは未 flush のまま）。
    public func flush() async throws {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = []
        oldestEnqueuedAt = nil
        logger?.notice("\(label): 取り込み結果 \(batch.count) 件をまとめて書き込みます。")
        for (index, item) in batch.enumerated() {
            do {
                var retried = 0
                try await withDbRetry(
                    logger: logger, context: item.context, onRetry: { retried += 1 }
                ) {
                    try await item.operation(self.db)
                }
                retryCount += retried
                flushedCount += 1
            } catch {
                // 失敗した書き込み以降は積み直す（呼び出し側が catch して再度 flush を試せるように）。
                pending = Array(batch[index...]) + pending
                oldestEnqueuedAt = now()
                throw error
            }
        }
    }

    /// body の前後を保証する: 正常終了なら末尾で flush、body が投げたときも溜まった分を best effort で flush
    /// してから元のエラーを投げ直す。
    public static func run<T>(
        db: Database, label: String, logger: Logger? = nil,
        config: DeferredWriteBufferConfig = .fromEnvironment(),
        _ body: (DeferredWriteBuffer) async throws -> T
    ) async throws -> T {
        let buffer = DeferredWriteBuffer(db: db, label: label, logger: logger, config: config)
        let result: T
        do {
            result = try await body(buffer)
        } catch {
            do {
                try await buffer.flush()
            } catch let flushError {
                logger?.error("\(label): 中断時の書き込みにも失敗しました: \(flushError)")
            }
            throw error
        }
        try await buffer.flush()
        return result
    }
}

/// flush 内（`@Sendable` クロージャ）で数える件数。
public final class IngestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    public init() {}
    public var value: Int { lock.withLock { count } }
    public func increment() { lock.withLock { count += 1 } }
}
