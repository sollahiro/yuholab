import Foundation
import Logging

/// 長いループの進み具合。開始時と、前回から 1 分たつごとに「何件中何件」を 1 行出す。
/// 1 件ごとには出さない。DB も通信も使わない。無言が続くと停止と区別できないため。
struct IngestProgress {
    private let label: String
    private let total: Int
    private let logger: Logger?
    private let interval: TimeInterval
    private var lastLoggedAt: Date

    init(label: String, total: Int, logger: Logger?, interval: TimeInterval = 60, now: Date = Date()) {
        self.label = label
        self.total = total
        self.logger = logger
        self.interval = interval
        self.lastLoggedAt = now
        if total > 0 { logger?.notice("\(label): 開始（対象 \(total) 件）") }
    }

    /// `done` 件を処理し終えた時点で呼ぶ。
    mutating func tick(_ done: Int, now: Date = Date()) {
        guard now.timeIntervalSince(lastLoggedAt) >= interval else { return }
        lastLoggedAt = now
        logger?.notice("\(label): \(total) 件中 \(done) 件を処理")
    }
}
