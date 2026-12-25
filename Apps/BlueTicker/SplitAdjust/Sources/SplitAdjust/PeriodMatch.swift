import Foundation

/// 5期推移表の `years_ago`（最新から数えた期の並び）を、財務の年度（期末日）に結び付ける。
/// 決算期変更で期末の月が変わる会社（短い期を挟む）でも、推移表は「期」を1つずつ並べているので、
/// 年・月ではなく並びで合わせる。
enum PeriodMatch {
    /// 隣り合う期末の間隔の上限（日）。通常の1年＋余裕。これを超えたら、その先は年度が抜けているとみなす。
    static let maxGapDays = 400

    /// `periodEnds`: 通期の期末日（`yyyy-MM-dd`）。順不同・重複可。
    /// 戻り値: `years_ago` → 期末日。並びが確かでない（間隔が長すぎる・日付が読めない）期より古い年度は含まない。
    static func assign(periodEnds: [String]) -> [Int: String] {
        let ends = Array(Set(periodEnds)).sorted(by: >)
        var out: [Int: String] = [:]
        var previous: Date?
        for (index, end) in ends.enumerated() {
            guard let date = parse(end) else { break }
            if let previous, previous.timeIntervalSince(date) > Double(maxGapDays) * 86_400 { break }
            out[index] = end
            previous = date
        }
        return out
    }

    private static func parse(_ text: String) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// 推移表の書類と財務の最新年度の書類が違うとき（取り込みの時差）、推移表の `years_ago` が財務の年度の並びに対して
    /// 何期ずれているかを推定する。戻り値 k は「推移表の years_ago a ＝ 財務の並びの a − k 番目」。
    /// 推移表のほうが新しい（財務が未取り込みの新しい期末が推移表にある）ときは正。
    /// 純利益 ÷ EPS ＝ 株数 が発行済株式数に近く、符号も合う並びだけを採る。2期未満しか確かめられない、
    /// どの k も当てはまらない場合は nil（EPS は出さない）。
    /// - Parameter netProfitByIndex: 財務の通期の純利益。新しい順の並び（0 が最新）をキーにする。
    static func shift(
        history: [(yearsAgo: Int, eps: Double?, issuedShares: Double?)],
        netProfitByIndex: [Int: Double]
    ) -> Int? {
        for k in [1, -1, 2, -2] {
            var checked = 0
            var failures = 0
            for point in history {
                guard let eps = point.eps, eps != 0, let issued = point.issuedShares, issued > 0,
                      let net = netProfitByIndex[point.yearsAgo - k], net != 0
                else { continue }
                checked += 1
                let implied = net / eps
                if implied <= 0 || implied / issued < 0.5 || implied / issued > 1.6 { failures += 1 }
            }
            // 分割の遡及修正が抜けた年度が1期あっても足りるよう、5期そろっているときだけ1期の食い違いを許す。
            if checked >= 3, failures == 0 || (checked >= 5 && failures <= 1) { return k }
        }
        return nil
    }
}
