// 大株主 1 名の区分。有報の「大株主の状況」は名称・住所・株式数・割合だけで、区分の列は無い。
// 名称と住所の規則（決定論）で決める。意思決定モデルも辞書も使わない。
// どの規則にも当たらない株主は nil（呼び出し側は「その他」として扱う）。

import Foundation

public enum ShareholderCategory: String, Codable, Sendable, CaseIterable {
    /// 信託銀行・カストディ（信託口）。実質の株主は分からない。
    case trust
    /// 外国の名義（常任代理人つき・海外の住所）。
    case foreign
    case insurer
    case securities
    /// 銀行・信用金庫・協同組織の金融機関（信託銀行は `trust`）。
    case bank
    /// 従業員持株会・取引先持株会。
    case employeeStock = "employee_stock"
    /// 事業会社などの法人（上場企業に名寄せできた相手を含む）。
    case corporation
    case person
    /// 財団・組合・基金など。
    case other
}

public enum ShareholderCategoryRules {
    /// - Parameters:
    ///   - name: 有報の記載どおりの名称。
    ///   - address: 有報の記載どおりの住所（外国の株主は「海外の住所（日本の常任代理人の住所）」）。
    ///   - isListed: 上場企業に名寄せできたか。
    public static func classify(name: String, address: String?, isListed: Bool) -> ShareholderCategory? {
        let n = halfwidthASCII(name)
        if matches(n, "信託口|信託銀行|信託|カストディ|マスタートラスト") { return .trust }
        if matches(n, "常任代理人|ステート|ジェーピー|ザ バンク|バンク オブ|ノーザン|シティバンク") { return .foreign }
        if hasOverseasAddress(address) { return .foreign }
        // 住所が分からないときだけ、名前で外国を推す（日本語・㈱を含まず、英字が 4 字以上）。
        // 住所が日本なら、英字だけの社名（UNO-HD・KDDI など）でも国内の法人。
        if (address ?? "").isEmpty,
            !matches(n, #"[\p{Hiragana}\p{Katakana}\p{Han}㈱㈲]"#), matches(n, "[A-Za-z]{4,}")
        {
            return .foreign
        }
        if matches(n, #"生命|保険|共済|[（(]相[）)]"#) { return .insurer }
        if matches(n, "証券|證券|短資") { return .securities }
        if matches(n, "持株会") { return .employeeStock }
        if matches(n, "銀行|信用金庫|信金|労働金庫|信用組合|農林中央金庫|商工組合中央金庫") { return .bank }
        if matches(n, "財団|組合|基金|協会|機構") { return .other }
        if isListed { return .corporation }
        if matches(n, "㈱|㈲|株式会社|有限会社|合同会社|ホールディングス") { return .corporation }
        if looksLikePerson(name: n, address: address) { return .person }
        // 英字だけの社名（KDDI など）で住所が日本なら国内の法人。
        if !matches(n, #"[\p{Hiragana}\p{Katakana}\p{Han}]"#), matches(n, "[A-Za-z]{2,}") { return .corporation }
        return nil
    }

    /// 括弧の前（海外の住所）に日本の都道府県が無く、英字がある。
    static func hasOverseasAddress(_ address: String?) -> Bool {
        guard let address else { return false }
        let primary = halfwidthASCII(address).split(
            maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0 == "（" || $0 == "(" }
        ).first.map(String.init) ?? ""
        guard matches(primary, "[A-Za-z]{3,}") else { return false }
        return !matches(primary, "[都道府県市区町村]")
    }

    /// 個人は住所が市区町村までしか開示されない（番地・丁目・数字が無い）。名前は法人の目印が無く、短い。
    static func looksLikePerson(name: String, address: String?) -> Bool {
        guard name.count <= 10, !matches(name, "[A-Za-z0-9]") else { return false }
        guard let address, !address.isEmpty else {
            return matches(name, #"^[\p{Han}々ヶ]{1,4}[ 　][\p{Han}\p{Hiragana}\p{Katakana}]{1,4}$"#)
        }
        return !matches(address, #"[0-9０-９]|丁目|番地"#)
    }

    private static func halfwidthASCII(_ text: String) -> String {
        // 全角の英数記号と全角空白だけを半角にする（カタカナは変えない）。
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            if scalar.value == 0x3000 { return " " }
            return (0xFF01...0xFF5E).contains(scalar.value)
                ? Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar : scalar
        }))
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
