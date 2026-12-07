// 関係（顧客・関係会社・出資先・大株主）抽出の検証。
// HTML 断片の単体テストと、実書類（キャッシュが無ければ SKIP）での形の確認。
// 期待値は実害が出た行・課題の Spec に挙がった行だけ（網羅的な golden にしない）。

import Foundation
import Testing

@testable import BlueTickerCore

private func realXbrlDir(_ docID: String) async -> URL? {
    await SmokeCacheSupport.ensureCached([docID])
    let dir = SmokeCacheSupport.cacheDir.appendingPathComponent("\(docID)_xbrl")
    guard FileManager.default.fileExists(atPath: dir.path) else {
        print("SKIP   \(docID): XBRL キャッシュなし")
        return nil
    }
    return dir
}

private func rows(_ result: CompanyRelationsExtractor.Result, section: String) -> [CompanyRelationDraft] {
    result.extraction.rows.filter { $0.section == section }
}

@Suite struct CompanyRelationsExtractorTests {
    // MARK: - 顧客表

    @Test func customerTableReadsNameAmountSegmentAndUnit() {
        let html = """
            <p>３．主要な顧客ごとの情報</p>
            <table>
            <tr><td></td><td></td><td>(単位：千円)</td></tr>
            <tr><td>顧客の名称又は氏名</td><td>売上高</td><td>関連するセグメント名</td></tr>
            <tr><td>株式会社エー</td><td>1,534,174</td><td>装置事業</td></tr>
            <tr><td>ＴＯＰＰＡＮ株式会社 (注)</td><td>667,154</td><td>装置事業</td></tr>
            <tr><td>合計</td><td>2,201,328</td><td></td></tr>
            </table>
            """
        let rows = CompanyRelationsExtractor.parseMainCustomers(html: html)
        #expect(rows.map(\.nameRaw) == ["株式会社エー", "ＴＯＰＰＡＮ株式会社"])
        #expect(rows.map(\.amountYen) == [1_534_174_000, 667_154_000])
        #expect(rows.allSatisfy { $0.segmentLabel == "装置事業" && $0.kind == relationKindCustomer })
    }

    @Test func customerTableKeepsOnlyCurrentPeriodWhenBothPeriodsInOneBlock() {
        let html = """
            <p>前連結会計年度（自 2024年4月1日 至 2025年3月31日）</p>
            <table><tr><td>相手先</td><td>売上高(百万円)</td></tr><tr><td>前期社</td><td>10</td></tr></table>
            <p>当連結会計年度（自 2025年4月1日 至 2026年3月31日）</p>
            <table><tr><td>相手先</td><td>売上高(百万円)</td></tr><tr><td>当期社</td><td>20</td></tr></table>
            """
        let rows = CompanyRelationsExtractor.parseMainCustomers(html: html)
        #expect(rows.map(\.nameRaw) == ["当期社"])
        #expect(rows.first?.amountYen == 20_000_000)
    }

    @Test func omissionSentenceIsOmittedNotUnextracted() {
        let html = "<p>外部顧客への売上高のうち、連結損益計算書の売上高の10％以上を占める相手先がないため、記載を省略しております。</p>"
        #expect(CompanyRelationsExtractor.parseMainCustomers(html: html).isEmpty)
        #expect(CompanyRelationsExtractor.omissionStatus(html) == relationSectionStatusOmitted)
    }

    // MARK: - 実書類

    @Test func showaShinkuMainCustomersCurrentPeriod() async {
        guard let dir = await realXbrlDir("S100YKGJ") else { return }
        let result = CompanyRelationsExtractor.extract(xbrlDir: dir)
        let customers = rows(result, section: relationSectionMainCustomers)
        #expect(customers.map(\.nameRaw) == ["Largan Precision Co.Ltd", "株式会社大真空", "三生電子株式会社"])
        #expect(customers.map(\.amountYen) == [2_060_814_000, 1_534_174_000, 1_373_043_000])
        #expect(customers.allSatisfy { $0.segmentLabel == "真空技術応用装置事業" })
        // 関係会社の状況（親会社・子会社）は抽出しない（廃止）。
        #expect(rows(result, section: relationSectionAffiliatedEntities).isEmpty)
        #expect(rows(result, section: relationSectionParentCompanyInfo).isEmpty)
    }

    @Test func tvAsahiMainCustomerDentsu() async {
        guard let dir = await realXbrlDir("S100YCD2") else { return }
        let customers = rows(CompanyRelationsExtractor.extract(xbrlDir: dir), section: relationSectionMainCustomers)
        #expect(customers.first?.nameRaw == "㈱電通")
        #expect(customers.first?.amountYen == 95_235_000_000)
    }

    @Test func toyotaMajorShareholdersAndNoPolicyHoldings() async {
        guard let dir = await realXbrlDir("S100Y8NY") else { return }
        let result = CompanyRelationsExtractor.extract(xbrlDir: dir)
        // 政策保有株式は廃止（抽出しない）。
        #expect(rows(result, section: relationSectionPolicyHoldings).isEmpty)
        let majors = rows(result, section: relationSectionMajorShareholders)
        #expect(majors.map(\.rank) == Array(1...10).map { Optional($0) })
        #expect(majors.first?.nameRaw == "日本マスタートラスト信託銀行㈱")
        #expect(majors.first?.shares == 1_667_971_000)
        #expect(majors.first?.ratio == 0.128)
        #expect(majors.allSatisfy { $0.address != nil })
        #expect(rows(result, section: relationSectionAffiliatedEntities).isEmpty)
    }
}

@Suite struct RelationCustomerRowspanTests {
    @Test func rowspanCustomerWithPerRowSegmentsIsOneRow() {
        let html = """
            <p>（単位：百万円）</p>
            <table>
            <tr><td>顧客の名称又は氏名</td><td>売上高</td><td>関連するセグメント名</td></tr>
            <tr><td rowspan="2">ＮＴＴ東日本㈱</td><td rowspan="2">91,494</td><td>Ａ</td></tr>
            <tr><td>Ｂ</td></tr>
            <tr><td>㈱ＮＴＴドコモ</td><td>36,147</td><td>Ａ</td></tr>
            </table>
            """
        let rows = CompanyRelationsExtractor.parseMainCustomers(html: html)
        #expect(rows.map(\.nameRaw) == ["ＮＴＴ東日本㈱", "㈱ＮＴＴドコモ"])
        #expect(rows.first?.segmentLabel == "Ａ、Ｂ")
        #expect(rows.first?.amountYen == 91_494_000_000)
        #expect(rows.map(\.position) == [0, 1])
    }
}
