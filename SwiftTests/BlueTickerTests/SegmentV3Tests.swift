import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct SegmentV3Tests {
    private func row(
        _ local: String, _ kind: String, amount: Double, decimals: Int? = nil, profit: Double? = nil
    ) -> BreakdownRow {
        BreakdownRow(
            labelRaw: local, label: local, amount: amount, share: nil, profit: profit,
            rowKind: kind, decimals: decimals)
    }

    private func payloadRow(
        _ local: String, _ kind: String, amount: Double, profit: Double? = nil
    ) -> BreakdownRowPayload {
        BreakdownRowPayload(
            labelRaw: local, label: local, amount: amount, profit: profit, rowKind: kind)
    }

    @Test func priorYearColumnIsReadWithThisFilingsSegments() throws {
        func fact(_ ctx: String, _ member: String, _ value: Double) -> BreakdownFact {
            BreakdownFact(
                tag: "RevenuesFromExternalCustomers", contextRef: ctx,
                dimensions: ["OperatingSegmentsAxis": member], value: value, decimals: "-6")
        }
        let facts = [
            fact("CurrentYearDuration_AMember", "AMember", 40),
            fact("Prior1YearDuration_AMember", "AMember", 30),
            fact("Prior1YearDuration_BMember", "BMember", 70),
        ]
        let snapshot = try #require(SegmentExternalSales.priorYear(facts: facts))
        let values = Dictionary(uniqueKeysWithValues: snapshot.rows.map { ($0.labelRaw, $0.amount) })
        #expect(values["AMember"] == 30)
        #expect(values["BMember"] == 70)
    }

    @Test func roundingGapIsOmittedFromDifferenceAndKeptRaw() throws {
        let sales = [
            row("AMember", "segment", amount: 936_926_000_000, decimals: -6),
            row("BMember", "segment", amount: 290_308_000_000, decimals: -6),
            row("CMember", "segment", amount: 341_504_000_000, decimals: -6),
            row("DMember", "segment", amount: 14_979_000_000, decimals: -6),
            row(Xbrl.entityTotalMemberName, breakdownRowKindEntityTotal,
                amount: 1_583_719_000_000, decimals: -6),
        ]
        let external = BreakdownSnapshot(
            axis: breakdownAxisSegment, denominator: 1_583_719_000_000,
            denominatorTag: "SalesToExternalCustomersIFRS", rows: sales,
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 1_583_719_000_000,
            denominatorTag: "NetSalesIFRS",
            rows: sales.dropLast().map {
                payloadRow($0.labelRaw, $0.rowKind, amount: $0.amount)
            },
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E00436", memberPrefixes: [:], labelsByTag: [:])
        #expect(assembled.rows.contains { $0.rowKind == breakdownRowKindDifference } == false)
        #expect(assembled.roundingGaps?[segmentCellExternalSales] == 2_000_000)
        let object = assembled.jsonObject()
        #expect(object["amount"] == nil)
        let gaps = try #require(object[segmentRoundingGapsKey] as? [String: Any])
        #expect((gaps[segmentCellExternalSales] as? NSNumber)?.int64Value == 2_000_000)
        let rows = try #require(object["rows"] as? [[String: Any]])
        #expect(rows.contains { $0["row_kind"] as? String == breakdownRowKindDifference } == false)
        let first = try #require(rows[0][segmentCellExternalSales] as? [String: Any])
        #expect((first["value"] as? NSNumber)?.int64Value == 936_926_000_000)
        #expect(first["decimals"] as? Int == -6)
        #expect(object[segmentSalesBasisKey] as? String == segmentSalesBasisExternal)
    }

    @Test func gapBeyondToleranceIsADifferenceRow() throws {
        let sales = [
            row("AMember", "segment", amount: 100, decimals: -6),
            row(Xbrl.entityTotalMemberName, breakdownRowKindEntityTotal, amount: 1_000_000,
                decimals: -6),
        ]
        let external = BreakdownSnapshot(
            axis: breakdownAxisSegment, denominator: 1_000_000,
            denominatorTag: "SalesToExternalCustomersIFRS", rows: sales,
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 1_000_000, denominatorTag: "NetSalesIFRS",
            rows: [payloadRow("AMember", "segment", amount: 100)],
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E00001", memberPrefixes: [:], labelsByTag: [:])
        let difference = try #require(assembled.rows.first { $0.rowKind == breakdownRowKindDifference })
        #expect(difference.externalSales?.value == 999_900)
        #expect(assembled.roundingGaps == nil)
    }

    @Test func inclusiveRevenueIsNotLabeledExternal() {
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 1, denominatorTag: "RevenueIFRS",
            rows: [payloadRow("AMember", "segment", amount: 1)],
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        #expect(
            SegmentV3.salesBasis(of: segment, external: nil)
                == segmentSalesBasisIntersegmentInclusive)
    }

    private func bankPayload(
        tag: String = "NetRevenue", total: Double, members: [(String, Double)]
    ) -> BreakdownSnapshotPayload {
        BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: total, denominatorTag: tag,
            rows: members.map { payloadRow($0.0, "segment", amount: $0.1) },
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    }

    @Test func tableReadBankKeepsAmountsAndIsLabelledBank() {
        var segment = bankPayload(
            tag: "llm_table_subtotal", total: 120, members: [("RetailMember", 60), ("MarketMember", 40)])
        segment.salesBasis = segmentSalesBasisBank
        let out = SegmentV3.assemble(
            segment: segment, external: nil, edinetCode: "E00000",
            memberPrefixes: [:], labelsByTag: [:])
        #expect(out.salesBasis == segmentSalesBasisBank)
        // 報告セグメントの和が分母に届かなくても（その他が差額になる表）、値は落とさない。
        #expect(out.rows.first { $0.labelRaw == "RetailMember" }?.externalSales?.value == 60)
    }

    @Test func bankSegmentsCarryGrossProfitAsExternalSalesCells() {
        let segment = bankPayload(
            total: 100,
            members: [("RetailMember", 60), ("CorporateBankingReportableSegmentMember", 40)])
        let out = SegmentV3.assemble(
            segment: segment, external: nil, edinetCode: "E00000",
            memberPrefixes: [:], labelsByTag: [:])
        #expect(out.salesBasis == segmentSalesBasisBank)
        let byName = Dictionary(uniqueKeysWithValues: out.rows.map { ($0.labelRaw, $0) })
        #expect(byName["RetailMember"]?.externalSales?.value == 60)
        #expect(byName["RetailMember"]?.externalSales?.source == "NetRevenue")
        // 法人銀行部門は本社勘定ではなく報告セグメント。
        #expect(byName["CorporateBankingReportableSegmentMember"]?.rowKind == "segment")
        #expect(byName["CorporateBankingReportableSegmentMember"]?.externalSales?.value == 40)
    }

    @Test func bankGrossProfitIsNotShownWhenSegmentsDoNotAddUpToTheTotal() {
        let segment = bankPayload(total: 100, members: [("RetailMember", 60)])
        #expect(SegmentV3.bankGrossProfitSnapshot(segment) == nil)
        let out = SegmentV3.assemble(
            segment: segment, external: nil, edinetCode: "E00000",
            memberPrefixes: [:], labelsByTag: [:])
        #expect(out.rows.allSatisfy { $0.externalSales == nil })
    }
}

@Suite struct SegmentKeyTests {
    @Test func kindsFromPrefix() {
        #expect(SegmentKey.kind(forPrefix: "jpcrp_cor") == .std)
        #expect(SegmentKey.kind(forPrefix: "jpcrp030000-asr_E00436-000") == .ext)
        #expect(SegmentKey.kind(forPrefix: nil) == .txt)
        #expect(
            SegmentKey.make(
                edinetCode: "E00436", localName: "FooMember",
                prefix: "jpcrp030000-asr_E00436-000"
            ).description == "E00436:ext:FooMember")
    }

    @Test func labelMatchKeepsRelatedAndDepartment() {
        #expect(SegmentLabelMatch.matches("航空事業", segmentLabel: "航空事業"))
        #expect(SegmentLabelMatch.matches("航空事業", segmentLabel: "航空関連事業") == false)
        #expect(SegmentLabelMatch.stripTrailingBusiness("航空関連事業").hasSuffix("関連事業"))
    }
}

