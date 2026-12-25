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
}
