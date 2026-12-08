// 関係（大株主）抽出の検証。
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
    // MARK: - 実書類

    @Test func showaShinkuHasOnlyMajorShareholders() async {
        guard let dir = await realXbrlDir("S100YKGJ") else { return }
        let result = CompanyRelationsExtractor.extract(xbrlDir: dir)
        // 主要な顧客・関係会社の状況（親会社・子会社）は抽出しない（廃止）。
        #expect(result.extraction.rows.allSatisfy { $0.section == relationSectionMajorShareholders })
        #expect(!rows(result, section: relationSectionMajorShareholders).isEmpty)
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
