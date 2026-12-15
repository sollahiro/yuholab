import Foundation

// MARK: - 過年度の EPS・BPS を最新有報の推移表へ揃える
//
// 年度ごとの値は自分の年の有報の当期値（`per_share_information` の years_ago 0）で、後の株式分割・併合は
// 反映されない（CCIグループ 7381 の 25/03 は分割前の 355.05 円のまま、26/03 だけ分割後の 55.98 円）。
// 有報の「主要な経営指標等の推移」は提出時点の基準へ遡及修正されるので、最新有報の推移表に載る年度は
// その値を使う（`history` 優先）。推移表に値が無い年度・推移表から外れた古い年度は自分の有報の値のまま。
// 会社が遡及修正していない年度（7381 の 24/03 以前）は有報の表の値のままで、こちらで係数は掛けない。
// 発行済株式数は推移表が千株単位に丸められているので、各年度の有報の正確な値を残す。

/// `latestFyEnd` の推移表（`history`）のうち、`fyEnd` の年度に当たる行。決算月が違う年度（決算期変更）と
/// 最新年度自身（years_ago 0）・推移表の外（5 期より前）は nil。
func perShareHistoryPoint(
    _ history: [PerShareHistoryPoint], latestFyEnd: String, fyEnd: String
) -> PerShareHistoryPoint? {
    let latest = extractYearMonth(latestFyEnd)
    let target = extractYearMonth(fyEnd)
    guard let latestYear = latest.0, let latestMonth = latest.1,
        let targetYear = target.0, let targetMonth = target.1,
        latestMonth == targetMonth
    else { return nil }
    let yearsAgo = latestYear - targetYear
    guard (1...4).contains(yearsAgo) else { return nil }
    return history.first { $0.yearsAgo == yearsAgo }
}

/// 組立中の年度（新しい順）の最新有報の推移表で、過年度の EPS・BPS を置き換える。
func applyPerShareHistory(to entries: inout [YearEntry]) {
    guard let latest = entries.first(where: { $0.perShareHistory != nil }),
        let history = latest.perShareHistory, let latestFyEnd = latest.fyEnd
    else { return }
    for index in entries.indices {
        guard let fyEnd = entries[index].fyEnd,
            let point = perShareHistoryPoint(history, latestFyEnd: latestFyEnd, fyEnd: fyEnd)
        else { continue }
        if let eps = point.eps { entries[index].rawData.eps = eps }
        if let bps = point.bps { entries[index].rawData.bps = bps }
    }
}

/// 格納年度（`FinancialsYear`）版。新しい年度だけを足す組立（`mergeNewFinancialsYears`）が使う。
func applyPerShareHistory(
    _ history: [PerShareHistoryPoint]?, latestFyEnd: String?, to years: inout [FinancialsYear]
) {
    guard let history, let latestFyEnd else { return }
    for index in years.indices {
        guard let fyEnd = years[index].fyEnd,
            let point = perShareHistoryPoint(history, latestFyEnd: latestFyEnd, fyEnd: fyEnd)
        else { continue }
        if let eps = point.eps { years[index].eps = eps }
        if let bps = point.bps { years[index].bps = bps }
    }
}
