// `shares` の公開契約 {code, doc_id, currency, history[]}（items は返さない）。格納済み2注記の読み取り結果からの組み立てを見る。
// 注記の抽出そのものは `RealXbrlStatementNotesTests` 側。

import Foundation
import Testing

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore
@testable import BlueTickerCore

private func perShareFound(docID: String) -> StatementNoteLoadResult {
    .found([
        "code": "6758",
        "doc_id": docID,
        "note_type": statementNoteTypePerShareInformation,
        "note": [
            "items": [
                ["tag": "eps", "label": "１株当たり当期純利益", "value": -54.7, "unit": "yen_per_share"],
                ["tag": "diluted_eps", "label": "潜在株式調整後１株当たり当期純利益", "value": -54.36,
                 "unit": "yen_per_share"],
                ["tag": "bps", "label": "１株当たり親会社株主持分", "value": 1374.32, "unit": "yen_per_share"],
            ]
        ] as [String: Any],
    ])
}

private func issuedFound(docID: String) -> StatementNoteLoadResult {
    .found([
        "code": "6758",
        "doc_id": docID,
        "note_type": statementNoteTypeIssuedSharesAndCapital,
        "note": [
            "as_of_period_end": ["issued_shares": 6_149_810_645.0] as [String: Any],
        ] as [String: Any],
    ])
}

private func foundBody(_ result: StatementNoteLoadResult) -> [String: Any]? {
    if case .found(let body) = result { return body }
    return nil
}

/// 最新年度（history の先頭）で値のあるキー（並びは名前順）。
private func keys(_ body: [String: Any]) -> [String] {
    let latest = (body["history"] as? [[String: Any]])?.first ?? [:]
    return latest.filter { $0.key != "years_ago" && !($0.value is NSNull) }.keys.sorted()
}

@Suite struct SharesComposeTests {
    @Test func bothNotesComposeOneDocument() throws {
        let result = composeShares(
            perShare: perShareFound(docID: "S100YE2C"), issuedShares: issuedFound(docID: "S100YE2C"))
        let body = try #require(foundBody(result))
        #expect(body["code"] as? String == "6758")
        #expect(body["doc_id"] as? String == "S100YE2C")
        #expect(keys(body) == ["bps", "diluted_eps", "eps", "issued_shares"])
        let latest = try #require((body["history"] as? [[String: Any]])?.first)
        #expect(latest["years_ago"] as? Int == 0)
        #expect(latest["issued_shares"] as? Double == 6_149_810_645)
        // items・資本金・推移の表・note_type は返さない
        #expect(body["items"] == nil)
        #expect(body["note"] == nil)
        #expect(body["note_type"] == nil)
    }

    @Test func issuedSharesFromAnotherDocumentIsNotMixed() throws {
        let result = composeShares(
            perShare: perShareFound(docID: "S100YE2C"), issuedShares: issuedFound(docID: "S100OLD1"))
        let body = try #require(foundBody(result))
        #expect(body["doc_id"] as? String == "S100YE2C")
        #expect(keys(body) == ["bps", "diluted_eps", "eps"])
    }

    @Test func issuedSharesAloneIsServed() throws {
        let result = composeShares(
            perShare: .notApplicable(reason: statementNoteNotApplicableNotFound),
            issuedShares: issuedFound(docID: "S100YE2C"))
        let body = try #require(foundBody(result))
        #expect(keys(body) == ["issued_shares"])
    }

    @Test func noValuesKeepsPerShareReason() {
        let result = composeShares(
            perShare: .notApplicable(reason: statementNotApplicableUSGAAP), issuedShares: .absent)
        guard case .notApplicable(let reason) = result else {
            Issue.record("expected notApplicable")
            return
        }
        #expect(reason == statementNotApplicableUSGAAP)
    }

    @Test func nothingStoredIsAbsent() {
        guard case .absent = composeShares(perShare: .absent, issuedShares: .absent) else {
            Issue.record("expected absent")
            return
        }
    }

    /// 旧版の推移の表の円単位だけが原因の要確認行は、発行済株式数（タグ）を止めない。
    @Test func legacyTableUnitWarningDoesNotWithholdShareCount() {
        let unit = legacyIssuedSharesUnitUnresolvedWarning
        #expect(isServableIssuedSharesForShares(needsReview: false, warnings: []))
        #expect(isServableIssuedSharesForShares(needsReview: true, warnings: [unit]))
        #expect(!isServableIssuedSharesForShares(needsReview: true, warnings: []))
        #expect(!isServableIssuedSharesForShares(needsReview: true, warnings: [unit, "other"]))
        #expect(!isPubliclyServableStatementNote(needsReview: true, warnings: [unit]))
    }

    private static func incomeLine(_ tag: String, _ value: Double, unit: String = "JPYPerShares") -> StatementLineItem {
        StatementLineItem(tag: tag, label: nil, value: value, unit: unit, order: nil)
    }

