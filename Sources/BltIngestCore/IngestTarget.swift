// `blt-ingest ingest --stages <csv>` の取り込み対象選択。
// 既定（未指定）は全対象。

import BltStoreCore
import BlueTickerCore

/// ingest で実行できる対象。rawValue が `--stages` の CSV トークン。
public enum IngestTarget: String, CaseIterable, Sendable {
    /// 通期財務サマリ（company_financials）。
    case financials
    /// 上期（H1）の売上高・純利益（company_financials の年度 `h1_*` と封筒 `latest_h1`）。
    /// 半期報告書(160)・第2四半期報告書(140)を書類ごとに読み、まだ読んでいない書類の分だけ格納行へ足す。
    /// 通期は組み直さない。`financials` の後に回す。
    case financialsFirstHalf = "financials-h1"
    /// 事業別・地域別内訳・決定論指標軸（company_breakdowns）。ingest は product_service→geography→...。
    /// 対象は上場全体（日経225は処理順の優先のみ）。REST/MCP read は全軸公開。
    case breakdowns
    /// BS/PL/CF/SS 完全正規化（company_statements）。対象は上場全体（日経225は処理順の優先のみ）。
    case statements
    /// 財務諸表注記（company_statement_notes）。対象は上場全体（日経225は処理順の優先のみ。
    /// 2026-09: 日経225限定を廃止して statements と同じ母集団へ拡大）。
    case notes = "statement-notes"
    /// 銘柄 Overview（company_overviews、会社1社=1行の短い会社説明）。
    /// `OPENROUTER_OVERVIEW_API_KEY` 未設定時は対象に含めてもスキップされる。
    case overviews
    /// 関係（company_relations。大株主。会社ごとに最新有報1件）。
    /// 区分の目印が無い関係会社表だけ Jev（`OPENROUTER_DECISION_API_KEY` 未設定時は区分保留のまま格納）。
    /// 名前解決（銘柄コード）は決定論。
    case relations
}

/// `--note-types` の CSV 値を note_type の集合へ変換する（`statement-notes` ステージ専用）。
/// - `nil`（フラグ未指定）: 全 note_type。
/// - 有効なトークンのみ: その集合。
/// - 未知トークンを含む・有効トークンが 0 個: `nil`（呼び出し側で usage エラー）。
public func parseStatementNoteTypes(_ csv: String?) -> Set<String>? {
    guard let csv else { return nil }
    var result = Set<String>()
    for token in csv.split(separator: ",") {
        let value = token.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { continue }
        guard isKnownStatementNoteType(value) else { return nil }
        result.insert(value)
    }
    return result.isEmpty ? nil : result
}

/// `--stages` 省略時の対象。`relations` は関係会社表の Jev を伴うため `--stages relations` の明示指定だけ。
/// `overviews`（会社概要）は一度入れたら固定でよく、モデル停止などで定期実行が既存行を壊した前例があるため、
/// 定期取り込みに載せない（`--stages overviews` の明示指定だけ。新規上場の追加や再生成は手動）。
public let defaultIngestTargets = Set(IngestTarget.allCases).subtracting([
    .relations, .overviews,
])

/// `--stages` の CSV 値を取り込み対象の集合へ変換する。
/// - `nil`（フラグ未指定）: `relations` / `overviews` を除く全対象（いずれも明示指定だけ）。
/// - 有効なトークンのみ（例 `"financials"`, `"financials,statements"`, 空白許容）: その集合。
/// - 未知トークンを含む・有効なトークンが 0 個（`""` や `","`）: `nil`（呼び出し側で usage エラー）。
public func parseIngestTargets(_ csv: String?) -> Set<IngestTarget>? {
    guard let csv else { return defaultIngestTargets }
    var result = Set<IngestTarget>()
    for token in csv.split(separator: ",") {
        let value = token.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { continue }
        guard let target = IngestTarget(rawValue: value) else { return nil }
        result.insert(target)
    }
    return result.isEmpty ? nil : result
}

/// `--axes` で名指ししたときだけ取り込む軸。定期取り込みには載せない（格納済みの行の read は変えない）。
public let onDemandBreakdownAxes: Set<String> = [breakdownAxisGoodwill]

/// この実行で `axis` を取り込むか。`axes` が nil（`--axes` 未指定）なら `onDemandBreakdownAxes` 以外。
func isBreakdownAxisSelected(_ axis: String, axes: Set<String>?) -> Bool {
    axes?.contains(axis) ?? !onDemandBreakdownAxes.contains(axis)
}

/// `--axes` の CSV 値を内訳の軸集合へ変換する。`breakdowns` ステージを指定した軸だけに絞る。
/// - `nil`（フラグ未指定）: `onDemandBreakdownAxes` を除く全軸。
/// - 実装済みの軸（`isSupportedBreakdownAxis`）だけのトークン: その集合。
/// - 未知の軸を含む・有効なトークンが 0 個: `nil`（呼び出し側で usage エラー。フラグの有無は別に判定する）。
public func parseIngestAxes(_ csv: String?) -> Set<String>? {
    guard let csv else { return nil }
    var result = Set<String>()
    for token in csv.split(separator: ",") {
        let value = token.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { continue }
        guard isSupportedBreakdownAxis(value) else { return nil }
        result.insert(value)
    }
    return result.isEmpty ? nil : result
}

/// `--fields capex,depreciation` を financials の項目名の集合にする。空・知らない項目を含めば nil。
/// 項目は `FinancialsPatchField`（financials の公開キー）。
public func parseIngestFields(_ csv: String?) -> Set<String>? {
    parseFinancialsPatchFields(csv).map { Set($0.map(\.rawValue)) }
}

/// financials の項目だけの組み直しで選べる項目名。
public var supportedIngestFields: [String] {
    FinancialsPatchField.allCases.map(\.rawValue)
}

/// ingest オプションの組み合わせ・値の誤り。
public enum IngestOptionError: Error, CustomStringConvertible {
    case unsupportedFields([String])

    public var description: String {
        switch self {
        case .unsupportedFields(let fields):
            return "--fields に組み直せない項目があります: \(fields.joined(separator: ","))（使える項目: \(supportedIngestFields.joined(separator: ","))）"
        }
    }
}
