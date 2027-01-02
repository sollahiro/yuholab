import Foundation

/// 5期推移表の EPS のうち、株式分割・併合の遡及修正が抜けている年度を見つけ、倍率を推定する。
/// 有報の推移表は、会社によって一部の年度（多くは一番古い年度）だけ修正が抜ける。
///
/// 隣り合う2年度で、純利益 ÷ EPS（＝その年度の株数。EPS の基準そのもの）の比を取り、
/// 分割倍率（2・3・4・5・6・8・10・20・25・50・100 とその逆数）に近いときだけ「未補正」とみなす。
/// 比だけでは増資や株式交換と区別できないので、次の2つも満たすときに限る。
/// - 1株純資産（BPS）の比が、同じ向きに同じ程度動く（増資は純資産も増えるので BPS はあまり動かない）
/// - 発行済株式数の比が 1 に近い（分割前後の値が混ざらない）か、分割倍率と同じ
/// 1.5 分割や 3対2 の併合など、通常の株数の増減と区別できない小さい倍率は補正しない。
enum SplitAdjust {
    struct Point: Equatable {
        var yearsAgo: Int
        var eps: Double?
        var bps: Double?
        var issuedShares: Double?
        var netProfit: Double?
    }

    /// 分割倍率の候補。1 より大きい値は分割（過去の EPS を割る）、小さい値は併合（過去の EPS を掛ける）。
    static let ratios: [Double] = [2, 3, 4, 5, 6, 8, 10, 20, 25, 50, 100, 1.0 / 2, 1.0 / 3, 1.0 / 4, 1.0 / 5, 1.0 / 10]
    /// 比と候補の対数差の上限（約±10%）。
    static let snapTolerance = 0.10
    /// BPS の比と株数の比の対数差の上限。純利益・純資産の伸びを見込んで広めに取る。
    static let bpsTolerance = 0.35
    /// 発行済株式数の比の許容（対数差。自社株の消却を見込む）。
    static let issuedTolerance = 0.15

    /// 有報の原本で倍率を確かめた年度（証券コードごと）。数値からは割り出せない大きな併合・分割だけを置く。
    /// 推移表の EPS が確かめたときの値と同じ年度にだけ使うので、取り込みで値が直れば効かなくなる。
    static let confirmed: [String: [(eps: Double, factor: Double)]] = [
        // SBI新生銀行（S100YDBB）。2023/10 に 2000万株を1株に併合、2024/3 に6分割、2025/7 に1400万分割。
        "8303": [
            (eps: 96.78, factor: 14_000_000 * 6 / 20_000_000),
            (eps: 712_851_750.13, factor: 14_000_000),
            (eps: 990_851_470.11, factor: 14_000_000),
        ],
    ]
    /// 隣り合う年度で株数（純利益 ÷ EPS）がこの倍率以上ちがえば、同じ基準の EPS とはみなさない。
    static let incomparableRatio = 50.0

    /// 年度（`yearsAgo`）ごとの累積倍率。EPS をこの値で割ると補正後になる（併合は 1 未満）。補正の無い年度は含まない。
    /// 原本で確かめた倍率（`confirmed`）を先に当て、残りの未補正を数値から推定する。
    static func factors(code: String? = nil, points: [Point]) -> [Int: Double] {
        let known = confirmedFactors(code: code, points: points)
        var out = estimatedFactors(points: points.map { corrected($0, by: known[$0.yearsAgo]) })
        for (yearsAgo, factor) in known {
            out[yearsAgo] = factor * (out[yearsAgo] ?? 1)
        }
        return out
    }

    /// 補正しても新しい年度と桁が合わない年度（`yearsAgo`）。ここより古い年度も含む。
    /// 未補正の大きな併合・分割で倍率を確かめられないときに、EPS を出さないために使う。
    static func incomparableYears(code: String? = nil, points: [Point]) -> Set<Int> {
        let factors = factors(code: code, points: points)
        var newerShares: Double?
        var broken = false
        var out: Set<Int> = []
        for point in points.sorted(by: { $0.yearsAgo < $1.yearsAgo }) {
            let adjusted = corrected(point, by: factors[point.yearsAgo])
            // EPS が1円未満の年度は、丸めで株数が大きくずれるので比べない。
            if let eps = adjusted.eps, abs(eps) >= 1, let count = shares(adjusted) {
                if let newerShares {
                    let ratio = newerShares / count
                    if ratio >= incomparableRatio || ratio <= 1 / incomparableRatio { broken = true }
                }
                newerShares = count
            }
            if broken { out.insert(point.yearsAgo) }
        }
        return out
    }

    private static func confirmedFactors(code: String?, points: [Point]) -> [Int: Double] {
        guard let code, let entries = confirmed[code] else { return [:] }
        var out: [Int: Double] = [:]
        for point in points {
            guard let eps = point.eps,
                  let entry = entries.first(where: { abs($0.eps - eps) < 0.005 })
            else { continue }
            out[point.yearsAgo] = entry.factor
        }
        return out
    }

    private static func corrected(_ point: Point, by factor: Double?) -> Point {
        guard let factor else { return point }
        var copy = point
        copy.eps = point.eps.map { $0 / factor }
        copy.bps = point.bps.map { $0 / factor }
        return copy
    }

    private static func estimatedFactors(points: [Point]) -> [Int: Double] {
        let sorted = points.sorted { $0.yearsAgo < $1.yearsAgo }
        var out: [Int: Double] = [:]
        var cumulative = 1.0
        for index in sorted.indices.dropFirst() {
            let newer = sorted[index - 1], older = sorted[index]
            if older.yearsAgo == newer.yearsAgo + 1, let ratio = boundary(newer: newer, older: older) {
                cumulative *= ratio
            }
            if cumulative != 1 { out[older.yearsAgo] = cumulative }
        }
        return out
    }

    /// 隣り合う2年度の間に、未補正の分割・併合があれば倍率（分割は 1 より大きい）。無ければ nil。
    static func boundary(newer: Point, older: Point) -> Double? {
        guard let sNew = shares(newer), let sOld = shares(older),
              let bNew = newer.bps, let bOld = older.bps, bNew > 0, bOld > 0
        else { return nil }
        let r = sNew / sOld
        guard r >= 1.7 || r < 0.6 else { return nil }
        guard let k = ratios.min(by: { abs(log(r / $0)) < abs(log(r / $1)) }),
              abs(log(r / k)) < snapTolerance
        else { return nil }
        // BPS の比（古い年度 ÷ 新しい年度）。未補正なら、株数の比と同じ向きに同じ程度動く。
        guard abs(log((bOld / bNew) / r)) < bpsTolerance else { return nil }
        if let iNew = newer.issuedShares, let iOld = older.issuedShares, iNew > 0, iOld > 0 {
            let issued = iNew / iOld
            guard abs(log(issued)) < issuedTolerance || abs(log(issued / r)) < issuedTolerance else { return nil }
        }
        return k
    }

    /// 純利益 ÷ EPS（EPS の基準の株数）。純利益と EPS が同じ符号（赤字どうしも可）のときだけ。
    private static func shares(_ point: Point) -> Double? {
        guard let net = point.netProfit, let eps = point.eps, net != 0, eps != 0, (net > 0) == (eps > 0) else { return nil }
        return net / eps
    }
}