@Suite struct SegmentV3AssemblyRegressionTests {
    private func snapshot(_ rows: [BreakdownRow], denominator: Double, tag: String) -> BreakdownSnapshot {
        BreakdownSnapshot(
            axis: breakdownAxisSegment, denominator: denominator, denominatorTag: tag, rows: rows,
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    }

    /// 骨格が本文・Jev 由来（labelRaw が日本語ラベル）でも、同じ表示名の member を別の行にしない。
    @Test func memberCellsMergeIntoProseRowsByLabel() {
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 300, denominatorTag: "llm",
            rows: [
                BreakdownRowPayload(
                    labelRaw: "DXクラウド事業", label: "DXクラウド事業", amount: 100, profit: 10,
                    rowKind: "segment"),
                BreakdownRowPayload(
                    labelRaw: "広告・メディア事業", label: "広告・メディア事業", amount: 200, profit: 20,
                    rowKind: "segment"),
            ],
            sourceKind: breakdownSourceSegmentInfoLLM, needsReview: false, warnings: [])
        let external = snapshot(
            [
                BreakdownRow(
                    labelRaw: "DXcloudReportableSegmentMember", label: "DXクラウド事業", amount: 100,
                    share: nil, profit: nil, rowKind: "segment"),
                BreakdownRow(
                    labelRaw: "AdMediaReportableSegmentMember", label: "広告・メディア 事業", amount: 200,
                    share: nil, profit: nil, rowKind: "segment"),
                BreakdownRow(
                    labelRaw: Xbrl.entityTotalMemberName, label: "連結", amount: 300, share: nil,
                    profit: nil, rowKind: breakdownRowKindEntityTotal),
            ], denominator: 300, tag: "RevenuesFromExternalCustomers")
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E27894",
            memberPrefixes: [
                "DXcloudReportableSegmentMember": "jpcrp030000-asr_E27894-000",
                "AdMediaReportableSegmentMember": "jpcrp030000-asr_E27894-000",
            ], labelsByTag: [:])
        let segments = assembled.rows.filter { $0.rowKind == "segment" }
        #expect(segments.count == 2)
        #expect(segments.map { $0.externalSales?.value } == [100, 200])
        #expect(segments.map(\.profit) == [10, 20])
        #expect(segments[0].segmentKey == "E27894:ext:DXcloudReportableSegmentMember")
        #expect(assembled.rows.contains { $0.rowKind == breakdownRowKindDifference } == false)
    }

    /// 2602 S100YB17: 表由来の行は「親 / 子」ラベルと注記の印（「その他(注)１」）を持つ。XBRL の member ラベルは
    /// 「油脂・油糧事業」「その他」で完全一致しないため、利益なしの重複行が足されていた。
    @Test func llmSkeletonRowsAreNotDuplicatedByXbrlMembers() {
        func llm(_ label: String, _ amount: Double, _ profit: Double) -> BreakdownRowPayload {
            BreakdownRowPayload(
                labelRaw: label, label: label, amount: amount, profit: profit, rowKind: "segment")
        }
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 554_251, denominatorTag: "llm_table_subtotal",
            rows: [
                llm("グローバル油脂・加工油脂事業", 138_848, 4_766),
                llm("油脂・油糧および加工食品・素材事業 / 油脂・油糧", 311_544, 6_706),
                llm("油脂・油糧および加工食品・素材事業 / 加工食品・素材", 78_042, 4_418),
                llm("油脂・油糧および加工食品・素材事業", 389_586, 11_124),
                llm("その他(注)１", 10_307, 524),
            ],
            sourceKind: breakdownSourceSegmentInfoLLM, needsReview: false, warnings: [])
        func member(_ local: String, _ label: String, _ amount: Double) -> BreakdownRow {
            BreakdownRow(
                labelRaw: local, label: label, amount: amount, share: nil, profit: nil,
                rowKind: "segment")
        }
        let external = snapshot(
            [
                member("GlobalMember", "グローバル油脂・加工油脂事業", 138_848),
                member("OilsMember", "油脂・油糧事業", 311_544),
                member("FoodsMember", "加工食品・素材事業", 78_042),
                member("OtherMember", "その他", 10_307),
                BreakdownRow(
                    labelRaw: Xbrl.entityTotalMemberName, label: "連結", amount: 554_251,
                    share: nil, profit: nil, rowKind: breakdownRowKindEntityTotal),
            ], denominator: 554_251, tag: "RevenuesFromExternalCustomers")
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E00001", memberPrefixes: [:], labelsByTag: [:])
        // 親（389,586 = 油脂・油糧 + 加工食品・素材）は子と並ぶと連結を超えるので小計にする。
        let segments = assembled.rows.filter { $0.rowKind == "segment" }
        #expect(segments.count == 4)
        #expect(assembled.rows.first { $0.label == "油脂・油糧および加工食品・素材事業" }?.rowKind == "subtotal")
        #expect(segments.allSatisfy { $0.profit != nil })
        let oils = segments.first { $0.label == "油脂・油糧および加工食品・素材事業 / 油脂・油糧" }
        #expect(oils?.externalSales?.value == 311_544)
        let other = segments.first { $0.label == "その他(注)１" }
        #expect(other?.externalSales?.value == 10_307)
    }

    /// 本番の Normalizer が返す sourceKind は "segment_info"。この値でも XBRL member 行を足さない。
    @Test func normalizerSourceKindAlsoSkipsXbrlOnlyMembers() {
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 300, denominatorTag: "llm_table_subtotal",
            rows: [BreakdownRowPayload(
                labelRaw: "A事業", label: "A事業", amount: 300, profit: 1, rowKind: "segment")],
            sourceKind: "segment_info", needsReview: false, warnings: [])
        let external = snapshot(
            [BreakdownRow(
                labelRaw: "AMemberReportableSegmentMember", label: "AMemberReportableSegmentMember",
                amount: 300, share: nil, profit: nil, rowKind: "segment")],
            denominator: 300, tag: "RevenuesFromExternalCustomers")
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E00003", memberPrefixes: [:], labelsByTag: [:])
        #expect(assembled.rows.filter { $0.rowKind == "segment" }.count == 1)
    }

    /// 8303: 名前に Corporate を含む報告セグメント member（法人業務）が調整行として足されない。
    @Test func corporateNamedSegmentMemberIsNotAddedAsReconcilingRow() {
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 300, denominatorTag: "llm_table_subtotal",
            rows: [BreakdownRowPayload(
                labelRaw: "法人業務 / 法人営業", label: "法人業務 / 法人営業", amount: 300, profit: 1,
                rowKind: "segment")],
            sourceKind: "segment_info", needsReview: false, warnings: [])
        let external = snapshot(
            [BreakdownRow(
                labelRaw: "CorporateBusinessReportableSegmentMember",
                label: "CorporateBusinessReportableSegmentMember",
                amount: 300, share: nil, profit: nil, rowKind: "segment")],
            denominator: 300, tag: "RevenuesFromExternalCustomers")
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E00004", memberPrefixes: [:], labelsByTag: [:])
        #expect(assembled.rows.contains { $0.rowKind == "reconciling" } == false)
    }

    /// 同じ末尾ラベルが複数の親にあるとき（親ごとの「日本」）は、どの行にも載せず、行も足さない。
    @Test func ambiguousLeafLabelIsNotMatchedOrCreated() {
        func llm(_ label: String, _ amount: Double) -> BreakdownRowPayload {
            BreakdownRowPayload(
                labelRaw: label, label: label, amount: amount, profit: 1, rowKind: "segment")
        }
        let segment = BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 300, denominatorTag: "llm_table_subtotal",
            rows: [llm("A事業 / 日本", 100), llm("B事業 / 日本", 200)],
            sourceKind: breakdownSourceSegmentInfoLLM, needsReview: false, warnings: [])
        let external = snapshot(
            [BreakdownRow(
                labelRaw: "JapanMember", label: "日本", amount: 300, share: nil, profit: nil,
                rowKind: "segment")], denominator: 300, tag: "RevenuesFromExternalCustomers")
        let assembled = SegmentV3.assemble(
            segment: segment, external: external, edinetCode: "E00002", memberPrefixes: [:], labelsByTag: [:])
        let segments = assembled.rows.filter { $0.rowKind == "segment" }
        #expect(segments.count == 2)
        #expect(segments.allSatisfy { $0.externalSales == nil })
    }
}

