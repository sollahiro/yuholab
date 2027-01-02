import Foundation
import Testing

@testable import BltCore

/// mapEdinetDocumentRecords の仕様: seed 種別フィルタ・外国法人・組合除外・docID 重複排除・日付正規化・空文字 nil 化。
@Suite struct EdinetDocumentRecordMappingTests {
    private func doc(
        _ docID: String, docType: String, edinet: String = "E00001",
        sec: String? = "72030", periodEnd: String? = "2025-03-31",
        ordinance: String? = Api.ordinanceCompanyDisclosure
    ) -> [String: Any] {
        var d: [String: Any] = [
            "docID": docID,
            "docTypeCode": docType,
            "edinetCode": edinet,
            "filerName": "テスト株式会社",
            "submitDateTime": "2025-06-20 09:00",
        ]
        if let sec { d["secCode"] = sec }
        if let periodEnd { d["periodEnd"] = periodEnd }
        if let ordinance { d["ordinanceCode"] = ordinance }
        return d
    }

    @Test func dropsNonCompanyDisclosureOrdinance() {
        let docs = [
            doc("S-010", docType: "120"),
            doc("S-030", docType: "120", ordinance: "030"),  // 特定有価証券（投信等）: 除外
            doc("S-NONE", docType: "120", ordinance: nil),  // 府令不明: 残す
        ]
        #expect(mapEdinetDocumentRecords(docs).map(\.docID) == ["S-010", "S-NONE"])
    }

    @Test func keepsOnlySeedDocTypes() {
        let docs = [
            doc("S1", docType: "120"),  // 有報: 採用
            doc("S2", docType: "350"),  // 大量保有報告書: 除外
            doc("S3", docType: "160"),  // 半期: 採用
        ]
        let ids = mapEdinetDocumentRecords(docs).map(\.docID)
        #expect(ids == ["S1", "S3"])
    }

    @Test func deduplicatesByDocID() {
        let docs = [doc("S1", docType: "120"), doc("S1", docType: "120")]
        #expect(mapEdinetDocumentRecords(docs).count == 1)
    }

    @Test func normalizesPeriodDateAndDropsEmptyStrings() throws {
        let docs = [doc("S1", docType: "120", sec: "  ", periodEnd: "20250331")]
        let record = try #require(mapEdinetDocumentRecords(docs).first)
        #expect(record.periodEnd == "2025-03-31")  // YYYYMMDD → YYYY-MM-DD
        #expect(record.secCode == nil)  // 空白のみ → nil
    }

    @Test func skipsEntriesWithoutDocID() {
        let docs = [["docTypeCode": "120", "edinetCode": "E1"] as [String: Any]]
        #expect(mapEdinetDocumentRecords(docs).isEmpty)
    }

    @Test func dropsForeignFilerWhenExcluded() {
        let docs = [
            doc("S-DOMESTIC", docType: "120", sec: "72030"),
            doc("S-FOREIGN", docType: "120", sec: "17730"),
            doc("S-FOREIGN-HALF", docType: "160", sec: "76990"),
        ]
        let ids = mapEdinetDocumentRecords(docs, excludedCodes: ["1773", "7699"]).map(\.docID)
        #expect(ids == ["S-DOMESTIC"])
    }

    @Test func keepsForeignFilerWhenNotExcluded() {
        let docs = [doc("S-FOREIGN", docType: "120", sec: "17730")]
        #expect(mapEdinetDocumentRecords(docs).map(\.docID) == ["S-FOREIGN"])
        #expect(
            mapEdinetDocumentRecords(docs, excludedCodes: ["6501"]).map(\.docID) == ["S-FOREIGN"])
    }

    @Test func shouldStoreEdinetDocumentForSyncUsesListedTickerCode() {
        #expect(shouldStoreEdinetDocumentForSync(secCode: "72030", excludedCodes: ["1773"]))
        #expect(!shouldStoreEdinetDocumentForSync(secCode: "17730", excludedCodes: ["1773"]))
        #expect(shouldStoreEdinetDocumentForSync(secCode: "17731", excludedCodes: ["1773"]))
        #expect(shouldStoreEdinetDocumentForSync(secCode: nil, excludedCodes: ["1773"]))
        #expect(shouldStoreEdinetDocumentForSync(secCode: "17730", excludedCodes: []))
    }

    @Test func fillsMissingSecCodeFromListedEdinetMap() throws {
        let docs = [doc("S100Y5S8", docType: "120", edinet: "E41361", sec: nil)]
        let record = try #require(
            mapEdinetDocumentRecords(docs, listedSecCodeByEdinetCode: ["E41361": "542A0"]).first)
        #expect(record.secCode == "542A0")
        #expect(record.edinetCode == "E41361")
    }

    @Test func doesNotOverrideNonEmptySecCodeWithEdinetMap() throws {
        let docs = [doc("S1", docType: "120", edinet: "E41361", sec: "72030")]
        let record = try #require(
            mapEdinetDocumentRecords(docs, listedSecCodeByEdinetCode: ["E41361": "542A0"]).first)
        #expect(record.secCode == "72030")
    }

    @Test func leavesSecCodeNilWhenEdinetMapMisses() throws {
        let docs = [doc("S1", docType: "120", edinet: "E41361", sec: nil)]
        let record = try #require(mapEdinetDocumentRecords(docs).first)
        #expect(record.secCode == nil)
    }

    @Test func storesParentDocIDForAmendments() throws {
        var d = doc("S100WRZH", docType: "130")
        d["parentDocID"] = "S100W0S7"
        d["docDescription"] = "訂正有価証券報告書－第23期(2024/04/01－2025/03/31)"
        let record = try #require(mapEdinetDocumentRecords([d]).first)
        #expect(record.parentDocID == "S100W0S7")
        #expect(record.docTypeCode == "130")
    }

    @Test func annualReportParentDocIDIsNilWhenAbsent() throws {
        let record = try #require(mapEdinetDocumentRecords([doc("S1", docType: "120")]).first)
        #expect(record.parentDocID == nil)
    }
}
