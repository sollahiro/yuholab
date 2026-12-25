// 格納済みの数字を空白で上書きしない守り（財務 company_financials）。
//
// 書き込む直前に、格納行と新しい結果を年度（fy_end）ごと・項目ごとに比べる。
// - 数字 → 空白: 格納済みの値を残し、要確認として記録する（`--allow-blank` で指定した項目は空白にしてよい）。
// - 数字 → 別の数字: 新しい値を書き、前の値を記録する。
// - 空白 → 数字、変わらない: そのまま。
// 記録は構造化ログと、ローカルのJSONL（DBには置かない。公開用の転送量を使わない）。
// 設計と運用は .agents/skills/production-ingest/SKILL.md「空白で上書きしない守り」。

import Foundation

/// 空白にしてよい項目の指定（`--allow-blank`）。
public struct BlankGuardPolicy: Sendable, Equatable {
    public var allowAll: Bool
    public var allowedKeys: Set<String>

    public init(allowAll: Bool = false, allowedKeys: Set<String> = []) {
        self.allowAll = allowAll
        self.allowedKeys = allowedKeys
    }

    /// 何も許さない（既定）。
    public static let strict = BlankGuardPolicy()

    public func allows(_ key: String) -> Bool { allowAll || allowedKeys.contains(key) }
}

/// 有利子負債を変えると一緒に変わる項目の別名（`--allow-blank ibd`）。
public let blankGuardAliases: [String: [String]] = [
    "ibd": ["interest_bearing_debt", "net_cash", "net_de", "roic", "invested_capital_turnover"]
]

/// `--allow-blank` の値（`all` または財務の項目名・別名のカンマ区切り）を解釈する。知らない名前があれば nil。
public func parseBlankGuardPolicy(_ csv: String?) -> BlankGuardPolicy? {
    guard let csv else { return .strict }
    let known = Set(FinancialsYear.CodingKeys.allCases.map(\.rawValue))
    var policy = BlankGuardPolicy()
    var any = false
    for token in csv.split(separator: ",") {
        let value = token.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { continue }
        any = true
        if value == "all" {
            policy.allowAll = true
        } else if let group = blankGuardAliases[value] {
            policy.allowedKeys.formUnion(group)
        } else if known.contains(value) {
            policy.allowedKeys.insert(value)
        } else {
            return nil
        }
    }
    return any ? policy : nil
}

public struct BlankGuardEntry: Sendable, Equatable {
    public let fyEnd: String
    public let key: String
    public let previous: Double
    /// 変わった後の値。空白にした（または空白にしかけて残した）ときは nil。
    public let new: Double?
}

public struct BlankGuardResult: Sendable {
    public var response: FinancialsResponse
    /// 空白で上書きされそうだったので格納値を残した項目。
    public var held: [BlankGuardEntry] = []
    /// 空白にしてよいと指定されて空白にした項目。
    public var allowedBlanks: [BlankGuardEntry] = []
    /// 別の数字へ変わった項目。
    public var changed: [BlankGuardEntry] = []

    public init(response: FinancialsResponse) { self.response = response }
}

private func jsonNumber(_ value: Any?) -> Double? {
    // 財務の年度の値は数字か文字列。真偽値は持たない。
    guard let number = value as? NSNumber else { return nil }
    return number.doubleValue
}

private func isBlank(_ value: Any?) -> Bool { value == nil || value is NSNull }

/// 互いに計算で結びつく項目。どれかが空白で残されたら、同じ組の項目はまとめて格納値を残す。
/// 例: 有利子負債が空白で残ったら、新しい現金で計算したネットキャッシュ・ネットD/E・ROIC は書かない。
/// 入力の項目（現金・総資産など）は組に入れず、新しい値のまま書く。
let blankGuardDependencyGroups: [Set<String>] = [
    ["interest_bearing_debt", "net_cash", "net_de", "roic", "invested_capital_turnover"],
    [
        "operating_profit", "operating_margin", "nopat", "nopat_margin", "roic", "invested_capital_turnover",
        "business_profit", "business_profit_margin", "business_profit_change", "sales_change_impact",
        "gross_margin_change_impact", "sga_change_impact",
    ],
    ["gross_profit", "gross_profit_margin", "sga", "gross_margin_change_impact", "sga_change_impact"],
    ["roe", "net_margin", "asset_turnover", "financial_leverage"],
    ["accounts_receivable", "inventory", "accounts_payable", "working_capital", "dso", "dio", "dpo", "ccc"],
]

/// `blanked` と同じ組にある項目（連鎖して同じ組になるものを含む）を返す。
func blankGuardClosure(of blanked: Set<String>) -> Set<String> {
    var result = blanked
    var changed = true
    while changed {
        changed = false
        for group in blankGuardDependencyGroups where !group.isDisjoint(with: result) && !group.isSubset(of: result) {
            result.formUnion(group)
            changed = true
        }
    }
    return result
}

/// `computed` の各年度を、同じ fy_end の格納年度と比べて、空白で上書きされる数字を戻す。
/// 年度の追加・脱落（保持窓のずれ）は対象外。上期の項目（h1_*）は別の取り込みが持つので比べない。
public func guardAgainstBlanking(
    stored: FinancialsResponse?, computed: FinancialsResponse, policy: BlankGuardPolicy
) -> BlankGuardResult {
    var result = BlankGuardResult(response: computed)
    guard let stored, !stored.years.isEmpty else { return result }
    var storedByFy: [String: FinancialsYear] = [:]
    for year in stored.years {
        if let fy = year.fyEnd, storedByFy[fy] == nil { storedByFy[fy] = year }
    }
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    for index in computed.years.indices {
        guard let fy = computed.years[index].fyEnd, let old = storedByFy[fy],
            let oldData = try? encoder.encode(old), let newData = try? encoder.encode(computed.years[index]),
            let oldDict = try? JSONSerialization.jsonObject(with: oldData) as? [String: Any],
            var newDict = try? JSONSerialization.jsonObject(with: newData) as? [String: Any]
        else { continue }
        // 1) 空白になる数字（空白にしてよいと指定されていない項目）。
        var blanked = Set<String>()
        for (key, oldValue) in oldDict where !key.hasPrefix("h1_") && jsonNumber(oldValue) != nil {
            if isBlank(newDict[key]), !policy.allows(key) { blanked.insert(key) }
        }
        // 2) 空白になる項目から計算する項目を一緒に残す（古い値と新しい値が混ざった計算結果を保存しない）。
        let hold = blankGuardClosure(of: blanked)
        var restored = false
        for (key, oldValue) in oldDict.sorted(by: { $0.key < $1.key }) {
            guard !key.hasPrefix("h1_"), let previous = jsonNumber(oldValue) else { continue }
            let newValue = newDict[key]
            if hold.contains(key) && !policy.allows(key) {
                let now = jsonNumber(newValue)
                if isBlank(newValue) || now != previous {
                    newDict[key] = oldValue
                    restored = true
                    result.held.append(BlankGuardEntry(fyEnd: fy, key: key, previous: previous, new: now))
                }
            } else if isBlank(newValue) {
                result.allowedBlanks.append(
                    BlankGuardEntry(fyEnd: fy, key: key, previous: previous, new: nil))
            } else if let now = jsonNumber(newValue), now != previous {
                result.changed.append(BlankGuardEntry(fyEnd: fy, key: key, previous: previous, new: now))
            }
        }
        if restored, let data = try? JSONSerialization.data(withJSONObject: newDict),
            let year = try? decoder.decode(FinancialsYear.self, from: data)
        {
            result.response.years[index] = year
        }
    }
    return result
}