@Suite struct SingleSegmentTests {
    /// 専用タグが無くても、注記の地の文が単一セグメントと言っていれば単一と決める。否定文は除く。
    @Test func singleSegmentStatementIsFoundInProse() {
        #expect(
            BreakdownExtractor.singleSegmentStatement(in: [
                "【セグメント情報】",
                "当社グループの報告セグメントは、レストラン事業のみの単一セグメントであり重要性が乏しいため、セグメント情報の記載を省略しております。",
            ])?.contains("レストラン事業") == true)
        #expect(
            BreakdownExtractor.singleSegmentStatement(in: ["当社グループの報告セグメントは単一であるため、記載を省略しております。"])
                != nil)
        #expect(
            BreakdownExtractor.singleSegmentStatement(in: ["当社グループは単一セグメントではなく、2つの報告セグメントを有しております。"])
                == nil)
        #expect(
            BreakdownExtractor.singleSegmentStatement(in: ["セグメント情報に同様の情報を開示しているため、記載を省略しております。"])
                == nil)
    }

    /// 単一セグメントで事業名が取れないときは、セグメント行を作らず会社全体の行だけにする。
    @Test func unnamedSingleSegmentReturnsConsolidatedRowOnly() throws {
        let pattern = SegmentNotePatternOutcome.deterministic(
            .singleSegment, evidence: "当社グループは単一セグメントであるため、記載を省略しております。")
        let snapshot = try #require(
            SegmentBreakdownResolver.oneRowSnapshot(
                reportable: ExtractedBreakdown(method: "not_found", tables: [], facts: []),
                consolidatedSales: 9_881_044_000, labelsByTag: [:], pattern: pattern))
        #expect(snapshot.rows.count == 1)
        #expect(snapshot.rows[0].rowKind == breakdownRowKindEntityTotal)
        #expect(snapshot.rows[0].amount == 9_881_044_000)
        #expect(snapshot.rows.contains { $0.rowKind == "segment" } == false)
    }

    /// 事業名が取れるときは従来どおり事業名の 1 行。
    @Test func namedSingleSegmentKeepsTheBusinessRow() throws {
        let pattern = SegmentNotePatternOutcome.deterministic(
            .singleSegment,
            evidence: "当社グループの報告セグメントは、レストラン事業のみの単一セグメントであり重要性が乏しいため、セグメント情報の記載を省略しております。")
        let snapshot = try #require(
            SegmentBreakdownResolver.oneRowSnapshot(
                reportable: ExtractedBreakdown(method: "not_found", tables: [], facts: []),
                consolidatedSales: 9_881_044_000, labelsByTag: [:], pattern: pattern))
        #expect(snapshot.rows.map(\.label) == ["レストラン事業"])
        #expect(snapshot.rows[0].rowKind == "segment")
    }

    /// 報告セグメント以外の事業を「重要性が乏しい」として省略している書類は、開示された 1 つだけを
    /// 返し、省略の印を付ける（4694）。単一セグメントと言っている文は対象外（2764 / 1914）。
    @Test func otherSegmentsOmittedStatementAndName() throws {
        let bml = "当企業集団の報告セグメントである「検査事業」以外の事業に関しては、重要性が乏しいと考えられるため、記載を省略しております。"
        #expect(BreakdownExtractor.otherSegmentsOmittedStatement(in: [bml]) == bml)
        #expect(BreakdownExtractor.reportableSegmentName(inOmittedStatement: bml) == "検査事業")
        #expect(
            BreakdownExtractor.reportableSegmentName(
                inOmittedStatement: "銀行業務以外の事業については重要性が乏しいことから、セグメント情報の記載を省略しております。")
                == "銀行業務")
        #expect(
            BreakdownExtractor.otherSegmentsOmittedStatement(in: [
                "当社グループは、報告セグメントが管工機材卸売業のみであり、その他の事業は重要性が乏しいためセグメント情報の記載を省略しております。"
            ]) != nil)
        for single in [
            "当社グループの報告セグメントは、レストラン事業のみの単一セグメントであり重要性が乏しいため、セグメント情報の記載を省略しております。",
            "当社グループにおける報告セグメントは「建設工事」のみであり、開示情報としての重要性が乏しいため、セグメント情報の記載を省略している。",
            "のれんの償却額に関しては、重要性が乏しいため、その他の事業を含め記載を省略しております。",
        ] {
            #expect(BreakdownExtractor.otherSegmentsOmittedStatement(in: [single]) == nil)
        }

        let snapshot = try #require(
            SegmentBreakdownResolver.oneRowSnapshot(
                reportable: ExtractedBreakdown(method: "not_found", tables: [], facts: []),
                consolidatedSales: 150_262_000_000, labelsByTag: [:],
                pattern: .deterministic(.singleSegment, evidence: bml)))
        #expect(snapshot.rows.map(\.label) == ["検査事業"])
        #expect(snapshot.disclosureBasis == breakdownDisclosureBasisOtherSegmentsOmitted)
        #expect(snapshot.rows[0].disclosureBasis == breakdownDisclosureBasisOtherSegmentsOmitted)

        let unnamed = try #require(
            SegmentBreakdownResolver.oneRowSnapshot(
                reportable: ExtractedBreakdown(method: "not_found", tables: [], facts: []),
                consolidatedSales: 100, labelsByTag: [:],
                pattern: .deterministic(
                    .singleSegment,
                    evidence: "当社グループは、報告セグメントが管工機材卸売業のみであり、その他の事業は重要性が乏しいためセグメント情報の記載を省略しております。")))
        #expect(unnamed.rows.map(\.rowKind) == [breakdownRowKindEntityTotal])
        #expect(unnamed.disclosureBasis == breakdownDisclosureBasisOtherSegmentsOmitted)
    }

    @Test func structureMarker() {
        #expect(SegmentV3.segmentStructure(classification: .singleSegment, rows: []) == "single")
        #expect(SegmentV3.segmentStructure(classification: .multipleSegments, rows: []) == "multiple")
        #expect(SegmentV3.segmentStructure(classification: .omittedDominant90pct, rows: []) == nil)
        let two = ["A", "B"].map {
            BreakdownRowPayload(labelRaw: $0, label: $0, amount: 1, profit: nil, rowKind: "segment")
        }
        #expect(SegmentV3.segmentStructure(classification: nil, rows: two) == "multiple")
        #expect(SegmentV3.segmentStructure(classification: nil, rows: []) == nil)
    }

    @Test func combinedEliminationAndCorporateIsReconciling() {
        #expect(
            SegmentMemberKind.rowKind(
                SegmentMemberKind.classify(localName: "XReportableSegmentMember", label: "消去又は全社"))
                == "reconciling")
    }
}

