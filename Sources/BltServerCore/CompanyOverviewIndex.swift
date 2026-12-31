// 会社説明（overview）の本文のプロセス内保持（companies 検索用）。
//
// 検索は入力のたびに走るので、Neon へは毎回問い合わせない。全社分（約0.6MB）をまとめて読み、
// `ttl` の間は使い回す。Neon の起動待ちに引きずられないよう、まだ読めていなければ `waitBudget` だけ
// 待って社名だけの結果を返し、読み込みは裏で続ける（`CompanyIconCache` と同じ方針）。

import BlueTickerCore
import BltStoreCore
import FluentKit
import Foundation
import SQLKit

actor CompanyOverviewIndex {
    typealias Fetch = @Sendable () async -> [CompanyOverviewSearch.Entry]?

    private var cached: [CompanyOverviewSearch.Entry] = []
    private var nextFetch = Date.distantPast
    private var loading: Task<Void, Never>?
    private let ttl: TimeInterval
    private let retryAfter: TimeInterval
    private let waitBudget: Duration
    private let now: @Sendable () -> Date

    init(
        ttl: TimeInterval = 24 * 60 * 60, retryAfter: TimeInterval = 60,
        waitBudget: Duration = .milliseconds(300), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.retryAfter = retryAfter
        self.waitBudget = waitBudget
        self.now = now
    }

    /// 保持している本文。期限切れでも古いまま返し、裏で読み直す。`fetch` は失敗時 nil。
    func entries(fetch: @escaping Fetch) async -> [CompanyOverviewSearch.Entry] {
        if loading == nil, now() >= nextFetch {
            loading = Task { [weak self] in
                let result = await fetch()
                await self?.apply(result)
            }
        }
        if cached.isEmpty, let loading {
            await CompanyIconCache.wait(for: [loading], upTo: waitBudget)
        }
        return cached
    }

    private func apply(_ result: [CompanyOverviewSearch.Entry]?) {
        loading = nil
        if let result {
            cached = result
            nextFetch = now().addingTimeInterval(ttl)
        } else {
            nextFetch = now().addingTimeInterval(retryAfter)
        }
    }
}

/// `overview` の read と同じ条件（床以上の版・applicable・ok・本文あり）の行だけを、本文に絞って読む。
func fetchOverviewEntries(db: Database) async -> [CompanyOverviewSearch.Entry]? {
    guard let sql = db as? SQLDatabase else { return nil }
    do {
        let rows = try await sql.raw(
            """
            SELECT code, cache_version, payload->>'overview' AS overview,
                CAST(payload->>'ok' AS TEXT) AS ok,
                CAST(payload->>'applicable' AS TEXT) AS applicable
            FROM company_overviews
            """
        ).all()
        let truthy: Set<String> = ["true", "1"]
        return try rows.compactMap { row in
            let code = try row.decode(column: "code", as: String.self)
            let version = try row.decode(column: "cache_version", as: String.self)
            let text = try row.decode(column: "overview", as: String?.self) ?? ""
            let ok = try row.decode(column: "ok", as: String?.self) ?? ""
            let applicable = try row.decode(column: "applicable", as: String?.self) ?? ""
            guard isServableCompanyOverviewCacheVersion(version), truthy.contains(ok),
                truthy.contains(applicable), !text.isEmpty
            else { return nil }
            return CompanyOverviewSearch.Entry(code: code, overview: text)
        }
    } catch {
        db.logger.warning("overview 検索用の本文を読めない: \(String(reflecting: error))")
        return nil
    }
}
