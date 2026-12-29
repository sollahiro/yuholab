import Foundation
import Testing

@testable import BlueTickerCore

/// 上期（H1）の売上高・営業利益・純利益の抽出と、書類ごとの格納行への付与。
@Suite struct FirstHalfIncomeResolverTests {
    // MARK: - 抽出

    /// 半期報告書(160): 当期の上期累計（InterimDuration）だけを読み、前年同期は読まない。
    @Test func halfYearReportReadsInterimDurationOnly() {
        let tags: XbrlTagElements = [
            "NetSales": ["InterimDuration": 600_000_000, "Prior1InterimDuration": 550_000_000],
            "ProfitLossAttributableToOwnersOfParent": [
                "InterimDuration": 40_000_000, "Prior1InterimDuration": 35_000_000,
            ],
            "Assets": ["InterimInstant": 2_000_000_000],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values.sales == 600_000_000)
        #expect(values.netProfit == 40_000_000)
    }

    /// 第2四半期報告書(140): 6か月累計（CurrentYTDDuration）を読み、第2四半期の3か月は読まない。
    @Test func quarterlyReportReadsYearToDateNotQuarter() {
        let tags: XbrlTagElements = [
            "RevenueIFRS": [
                "CurrentYTDDuration": 18_000_000_000, "CurrentQuarterDuration": 9_500_000_000,
                "Prior1YTDDuration": 17_000_000_000,
            ],
            "ProfitLossAttributableToOwnersOfParentIFRS": [
                "CurrentYTDDuration": 1_200_000_000, "CurrentQuarterDuration": 700_000_000,
            ],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "140")
        #expect(values.sales == 18_000_000_000)
        #expect(values.netProfit == 1_200_000_000)
    }

    /// 当期の値が無いタグは前年同期へ落ちない（前年の値を今期の上期として出さない）。
    @Test func priorPeriodIsNeverUsedAsFallback() {
        let tags: XbrlTagElements = [
            "NetSales": ["Prior1InterimDuration": 550_000_000],
            "ProfitLossAttributableToOwnersOfParent": ["Prior1InterimDuration": 35_000_000],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values == .init(sales: nil, netProfit: nil))
    }

    /// 純損失（マイナス）もそのまま返す。US-GAAP は経営指標等の要約タグ。
    @Test func usGaapSummaryTagsAndNegativeProfit() {
        let tags: XbrlTagElements = [
            "RevenuesUSGAAPSummaryOfBusinessResults": ["CurrentYTDDuration": 5_000_000_000],
            "NetIncomeLossAttributableToOwnersOfParentUSGAAPSummaryOfBusinessResults": [
                "CurrentYTDDuration": -300_000_000,
            ],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "140")
        #expect(values.sales == 5_000_000_000)
        #expect(values.netProfit == -300_000_000)
    }