@Suite struct SegmentExternalSalesResolveTests {
    private func fact(_ tag: String, _ member: String?, _ value: Double) -> BreakdownFact {
        BreakdownFact(
            tag: tag,
            contextRef: member.map { "CurrentYearDuration_\($0)" } ?? "CurrentYearDuration",
            dimensions: member.map { ["OperatingSegmentsAxis": $0] } ?? [:],
            value: value, label: nil, unitRef: "JPY", decimals: "-3")
    }

    /// 350A 型: 外部顧客 5,409,674、その他の収益を含む計 7,113,916 = 連結売上高。計を採る。
    @Test func totalMatchingConsolidatedSalesWinsOverExternalRow() throws {
        let facts = [
            fact("RevenuesFromExternalCustomers", "AReportableSegmentMember", 4_080_731_000),
            fact("RevenuesFromExternalCustomers", "BReportableSegmentMember", 810_932_000),
            fact("RevenuesFromExternalCustomers", "OtherReportableSegmentsMember", 518_010_000),
            fact("RevenuesFromExternalCustomers", nil, 5_409_674_000),
            fact("OtherRevenueSegmentInformation", "AReportableSegmentMember", 1_803_678_000),
            fact("OtherRevenueSegmentInformation", "BReportableSegmentMember", -99_435_000),
            fact("NetSales", "AReportableSegmentMember", 5_884_409_000),
            fact("NetSales", "BReportableSegmentMember", 711_496_000),
            fact("NetSales", "OtherReportableSegmentsMember", 518_010_000),
            fact("NetSales", nil, 7_113_916_000),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: 7_113_916_000))
        #expect(resolved.salesBasis == segmentSalesBasisExternalIncludingOtherRevenue)
        #expect(resolved.snapshot.denominatorTag == "NetSales")
        #expect(
            resolved.snapshot.rows.first { $0.labelRaw == "AReportableSegmentMember" }?.amount
                == 5_884_409_000)
    }

    /// 6349 型: 計はセグメント間を含み、連結売上高（= 外部顧客の合計）に一致しない。外部顧客のまま。
    @Test func intersegmentInclusiveTotalIsNotUsed() throws {
        let facts = [
            fact("RevenuesFromExternalCustomers", "JapanReportableSegmentsMember", 55_271_000_000),
            fact("RevenuesFromExternalCustomers", "EuropeReportableSegmentsMember", 63_340_000_000),
            fact("RevenuesFromExternalCustomers", nil, 118_611_000_000),
            fact("NetSales", "JapanReportableSegmentsMember", 87_044_000_000),
            fact("NetSales", "EuropeReportableSegmentsMember", 65_825_000_000),
            fact("NetSales", nil, 152_869_000_000),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: 118_611_000_000))
        #expect(resolved.salesBasis == segmentSalesBasisExternal)
        #expect(resolved.snapshot.denominatorTag == "RevenuesFromExternalCustomers")
    }

    /// 4097 型: 計は連結売上高と 0.7% ずれ、連結売上高は外部顧客に一致する。近いだけでは採らない。
    @Test func nearbyTotalIsNotUsedWhenExternalMatchesConsolidatedSales() throws {
        let facts = [
            fact("RevenuesFromExternalCustomers", "GasReportableSegmentsMember", 72_797_000_000),
            fact("RevenuesFromExternalCustomers", "ChemReportableSegmentsMember", 25_204_000_000),
            fact("RevenuesFromExternalCustomers", nil, 98_001_000_000),
            fact("NetSalesAndOperatingRevenue", "GasReportableSegmentsMember", 73_470_000_000),
            fact("NetSalesAndOperatingRevenue", "ChemReportableSegmentsMember", 25_208_000_000),
            fact("NetSalesAndOperatingRevenue", nil, 98_678_000_000),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: 98_001_000_000))
        #expect(resolved.salesBasis == segmentSalesBasisExternal)
    }

    /// 3199 型: 外部顧客売上に連結値のタグが無い。計の連結値が連結売上高に一致しても、
    /// セグメントの和（セグメント間を含む）が連結値に合わないので採らない。
    @Test func totalIsNotUsedWhenExternalHasNoConsolidatedFact() throws {
        let facts = [
            fact("RevenuesFromExternalCustomers", "RetailReportableSegmentMember", 77_034_000_000),
            fact("RevenuesFromExternalCustomers", "ConstructionReportableSegmentMember", 58_417_000_000),
            fact("NetSales", "RetailReportableSegmentMember", 77_277_000_000),
            fact("NetSales", "ConstructionReportableSegmentMember", 58_636_000_000),
            fact("NetSales", nil, 135_451_000_000),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: 135_451_000_000))
        #expect(resolved.salesBasis == segmentSalesBasisExternal)
        #expect(resolved.snapshot.denominatorTag == "RevenuesFromExternalCustomers")
    }

    /// 連結売上高が分からないときは外部顧客のまま。
    @Test func unknownConsolidatedSalesKeepsExternal() throws {
        let facts = [
            fact("RevenuesFromExternalCustomers", "AReportableSegmentMember", 10),
            fact("RevenuesFromExternalCustomers", nil, 10),
            fact("NetSales", "AReportableSegmentMember", 30),
            fact("NetSales", nil, 30),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: nil))
        #expect(resolved.salesBasis == segmentSalesBasisExternal)
    }

    /// 9983 型: セグメント売上が RevenueIFRS だけ。4 区分 + その他 = 連結で、消去の調整額が無い。外部顧客として採る。
    @Test func uneliminatedRevenueIFRSIsExternalWhenSegmentsSumToConsolidated() throws {
        let facts = [
            fact("RevenueIFRS", "UNIQLOJapanReportableSegmentMember", 1_084_843_000_000),
            fact("RevenueIFRS", "UNIQLOInternationalReportableSegmentMember", 2_411_135_000_000),
            fact("RevenueIFRS", "GUReportableSegmentMember", 336_717_000_000),
            fact("RevenueIFRS", "GlobalBrandsReportableSegmentMember", 128_561_000_000),
            fact("RevenueIFRS", "OperatingSegmentsNotIncludedInReportableSegmentsAndOtherRevenueGeneratingBusinessActivitiesMember", 2_131_000_000),
            fact("RevenueIFRS", "TotalOfReportableSegmentsAndOthersMember", 3_961_257_000_000),
            fact("RevenueIFRS", nil, 3_963_389_000_000),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: 3_963_389_000_000))
        #expect(resolved.salesBasis == segmentSalesBasisExternal)
        #expect(
            resolved.snapshot.rows.first { $0.labelRaw == "GUReportableSegmentMember" }?.amount
                == 336_717_000_000)
    }

    /// 8002 型: Revenue2IFRS のみ。セグメント + 消去行(-0.10%) = 連結。消去が連結の 1% 以下なので外部顧客として採る。
    @Test func smallEliminationRowIsStillExternal() throws {
        let facts = [
            fact("Revenue2IFRS", "AReportableSegmentMember", 6_000),
            fact("Revenue2IFRS", "BReportableSegmentMember", 4_006),
            fact("Revenue2IFRS", "ReconcilingItemsMember", -10),
            fact("Revenue2IFRS", nil, 9_996),
        ]
        let resolved = try #require(
            SegmentExternalSales.resolve(facts: facts, consolidatedSales: 9_996))
        #expect(resolved.salesBasis == segmentSalesBasisExternal)
    }

    /// 消去行が連結値の 1% を超える（4293 型 4.1%）ときは採らない。
    @Test func largeEliminationRowIsNotExternal() {
        let facts = [
            fact("Revenue2IFRS", "AReportableSegmentMember", 6_000),
            fact("Revenue2IFRS", "BReportableSegmentMember", 4_400),
            fact("Revenue2IFRS", "ReconcilingItemsMember", -400),
            fact("Revenue2IFRS", nil, 10_000),
        ]
        #expect(SegmentExternalSales.resolve(facts: facts, consolidatedSales: 10_000) == nil)
    }

    /// RevenueIFRS のセグメント和が連結に届かない（セグメント間を含む計）ときは external_sales にしない。
    @Test func revenueIFRSWithIntersegmentIsNotExternal() {
        let facts = [
            fact("RevenueIFRS", "AReportableSegmentMember", 80),
            fact("RevenueIFRS", "BReportableSegmentMember", 60),
            fact("RevenueIFRS", nil, 120),
        ]
        #expect(SegmentExternalSales.resolve(facts: facts, consolidatedSales: 120) == nil)
    }
}

