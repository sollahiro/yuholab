import Foundation
import SwiftSoup

struct PerShareResult {
    var eps: Double?           // 基本1株当たり当期利益（円・連結当期）
    var issuedShares: Double?  // 発行済普通株式数（期末残高・株）
}

enum PerShareExtractor {

    /// 基本EPS（連結当期）と発行済普通株式数（期末残高）を抽出する。
    /// eps は durationFS 経由で連結 CurrentYearDuration を解決する（本表→Summary の優先順は
    /// `Xbrl.basicEpsTags`）。issuedShares は文脈・株式クラスの指定が要るため tagElements を直接参照する。
    static func extract(durationFS: FieldSet, tagElements: XbrlTagElements) -> PerShareResult {
        let eps = resolveItem(durationFS, tags: Xbrl.basicEpsTags).current
        return PerShareResult(eps: eps, issuedShares: issuedCommonSharesFYEnd(tagElements))
    }

    /// 発行済普通株式数（期末残高）。
    /// 1) 【株式の総数】表の普通株式（OrdinaryShareMember）→ 単一クラス企業の base 文脈
    /// 2) 主要な経営指標等の推移の期末発行済株式総数（CurrentYearInstant）
    private static func issuedCommonSharesFYEnd(_ el: XbrlTagElements) -> Double? {
        if let ctxs = el[Xbrl.issuedSharesFYEndTag] {
            if let v = firstContextValue(ctxs, containing: Xbrl.ordinaryShareMemberSuffix) { return v }
            if let v = ctxs[Xbrl.filingDateInstantContext] { return v }
        }
        if let ctxs = el[Xbrl.issuedSharesSummaryTag],
           let v = firstContextValue(ctxs, containing: Xbrl.currentYearInstantContext) {
            return v
        }
        return nil
    }

    /// contextRef に substring を含む最初の値を返す（辞書順で決定的に選ぶ）。
    private static func firstContextValue(_ ctxs: [String: Double], containing needle: String) -> Double? {
        for key in ctxs.keys.sorted() where key.contains(needle) {
            return ctxs[key]
        }
        return nil
    }

    /// 主要な経営指標等の推移（直近5期。最新年度が先頭）。XBRL の Summary タグの `PriorNYear*` 文脈を読む。
    /// EPS・潜在株式調整後EPS は連結（接尾辞なしの文脈）、発行済株式総数は提出会社の推移表
    /// （`TotalNumberOfIssuedSharesSummaryOfBusinessResults`。`_NonConsolidatedMember`、無ければ
    /// `_OrdinaryShareMember` の文脈。優先株式など他クラスの文脈は使わない）。
    /// 5期とも値が無ければ nil。EPS は最新年度に値を持ったタグを全期で使う（期ごとにタグを混ぜない）。
    static func history(tagElements el: XbrlTagElements, ifrsBps: [Int: Double] = [:]) -> [PerShareHistoryPoint]? {
        // 期ごとに、優先順位の高いタグ・文脈で値のある最初のものを使う。
        // - IFRS の損益計算書の本表タグは当期・前期の2期分しか文脈が無く、5期分は Summary タグ側にあるため、
        //   期をまたいでタグが変わる（同じ概念で値は同じ）。
        // - 連結（接尾辞なしの文脈）に値が無い期は、提出会社の表（`_NonConsolidatedMember`）の値を使う。
        //   連結財務諸表を作らない会社は全期がこちら、連結を作り始めた会社は古い期がこちらになる
        //   （古い期は連結でなく単体の値になる）。
        func series(_ tags: [String], durationSuffix: String = "Duration") -> [Int: Double] {
            var out: [Int: Double] = [:]
            for n in 0...4 {
                let context = n == 0 ? "CurrentYear\(durationSuffix)" : "Prior\(n)Year\(durationSuffix)"
                let candidates = [context, context + "_NonConsolidatedMember"]
                if let value = candidates.lazy.compactMap({ c in tags.lazy.compactMap { el[$0]?[c] }.first }).first {
                    out[n] = value
                }
            }
            return out
        }
        let eps = series(Xbrl.basicEpsTags)
        let diluted = series(Xbrl.dilutedEpsTags)
        // BPS は Summary の期末値（連結＝接尾辞なしの文脈）。現行 BPS 取得と同じ優先順位（IFRS の誤称タグ →
        // US-GAAP → 日本基準）。IFRS の誤称タグは単位（1株当たり金額か）の判定が要るので呼び出し側が `ifrsBps` で渡す。
        let bps = ifrsBps.merging(
            series(Xbrl.equityPerShareUSGAAPTags + Xbrl.netAssetsPerShareTags, durationSuffix: "Instant")
        ) { ifrs, _ in ifrs }
        // 継続・非継続（IFRS 損益計算書の本表タグ。当期・前期の2期分しか文脈が無い）。
        func operations(_ tag: String) -> [Int: Double] {
            var out: [Int: Double] = [:]
            if let v = el[tag]?["CurrentYearDuration"] { out[0] = v }
            if let v = el[tag]?["Prior1YearDuration"] { out[1] = v }
            return out
        }
        let contEps = operations("ContinuingOperationsBasicEarningsLossPerShareIFRS")
        let discEps = operations("DiscontinuedOperationsBasicEarningsLossPerShareIFRS")
        let contDil = operations("ContinuingOperationsDilutedEarningsLossPerShareIFRS")
        let discDil = operations("DiscontinuedOperationsDilutedEarningsLossPerShareIFRS")
        var shares: [Int: Double] = [:]
        if let ctxs = el[Xbrl.issuedSharesSummaryTag] {
            for n in 0...4 {
                let base = n == 0 ? "CurrentYearInstant" : "Prior\(n)YearInstant"
                for suffix in ["_NonConsolidatedMember", "", Xbrl.ordinaryShareMemberSuffix] {
                    if let v = ctxs[base + suffix] { shares[n] = v; break }
                }
            }
        }
        let points = (0...4).map {
            PerShareHistoryPoint(
                yearsAgo: $0, eps: eps[$0], dilutedEps: diluted[$0], bps: bps[$0], issuedShares: shares[$0],
                continuingEps: contEps[$0], discontinuedEps: discEps[$0],
                continuingDilutedEps: contDil[$0], discontinuedDilutedEps: discDil[$0])
        }.filter {
            $0.eps != nil || $0.dilutedEps != nil || $0.bps != nil || $0.issuedShares != nil
        }
        return points.isEmpty ? nil : points
    }
}