    /// 営業利益: 直接タグの上期累計を読む。前年同期・3か月は読まない。
    @Test func operatingProfitReadsCurrentInterimOnly() {
        let tags: XbrlTagElements = [
            "NetSales": ["InterimDuration": 600_000_000],
            "OperatingIncome": ["InterimDuration": 55_000_000, "Prior1InterimDuration": 50_000_000],
            "ProfitLossAttributableToOwnersOfParent": ["InterimDuration": 40_000_000],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values == .init(sales: 600_000_000, operatingProfit: 55_000_000, netProfit: 40_000_000))

        let quarterly: XbrlTagElements = [
            "OperatingProfitLossIFRS": [
                "CurrentYTDDuration": -1_500_000_000, "CurrentQuarterDuration": -900_000_000,
            ],
        ]
        #expect(
            FirstHalfIncomeResolver.resolve(tagElements: quarterly, docTypeCode: "140").operatingProfit
                == -1_500_000_000)
    }

    /// 営業利益の行が無く経常利益しか無い会社（銀行など）は、経常利益を営業利益として読まない。
    @Test func operatingProfitDoesNotFallBackToOrdinaryIncome() {
        let tags: XbrlTagElements = [
            "OrdinaryIncome": ["InterimDuration": 90_000_000],
            "ProfitLossAttributableToOwnersOfParent": ["InterimDuration": 60_000_000],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values.operatingProfit == nil)
        #expect(values.netProfit == 60_000_000)
    }

    /// 連結の無い会社は単体（_NonConsolidatedMember）の上期累計を読む。
    @Test func nonConsolidatedOnlyFilerUsesNonConsolidatedMember() {
        let tags: XbrlTagElements = [
            "NetSales": [
                "InterimDuration_NonConsolidatedMember": 300_000_000,
                "Prior1InterimDuration_NonConsolidatedMember": 280_000_000,
            ],
            "ProfitLoss": ["InterimDuration_NonConsolidatedMember": 20_000_000],
        ]
        let elements = FirstHalfIncomeResolver.currentPeriodElements(tags, docTypeCode: "160")
        #expect(elements["NetSales"] == ["CurrentYearDuration_NonConsolidatedMember": 300_000_000])
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values.sales == 300_000_000)
    }

    // MARK: - 書類ごとの付与

    private func response(_ years: [[String: Any]], latest: [String: Any]? = nil) throws -> FinancialsResponse {
        var dict: [String: Any] = [
            "schema_version": 5, "code": "7201", "name": "", "sector": "", "market": "",
            "currency": "JPY", "unit": "百万円", "years": years,
        ]
        if let latest { dict["latest_h1"] = latest }
        return try JSONDecoder().decode(
            FinancialsResponse.self, from: JSONSerialization.data(withJSONObject: dict))
    }

    private func filing(
        _ docID: String, type: String = "160", start: String?, end: String?,
        submit: String = "2025-11-10 15:00", description: String = "半期報告書－第127期(2025/04/01－2026/03/31)"
    ) -> FirstHalfFiling {
        FirstHalfFiling(
            docID: docID, docTypeCode: type, periodStart: start, periodEnd: end,
            submitDateTime: submit, docDescription: description)
    }

    /// 12 か月の年度と翌年度に、まだ読んでいない上期の書類を選ぶ。読んだ書類の年度は外す。
    @Test func targetsPickUnreadFilingsForStoredYearsAndNextYear() {
        let stored = StoredFirstHalfState(
            years: [
                .init(fyEnd: "2025-03-31", h1DocID: nil),
                .init(fyEnd: "2024-03-31", h1DocID: "Q24"),
                .init(fyEnd: "2023-03-31", h1DocID: nil),
            ],
            latestDocID: nil)
        let starts = [
            "2025-03-31": "2024-04-01", "2024-03-31": "2023-04-01", "2023-03-31": "2022-04-01",
        ]
        let filings = [
            // 翌年度（2026-03 期）の半期報告書。period_end は通期期末。
            filing("H26", start: "2025-04-01", end: "2026-03-31"),
            // 2025-03 期の半期報告書。period_end が上期末の揺れ。
            filing("H25", start: "2024-04-01", end: "2024-09-30", submit: "2024-11-12 15:00"),
            // 2024-03 期の第2四半期報告書は読み済み。
            filing(
                "Q24", type: "140", start: "2023-04-01", end: "2023-09-30",
                description: "四半期報告書－第125期第2四半期(2023/07/01－2023/09/30)"),
            // 2023-03 期は第1四半期しかない（対象外）。
            filing(
                "Q23Q1", type: "140", start: "2022-04-01", end: "2022-06-30",
                description: "四半期報告書－第124期第1四半期(2022/04/01－2022/06/30)"),
        ]
        let targets = firstHalfTargets(stored: stored, annualPeriodStarts: starts, filings: filings)
        #expect(targets.map(\.filing.docID) == ["H25", "H26"])
        #expect(targets.map(\.fyEnd) == ["2025-03-31", "2026-03-31"])
        #expect(targets.map(\.isLatest) == [false, true])

        // 翌年度の書類を読み済みなら、同じ書類は選ばない。
        let read = StoredFirstHalfState(years: stored.years, latestDocID: "H26")
        #expect(firstHalfTargets(stored: read, annualPeriodStarts: starts, filings: filings)
            .map(\.filing.docID) == ["H25"])
    }

    /// 三菱商事など、概要が回次のない素の「四半期報告書」の会社: period_end が上期末のものだけ上期として選ぶ。
    @Test func targetsAcceptBareQuarterlyDescriptionAtHalfEnd() {
        let stored = StoredFirstHalfState(
            years: [.init(fyEnd: "2024-03-31", h1DocID: nil)], latestDocID: nil)
        let starts = ["2024-03-31": "2023-04-01"]
        let filings = [
            filing("Q1", type: "140", start: "2023-04-01", end: "2023-06-30", description: "四半期報告書"),
            filing(
                "Q2", type: "140", start: "2023-07-01", end: "2023-09-30",
                submit: "2023-11-13 14:12", description: "四半期報告書"),
            filing("Q3", type: "140", start: "2023-10-01", end: "2023-12-31", description: "四半期報告書"),
        ]
        let targets = firstHalfTargets(stored: stored, annualPeriodStarts: starts, filings: filings)
        #expect(targets.map(\.filing.docID) == ["Q2"])
        #expect(isSecondQuarterDescription("四半期報告書"))
        #expect(!isSecondQuarterDescription("四半期報告書－第125期第1四半期(2022/04/01－2022/06/30)"))
    }

    /// 決算期変更の年（12 か月でない）、期首の分からない年、訂正は選ばない。同じ年度は提出の新しい方。
    @Test func targetsSkipIrregularYearsAndAmendments() {
        let stored = StoredFirstHalfState(
            years: [
                .init(fyEnd: "2025-12-31", h1DocID: nil),
                .init(fyEnd: "2024-12-31", h1DocID: nil),
                .init(fyEnd: "2023-12-31", h1DocID: nil),
            ],
            latestDocID: nil)
        let starts = ["2025-12-31": "2025-04-01", "2024-12-31": "2024-01-01"]
        let filings = [
            filing("A", start: "2025-04-01", end: "2025-12-31"),
            filing("B1", start: "2024-01-01", end: "2024-12-31", submit: "2024-08-10 09:00"),
            filing("B2", start: "2024-01-01", end: "2024-06-30", submit: "2024-08-14 09:00"),
            filing(
                "B3", start: "2024-01-01", end: "2024-12-31", submit: "2024-09-01 09:00",
                description: "訂正半期報告書"),
            filing("C", start: "2023-01-01", end: "2023-12-31"),
        ]
        let targets = firstHalfTargets(stored: stored, annualPeriodStarts: starts, filings: filings)
        #expect(targets.map(\.filing.docID) == ["B2"])
    }

    /// 年度へは通期以下の売上高だけ、封筒へは最新の通期より後の年度だけ足す。読めなくても書類は記録する。
    @Test func applyFirstHalfPatchesOnlyFirstHalfFields() throws {
        var resp = try response([
            ["fy_end": "2025-03-31", "sales": 12_633.0, "net_profit": -6_708.0, "doc_id": "Y25"],
            ["fy_end": "2024-03-31", "sales": 700.0, "net_profit": 30.0],
        ])
        let h25 = FirstHalfTarget(
            fyEnd: "2025-03-31", isLatest: false,
            filing: filing("H25", start: "2024-04-01", end: "2025-03-31"))
        resp.applyFirstHalf(h25, sales: 5_982_000_000, netProfit: 19_000_000)
        #expect(resp.years[0].h1Sales == 5_982)
        #expect(resp.years[0].h1NetProfit == 19)
        #expect(resp.years[0].h1DocId == "H25")
        #expect(resp.years[0].sales == 12_633)
        #expect(resp.years[0].docId == "Y25")

        #expect(resp.years[0].h1OperatingProfit == nil)  // 営業利益を渡さない読み取りは null

        let h24 = FirstHalfTarget(
            fyEnd: "2024-03-31", isLatest: false,
            filing: filing("H24", start: "2023-04-01", end: "2024-03-31"))
        resp.applyFirstHalf(h24, sales: 900_000_000, netProfit: 10_000_000)
        #expect(resp.years[1].h1Sales == nil)
        #expect(resp.years[1].h1NetProfit == 10)

        let h26 = FirstHalfTarget(
            fyEnd: "2026-03-31", isLatest: true,
            filing: filing("H26", start: "2025-04-01", end: "2026-03-31"))
        resp.applyFirstHalf(h26, sales: nil, netProfit: nil)
        #expect(resp.latestFirstHalf == FirstHalfIncome(fyEnd: "2026-03-31", docID: "H26", sales: nil, netProfit: nil))
        #expect(resp.jsonObject()["latest_h1"] is NSNull)
        #expect(resp.firstHalfState.latestDocID == "H26")
        resp.applyFirstHalf(h26, sales: 5_578_000_000, netProfit: -2_219_000_000)
        #expect(resp.latestFirstHalf?.sales == 5_578)

        // 最新の通期以前の年度は封筒に置かない。
        let stale = FirstHalfTarget(
            fyEnd: "2025-03-31", isLatest: true,
            filing: filing("X", start: "2024-04-01", end: "2025-03-31"))
        resp.applyFirstHalf(stale, sales: 1, netProfit: 1)
        #expect(resp.latestFirstHalf?.docID == "H26")
    }

    /// 通期と違う通貨の書類（6269 の円建て第2四半期 × ドル建て通期）は金額を付けず、書類だけ記録する。
    @Test func applyFirstHalfDropsAmountsInAnotherCurrency() throws {
        var resp = try response([
            ["fy_end": "2021-12-31", "sales": 3_899.0, "net_profit": -363.0, "currency": "USD"]
        ])
        let h21 = FirstHalfTarget(
            fyEnd: "2021-12-31", isLatest: false,
            filing: filing("H21", start: "2021-01-01", end: "2021-12-31"))
        resp.applyFirstHalf(h21, sales: 228_100_000_000, netProfit: 1_322_000_000, currency: "JPY")
        #expect(resp.years[0].h1Sales == nil)
        #expect(resp.years[0].h1NetProfit == nil)
        #expect(resp.years[0].h1DocId == "H21")
        resp.applyFirstHalf(h21, sales: 2_000_000_000, netProfit: 55_000_000, currency: "USD")
        #expect(resp.years[0].h1Sales == 2_000)
        #expect(resp.years[0].h1NetProfit == 55)
    }

    /// 上期の営業利益は、通期の営業利益が「営業利益」の年度（ラベル未記録を含む）だけに付ける。
    /// 銀行の業務純益・経常利益・事業利益の年度は、通期と定義がそろわないので null。
    @Test func applyFirstHalfKeepsOperatingProfitOnlyWhenFullYearIsOperatingProfit() throws {
        var resp = try response([
            ["fy_end": "2025-03-31", "sales": 12_633.0, "operating_profit": 698.0, "op_label": "営業利益"],
            ["fy_end": "2024-03-31", "sales": 700.0, "operating_profit": 80.0],
            ["fy_end": "2023-03-31", "sales": 650.0, "operating_profit": 70.0, "op_label": "業務純益"],
            ["fy_end": "2022-03-31", "sales": 600.0],
        ])
        func target(_ fyEnd: String, _ docID: String, latest: Bool = false) -> FirstHalfTarget {
            FirstHalfTarget(
                fyEnd: fyEnd, isLatest: latest, filing: filing(docID, start: nil, end: fyEnd))
        }
        resp.applyFirstHalf(
            target("2025-03-31", "H25"), sales: 5_982_000_000, operatingProfit: 32_900_000_000,
            netProfit: 19_000_000)
        resp.applyFirstHalf(
            target("2024-03-31", "H24"), sales: 300_000_000, operatingProfit: -5_000_000, netProfit: nil)
        resp.applyFirstHalf(
            target("2023-03-31", "H23"), sales: 300_000_000, operatingProfit: 30_000_000, netProfit: nil)
        resp.applyFirstHalf(
            target("2022-03-31", "H22"), sales: 300_000_000, operatingProfit: 30_000_000, netProfit: nil)
        #expect(resp.years.map(\.h1OperatingProfit) == [32_900, -5, nil, nil])
        #expect(resp.years.map(\.h1DocId) == ["H25", "H24", "H23", "H22"])

        // 封筒は最新の通期（2025-03 期）の営業利益で判断する。
        resp.applyFirstHalf(
            target("2026-03-31", "H26", latest: true), sales: 5_578_000_000,
            operatingProfit: -27_700_000_000, netProfit: -2_219_000_000)
        #expect(resp.latestFirstHalf?.operatingProfit == -27_700)
        let latest = try #require(resp.jsonObject()["latest_h1"] as? [String: Any])
        #expect(latest["operating_profit"] as? Double == -27_700_000_000)
        let units = try #require(resp.jsonObject()["units"] as? [String: String])
        #expect(units["h1_operating_profit"] == "currency_amount")
        let year = try #require((resp.jsonObject()["years"] as? [[String: Any]])?.first)
        #expect(year["h1_operating_profit"] as? Double == 32_900_000_000)

        // 営業利益だけ読めた書類も封筒に出す。
        var onlyOP = try response([["fy_end": "2025-03-31", "operating_profit": 10.0]])
        onlyOP.applyFirstHalf(
            target("2026-03-31", "H26", latest: true), sales: nil, operatingProfit: 4_000_000,
            netProfit: nil)
        #expect(onlyOP.jsonObject()["latest_h1"] is [String: Any])
    }

    /// 通期の組み直しは上期の営業利益も引き継ぐ。組み直した年度の営業利益が別の定義になれば外す。
    @Test func carryOverKeepsOperatingProfitWhileDefinitionMatches() throws {
        let stored = try response(
            [
                ["fy_end": "2025-03-31", "operating_profit": 698.0, "h1_operating_profit": 3_290.0, "h1_doc_id": "H25"],
                ["fy_end": "2024-03-31", "operating_profit": 80.0, "h1_operating_profit": 40.0, "h1_doc_id": "H24"],
            ],
            latest: ["fy_end": "2026-03-31", "doc_id": "H26", "operating_profit": -2_770.0])
        var same = try response([
            ["fy_end": "2025-03-31", "operating_profit": 698.0, "op_label": "営業利益"],
            ["fy_end": "2024-03-31", "operating_profit": 75.0, "op_label": "事業利益"],
        ])
        same.carryOverFirstHalf(from: stored)
        #expect(same.years.map(\.h1OperatingProfit) == [3_290, nil])
        #expect(same.latestFirstHalf?.operatingProfit == -2_770)

        var next = try response([
            ["fy_end": "2026-03-31", "operating_profit": -4_000.0],
            ["fy_end": "2025-03-31", "operating_profit": 698.0],
        ])
        next.carryOverFirstHalf(from: stored)
        #expect(next.years.map(\.h1OperatingProfit) == [-2_770, 3_290])
    }

    /// 通期の組み直しは、同じ fy_end の上期と、なお新しい年度の latest_h1 だけを引き継ぐ。
    @Test func carryOverKeepsFirstHalfAcrossAnnualRebuild() throws {
        let stored = try response(
            [
                ["fy_end": "2025-03-31", "sales": 12_633.0, "h1_sales": 5_982.0, "h1_net_profit": 19.0, "h1_doc_id": "H25"],
                ["fy_end": "2024-03-31", "sales": 12_685.0, "h1_sales": 6_177.0, "h1_net_profit": 286.0, "h1_doc_id": "H24"],
            ],
            latest: ["fy_end": "2026-03-31", "doc_id": "H26", "sales": 5_578.0, "net_profit": -2_219.0])

        // 同じ年度で組み直し: 上期も latest_h1 も残る。
        var same = try response([
            ["fy_end": "2025-03-31", "sales": 12_633.0],
            ["fy_end": "2024-03-31", "sales": 6_000.0],
        ])
        same.carryOverFirstHalf(from: stored)
        #expect(same.years[0].h1DocId == "H25")
        #expect(same.years[0].h1Sales == 5_982)
        #expect(same.years[1].h1Sales == nil)  // 通期売上を超える上期売上は外す
        #expect(same.years[1].h1NetProfit == 286)
        #expect(same.latestFirstHalf?.docID == "H26")

        // 新しい有報で 2026-03 期が通期になった: latest_h1 はその年度の上期へ移る（読み直さない）。
        var next = try response([
            ["fy_end": "2026-03-31", "sales": 12_000.0],
            ["fy_end": "2025-03-31", "sales": 12_633.0],
        ])
        next.carryOverFirstHalf(from: stored)
        #expect(next.latestFirstHalf == nil)
        #expect(next.years[0].h1DocId == "H26")
        #expect(next.years[0].h1Sales == 5_578)
        #expect(next.years[0].h1NetProfit == -2_219)
        #expect(next.years[1].h1DocId == "H25")

        // 差分組立は格納行を土台にするので latest_h1 を持ったまま来る。通期になった年度なら外して年度へ移す。
        var appended = try response(
            [
                ["fy_end": "2026-03-31", "sales": 12_000.0],
                ["fy_end": "2025-03-31", "sales": 12_633.0, "h1_sales": 5_982.0, "h1_net_profit": 19.0, "h1_doc_id": "H25"],
            ],
            latest: ["fy_end": "2026-03-31", "doc_id": "H26", "sales": 5_578.0, "net_profit": -2_219.0])
        appended.carryOverFirstHalf(from: stored)
        #expect(appended.latestFirstHalf == nil)
        #expect(appended.years[0].h1DocId == "H26")
        #expect(appended.years[1].h1DocId == "H25")

        var fresh = try response([["fy_end": "2025-03-31"]])
        fresh.carryOverFirstHalf(from: nil)
        #expect(fresh.years[0].h1DocId == nil)
    }

    @Test func twelveMonthPeriodAllowsFiftyTwoWeekYears() {
        #expect(isTwelveMonthFiscalPeriod(start: "2024-04-01", end: "2025-03-31"))
        #expect(isTwelveMonthFiscalPeriod(start: "2024-02-25", end: "2025-02-23"))
        #expect(!isTwelveMonthFiscalPeriod(start: "2024-04-01", end: "2024-12-31"))
        #expect(!isTwelveMonthFiscalPeriod(start: nil, end: "2025-03-31"))
    }
}
