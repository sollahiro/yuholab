import BlueTickerCore
import BltStoreCore
import Fluent
import Foundation
import Vapor

/// `edinet_master_snapshot` と同一テーブルを指すが `updated_at` のみ宣言する射影モデル。
/// ポーリングでの変更検知用（Fluent の SELECT は宣言済みフィールドのみを対象にするため、
/// 変更が無ければ 2.3MB の `content` を毎回転送せずに済む）。
final class EdinetMasterSnapshotUpdatedAt: Model, @unchecked Sendable {
    static let schema = EdinetMasterSnapshot.schema

    @ID(custom: "id", generatedBy: .user)
    var id: Int?

    @Timestamp(key: "updated_at", on: .update)
    var updatedAt: Date?

    init() {}
}

/// Neon の edinet_master_snapshot を定期ポーリングし、更新されていればローカルへ反映する。
/// updated_at の変化のみで検知する。変更が無ければ軽量な単発 find（updated_at のみ SELECT）で
/// 済み、`content`（CSV 本体、約 2.3MB）は変更検知後にのみ取得する。
actor MasterDataRefresher {
    private var lastAppliedUpdatedAt: Date?

    func pollOnce(db: Database, logger: Logger?) async {
        let latestUpdatedAt: Date?
        do {
            latestUpdatedAt = try await withDbRetry(logger: logger) {
                try await EdinetMasterSnapshotUpdatedAt.find(EdinetMasterSnapshot.singletonID, on: db)
            }?.updatedAt
        } catch {
            logger?.warning("EDINET マスタデータのポーリングに失敗しました: \(error)")
            return
        }
        guard let updatedAt = latestUpdatedAt, updatedAt != lastAppliedUpdatedAt else { return }

        let found: EdinetMasterSnapshot?
        do {
            found = try await withDbRetry(logger: logger) {
                try await EdinetMasterSnapshot.find(EdinetMasterSnapshot.singletonID, on: db)
            }
        } catch {
            logger?.warning("EDINET マスタデータの取得に失敗しました: \(error)")
            return
        }
        guard let snapshot = found else { return }

        guard await applyEdinetMasterDataSnapshot(snapshot.content) else {
            logger?.warning("EDINET マスタデータの反映に失敗しました（パス未解決または書き込み失敗）。")
            return
        }
        // 実際に適用した本体 find の updated_at を記録する（軽量 find との間で行が更新される
        // 競合窓を避ける。万一 nil ならフォールバックとして軽量 find の値を使う）。
        lastAppliedUpdatedAt = snapshot.updatedAt ?? updatedAt
        logger?.notice("EDINET マスタデータを Neon から反映しました（updated_at=\(snapshot.updatedAt ?? updatedAt)）。")
    }
}

/// ポーリングの間引き。前回の開始から `interval` 経つまで次を許可しない。
actor MasterDataPollGate {
    private var lastStarted: Date?

    /// 許可するとき true を返し、開始時刻を記録する。
    func tryAcquire(now: Date = Date(), interval: TimeInterval) -> Bool {
        if let lastStarted, now.timeIntervalSince(lastStarted) < interval { return false }
        lastStarted = now
        return true
    }
}

/// マスタデータの鮮度チェックを、DB を使うリクエストに相乗りさせる共有状態。
///
/// 以前は 30 分ごとの無条件ポーリングで Neon を起こしていた。Neon は最後のクエリから 5 分で suspend
/// するため、アクセスが無くても 1 日約 4.4 時間 compute が稼働していた（無料枠の CU-hours を消費する）。
/// 今はサーバー起動時に 1 回と、`masterDataPollIntervalSeconds` 以上経った後の最初のリクエスト（`/healthz`
/// を除く）でだけ確認する。リクエストが無ければ DB へは一切触れない。リクエストで DB が既に起きて
/// いるときの 1 クエリなので、追加の稼働時間はほぼ無い。
final class MasterDataPollCoordinator: Sendable {
    static let shared = MasterDataPollCoordinator()

    private let refresher = MasterDataRefresher()
    private let gate = MasterDataPollGate()

    /// 間隔を過ぎていれば、バックグラウンドで 1 回確認する（リクエストは待たせない）。
    func pollIfDue(db: Database, logger: Logger?) async {
        guard await gate.tryAcquire(interval: TimeInterval(Api.masterDataPollIntervalSeconds)) else { return }
        let refresher = refresher
        Task.detached { await refresher.pollOnce(db: db, logger: logger) }
    }
}

/// `/healthz` 以外のリクエストで、間隔が過ぎていればマスタデータの鮮度確認を起動する。
struct MasterDataPollMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: AsyncResponder) async throws -> Response {
        if request.url.path != "/healthz" {
            await MasterDataPollCoordinator.shared.pollIfDue(
                db: request.application.db, logger: request.application.logger)
        }
        return try await next.respond(to: request)
    }
}

/// サーバー起動時に 1 回だけ確認する（DATABASE_URL 設定時のみ呼び出し側が呼ぶ）。以降はリクエスト起点
/// （`MasterDataPollMiddleware`）。定期タイマーは持たない。
func startMasterDataPolling(app: Application) {
    let db = app.db
    let logger = app.logger
    Task.detached {
        await MasterDataPollCoordinator.shared.pollIfDue(db: db, logger: logger)
    }
}