    /// 継続・非継続は同じ書類の格納済み statement から、基本的／希薄化後それぞれの直後に入る。
    // source: code=6758 fy_end=2026-03-31 doc_id=S100YE2C page=130 field=shares.continuing_eps
    @Test func continuingAndDiscontinuedFollowTheirParent() throws {
        let income = [
            Self.incomeLine("ContinuingOperationsBasicEarningsLossPerShareIFRS", 172.51),
            Self.incomeLine("DiscontinuedOperationsBasicEarningsLossPerShareIFRS", -227.21),
            Self.incomeLine("ContinuingOperationsDilutedEarningsLossPerShareIFRS", 171.44),
            Self.incomeLine("DiscontinuedOperationsDilutedEarningsLossPerShareIFRS", -225.8),
        ]
        let result = composeShares(
            perShare: perShareFound(docID: "S100YE2C"), issuedShares: issuedFound(docID: "S100YE2C"),
            incomeStatement: income)
        let body = try #require(foundBody(result))
        #expect(
            keys(body) == [
                "bps", "continuing_diluted_eps", "continuing_eps", "diluted_eps", "discontinued_diluted_eps",
                "discontinued_eps", "eps", "issued_shares",
            ])
        let latest = try #require((body["history"] as? [[String: Any]])?.first)
        #expect(latest["continuing_eps"] as? Double == 172.51)
        #expect(latest["discontinued_diluted_eps"] as? Double == -225.8)
        #expect(body["currency"] as? String == "JPY")
    }

    @Test func operationsSplitNeedsParentAndYen() throws {
        // 親（eps）が無ければ内訳だけを浮かせない。円以外の単位は混ぜない。
        let result = composeShares(
            perShare: .absent, issuedShares: issuedFound(docID: "S100YE2C"),
            incomeStatement: [Self.incomeLine("ContinuingOperationsBasicEarningsLossPerShareIFRS", 1)])
        #expect(keys(try #require(foundBody(result))) == ["issued_shares"])
        let usd = composeShares(
            perShare: perShareFound(docID: "S100YE2C"), issuedShares: .absent,
            incomeStatement: [
                Self.incomeLine("ContinuingOperationsBasicEarningsLossPerShareIFRS", 1, unit: "USDPerShares")
            ])
        #expect(keys(try #require(foundBody(usd))) == ["bps", "diluted_eps", "eps"])
    }

    /// 外貨建て開示の書類は損益計算書の通貨を currency に載せ、同じ通貨の1株当たり行だけ足す。
    // 三井海洋開発 6269（S100XU6C）は statement が USD / USDPerShares。値は合成。
    @Test func foreignCurrencyDocumentCarriesItsCurrency() throws {
        let result = composeShares(
            perShare: perShareFound(docID: "S100YE2C"), issuedShares: .absent,
            incomeStatement: [
                Self.incomeLine("RevenueIFRS", 4_581_232_000, unit: "USD"),
                Self.incomeLine("ContinuingOperationsBasicEarningsLossPerShareIFRS", 5.28, unit: "USDPerShares"),
            ])
        let body = try #require(foundBody(result))
        #expect(body["currency"] as? String == "USD")
        #expect(keys(body) == ["bps", "continuing_eps", "diluted_eps", "eps"])
    }

    @Test func historyIsPassedThroughAndLatestSharesAreExact() throws {
        var perShare = foundBody(perShareFound(docID: "S100YE2C")) ?? [:]
        var note = perShare["note"] as? [String: Any] ?? [:]
        note["per_share_history"] = [
            ["years_ago": 0, "eps": -54.7, "diluted_eps": -54.36, "issued_shares": 6_149_811_000.0],
            ["years_ago": 1, "eps": 10.0, "diluted_eps": NSNull(), "bps": 99.5, "continuing_eps": 11.0,
             "issued_shares": 6_100_000_000.0],
        ] as [[String: Any]]
        perShare["note"] = note
        let result = composeShares(
            perShare: .found(perShare), issuedShares: issuedFound(docID: "S100YE2C"))
        let body = try #require(foundBody(result))
        let history = try #require(body["history"] as? [[String: Any]])
        #expect(history.count == 2)
        #expect(history[0]["years_ago"] as? Int == 0)
        // 最新年度は【株式の総数等】の正確な値（千株丸めの推移表の値ではない）
        #expect(history[0]["issued_shares"] as? Double == 6_149_810_645)
        #expect(history[1]["eps"] as? Double == 10.0)
        #expect(history[1]["diluted_eps"] is NSNull)
        #expect(history[1]["bps"] as? Double == 99.5)
        #expect(history[1]["continuing_eps"] as? Double == 11.0)
        #expect(history[1]["issued_shares"] as? Double == 6_100_000_000)
    }

    /// 推移を取り込む前の格納行は、個別の値から最新年度1件の history を作る。
    @Test func legacyRowWithoutHistoryGivesOnePointFromItems() throws {
        let result = composeShares(
            perShare: perShareFound(docID: "S100YE2C"), issuedShares: issuedFound(docID: "S100YE2C"))
        let body = try #require(foundBody(result))
        let history = try #require(body["history"] as? [[String: Any]])
        #expect(history.count == 1)
        #expect(history[0]["years_ago"] as? Int == 0)
        #expect(history[0]["eps"] as? Double == -54.7)
        #expect(history[0]["bps"] as? Double == 1374.32)
    }
}