@Suite struct GeographyWaterfallTests {
    private func region(_ label: String, _ value: Double) -> BreakdownRowPayload {
        BreakdownRowPayload(
            labelRaw: label, label: label, amount: value, profit: nil, rowKind: "segment")
    }

    private func payload(_ rows: [BreakdownRowPayload]) -> BreakdownSnapshotPayload {
        BreakdownSnapshotPayload(
            axis: breakdownAxisGeography, denominator: 1, denominatorTag: "Sales",
            rows: rows, sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    }

    @Test func labelsNormalize() {
        #expect(GeographyRegion.normalize(label: "日本").region == "japan")
        #expect(GeographyRegion.normalize(label: "北米（注）2").region == "north_america")
        #expect(GeographyRegion.normalize(label: "米国").region == "united_states")
        #expect(GeographyRegion.normalize(label: "中南米").region == "latin_america")
        #expect(GeographyRegion.normalize(label: "米州").region == "americas")
        #expect(GeographyRegion.normalize(label: "その他の地域").region == "other")
        #expect(GeographyRegion.normalize(label: "欧州他").region == "europe+other")
        #expect(GeographyRegion.normalize(label: "アジア・オセアニア").region == "asia+oceania")
        #expect(GeographyRegion.normalize(label: "アジア（中国を除く）").region == "asia")
        #expect(GeographyRegion.normalize(label: "インド").region == nil)
        #expect(GeographyRegion.normalize(label: "ブラジル・アジア").region == nil)
        // 親の見出しの下の「その他」は、その地域の残り。世界のその他を足さない（味の素 2802）。
        #expect(GeographyRegion.normalize(label: "アジアその他").region == "asia")
        #expect(GeographyRegion.normalize(label: "米州その他").region == "americas")
        // 入れ子の見出しは「子（親）」。その他（親）は親の地域、辞書に無い子（タイ）は開示のまま別の行。
        #expect(GeographyRegion.normalize(label: "その他（アジア）").region == "asia")
        #expect(GeographyRegion.normalize(label: "その他（米州）").region == "americas")
        #expect(GeographyRegion.normalize(label: "米国（米州）").region == "united_states")
        #expect(GeographyRegion.normalize(label: "中国（アジア）").region == "china")
        #expect(GeographyRegion.normalize(label: "タイ（アジア）").region == nil)
        #expect(GeographyRegion.normalize(label: "アジア（中国を除く）").region == "asia")
    }

    @Test func ajinomotoRegionsStaySeparate() throws {
        let rows = [
            region("日本", 494), region("アジアタイ", 186), region("アジアその他", 351),
            region("米州米国", 275), region("米州その他", 109), region("欧州", 169),
        ]
        let result = try years([("2025-03-31", rows), ("2026-03-31", rows)])
        let regions = try #require(result.first?["comparable_regions"] as? [[String: Any]])
        // 同じ地域に入る行（タイ・アジアその他）は、最初の行の名前ではなく地域名で出す。
        let latest = try #require(result.first?["regions"] as? [[String: Any]])
        #expect(latest.compactMap { $0["label"] as? String }.contains("アジア"))
        #expect(!latest.compactMap { $0["label"] as? String }.contains("アジアタイ"))
        #expect(regions.compactMap { $0["region"] as? String } == [
            "japan", "united_states", "americas", "europe", "asia",
        ])
    }

    private func years(_ list: [(String, [BreakdownRowPayload])]) throws -> [[String: Any]] {
        let object = GeographyWaterfall.jsonObject(
            code: "7203",
            years: list.enumerated().map { index, entry in
                (fyEnd: entry.0, docID: "S\(index)", payload: payload(entry.1))
            })
        return try #require(object["years"] as? [[String: Any]])
    }

    @Test func sameShapeIsOneComparableGroupWithoutLineCut() throws {
        let result = try years([
            ("2025-03-31", [region("日本", 10), region("北米", 20), region("その他", 5)]),
            ("2026-03-31", [region("日本", 11), region("北米（注）1", 22), region("その他", 6)]),
        ])
        #expect(result.map { $0["fy_end"] as? String } == ["2026-03-31", "2025-03-31"])
        #expect(result.allSatisfy { $0["comparable_group"] as? Int == 0 })
        #expect(result.allSatisfy { $0[segmentWaterfallLineCutKey] as? Bool == false })
        let blocks = try #require(result[0]["comparable_regions"] as? [[String: Any]])
        #expect(blocks.map { $0["region"] as? String } == ["japan", "north_america", "other"])
    }

    @Test func finerRegionsAreLiftedWhenTheOtherYearIsCoarser() throws {
        let result = try years([
            ("2025-03-31", [region("日本", 10), region("北米", 20), region("欧州", 5)]),
            ("2026-03-31", [region("日本", 11), region("米国", 12), region("カナダ・北米", 3), region("欧州", 6)]),
        ])
        // 米国は北米へ 1 段持ち上げて、旧年の北米と同じ区分にする。
        #expect(result.allSatisfy { $0["comparable_group"] as? Int == 0 })
        #expect(result[0]["comparable_level"] as? Int == 1)
        let blocks = try #require(result[0]["comparable_regions"] as? [[String: Any]])
        let north = try #require(blocks.first { $0["region"] as? String == "north_america" })
        #expect(north["value"] as? Int == 15)
        // 元の地域はそのまま返す。
        let raw = try #require(result[0]["regions"] as? [[String: Any]])
        #expect(raw.map { $0["region"] as? String }.contains("united_states"))
    }

    @Test func otherPlusARegionNameIsThatRegion() {
        #expect(GeographyRegion.normalize(label: "その他の米州").region == "americas")
        #expect(GeographyRegion.normalize(label: "その他アジア").region == "asia")
        #expect(GeographyRegion.normalize(label: "その他の欧州").region == "europe")
        #expect(GeographyRegion.normalize(label: "その他の地域").region == "other")
        #expect(GeographyRegion.normalize(label: "その他海外").region == "other")
        #expect(GeographyRegion.normalize(label: "その他").region == "other")
    }

    @Test func fineAmericasAndACoarseAmericasYearShareAGroup() throws {
        let fine: [(String, Double)] = [("日本", 10), ("米国", 5), ("その他の米州", 2), ("欧州", 3)]
        let result = try years([
            ("2024-03-31", fine.map { region($0.0, $0.1) }),
            ("2025-03-31", [region("日本", 10), region("米州", 7), region("欧州", 3)]),
            ("2026-03-31", fine.map { region($0.0, $0.1) }),
        ])
        #expect(Set(result.compactMap { $0["comparable_group"] as? Int }).count == 1)
        #expect(result.allSatisfy { $0["comparable_level"] as? Int == 2 })
    }

    @Test func mergedRegionsUniteIntoOneBlockAcrossYears() throws {
        let result = try years([
            ("2025-03-31", [region("日本", 10), region("アジア", 20), region("その他", 5)]),
            ("2026-03-31", [region("日本", 11), region("アジア・その他", 27)]),
        ])
        #expect(result.allSatisfy { $0["comparable_group"] as? Int == 0 })
        for year in result {
            let blocks = try #require(year["comparable_regions"] as? [[String: Any]])
            #expect(blocks.map { $0["region"] as? String } == ["japan", "asia+other"])
        }
        let old = try #require(result[1]["comparable_regions"] as? [[String: Any]])
        #expect(old[1]["value"] as? Int == 25)
    }

    @Test func differentUniversesCutTheLine() throws {
        let result = try years([
            ("2025-03-31", [region("日本", 10), region("北米", 20), region("欧州", 5)]),
            ("2026-03-31", [region("日本", 11), region("欧州", 6), region("アジア", 9)]),
        ])
        #expect(result[0]["comparable_group"] as? Int == 0)
        #expect(result[1]["comparable_group"] as? Int == 1)
        // 線を切るのは、前年と別の塊になる年（新しい方の塊の最古年）。
        #expect(result[0][segmentWaterfallLineCutKey] as? Bool == true)
        #expect(result[1][segmentWaterfallLineCutKey] as? Bool == false)
    }

    @Test func missingYearCutsTheLineAndSubtotalsAreIgnored() throws {
        var subtotal = region("うち中国", 3)
        subtotal.rowKind = "subtotal"
        let result = try years([
            ("2024-03-31", [region("日本", 10), region("欧州", 5)]),
            ("2026-03-31", [region("日本", 11), region("欧州", 6), subtotal]),
        ])
        #expect(result[0]["comparable_group"] as? Int == 0)
        #expect(result[1]["comparable_group"] as? Int == 1)
        #expect((result[0]["regions"] as? [[String: Any]])?.count == 2)
    }

    @Test func fiscalYearAndLimit() throws {
        let rows = [region("日本", 1), region("欧州", 1)]
        let all = (2021...2026).map { (fyEnd: "\($0)-03-31", docID: "S\($0)", payload: payload(rows)) }
        let limited = GeographyWaterfall.jsonObject(code: "7203", years: all, limit: 3)
        #expect((limited["years"] as? [[String: Any]])?.count == 3)
        let one = GeographyWaterfall.jsonObject(code: "7203", years: all, fiscalYear: "2024")
        #expect((one["years"] as? [[String: Any]])?.count == 1)
    }

    /// `limit` は最新の年から数えた会計年度の範囲。途中の年が無くても、範囲の外の古い年は足さない（酉島 6363）。
    @Test func limitIsAFiscalYearWindowNotACountOfAvailableYears() {
        let rows = [region("日本", 1), region("欧州", 1)]
        let available = [2021, 2022, 2025, 2026].map {
            (fyEnd: "\($0)-03-31", docID: "S\($0)", payload: payload(rows))
        }
        let object = GeographyWaterfall.jsonObject(code: "6363", years: available, limit: 5)
        let fyEnds = (object["years"] as? [[String: Any]])?.compactMap { $0["fy_end"] as? String }
        #expect(fyEnds == ["2026-03-31", "2025-03-31", "2022-03-31"])
    }

    /// 2026-12: セグメント資産と持分法投資残高は持たない。古い行にあっても読み出しで落ちる。
    @Test func retiredAssetAndEquityMethodKeysAreIgnoredOnDecode() throws {
        let json = """
        {"labelRaw":"AMember","label":"A","amount":1,"rowKind":"segment",
         "segmentAssets":5,"segment_assets_cell":{"value":5,"basis":"xbrl_facts","source":"Assets"},
         "equity_method_investments":7}
        """
        let row = try JSONDecoder().decode(BreakdownRowPayload.self, from: Data(json.utf8))
        let encoded = try #require(
            String(data: try JSONEncoder().encode(row), encoding: .utf8))
        #expect(!encoded.contains("segment_assets"))
        #expect(!encoded.contains("segmentAssets"))
        #expect(!encoded.contains("equity_method_investments"))
    }

    /// 2026-12: セグメント別の設備投資・固定資産増加額のセルも持たない。古い行にあっても読み出しで落ちる。
    @Test func retiredSegmentCapexKeysAreIgnoredOnDecode() throws {
        let json = """
        {"labelRaw":"AMember","label":"A","amount":1,"rowKind":"segment",
         "capital_expenditures":{"value":5,"basis":"xbrl_facts","source":"CapitalExpenditures"},
         "noncurrent_asset_additions":{"value":7,"basis":"xbrl_facts","source":"IncreaseInPPE"}}
        """
        let row = try JSONDecoder().decode(BreakdownRowPayload.self, from: Data(json.utf8))
        let encoded = try #require(
            String(data: try JSONEncoder().encode(row), encoding: .utf8))
        #expect(!encoded.contains("capital_expenditures"))
        #expect(!encoded.contains("noncurrent_asset_additions"))
    }

    @Test func publicBreakdownExposesPriorYearExternalSalesOnlyWhenPresent() throws {
        func payload(priorYear: Double?) -> BreakdownSnapshotPayload {
            var row = BreakdownRowPayload(
                labelRaw: "AMember", label: "A", amount: 40, profit: nil, rowKind: "segment")
            row.segmentKey = "E1:ext:AMember"
            row.externalSales = BreakdownMetricCellPayload(
                value: 40, basis: breakdownSourceXbrlFacts, source: "Sales", decimals: -6)
            if let priorYear {
                row.priorYearExternalSales = BreakdownMetricCellPayload(
                    value: priorYear, basis: breakdownSourceXbrlFacts, source: "Sales", decimals: -6)
            }
            return BreakdownSnapshotPayload(
                axis: breakdownAxisSegment, denominator: 40, denominatorTag: "Sales",
                rows: [row], sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        }
        let rows = try #require(payload(priorYear: 30).jsonObject()["rows"] as? [[String: Any]])
        let prior = try #require(rows[0][segmentCellPriorYearExternalSales] as? [String: Any])
        #expect((prior["value"] as? NSNumber)?.int64Value == 30)
        // 前期列を読めなかった行にはキーを出さない（既存の応答と同じ形）。
        let plain = try #require(payload(priorYear: nil).jsonObject()["rows"] as? [[String: Any]])
        #expect(plain[0][segmentCellPriorYearExternalSales] == nil)
    }
}
