// SPEC_ORACLE: geography 公開形（REST/publish）。html_table → Jev 列選択 + 決定論の行。
// Fake 列スタブ。ネットワークなし。Linux CI で走る。
//
// 類型:
// 1 通常の複数地域
// 2 日本のみ / 単一地域（単一行でも公開する。収益認識の単一行 NR とは別）
// 3 geography_only（フジックス型: product_service は geography_only NA。地域は geography だけ）
// 4 うち内数 / 脚注 / クレディセゾン分母 / 転置（列=地域）
// 5 fail-closed NR（列サンプル不一致/不足、none_of_these、小計不一致、分母不一致）
// 12 最終判定（公開の confident wrong 降格、列一致は生 confidence 0.5 未満でも公開、不一致は NR）

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct GeographyGoldenTests {

    private func yen(_ n: Int) -> Double { Double(n) * Financial.millionYen }

    private func publiclyServable(_ snapshot: BreakdownSnapshot) -> Bool {
        isPubliclyServableBreakdown(
            source: breakdownSourceGeographyLLM,
            needsReview: snapshot.needsReview,
            warnings: snapshot.warnings)
    }

    private func ofWhichDetail(
        _ snapshot: BreakdownSnapshot, group: String, category: String
    ) -> BreakdownRow? {
        snapshot.rows.first {
            $0.rowKind == "subtotal" && $0.categoryGroup == group && $0.category == category
        }
    }

    private func segmentLabels(_ snapshot: BreakdownSnapshot) -> [String] {
        snapshot.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
    }

    private func normalize(
        html: String,
        sales: Double,
        heading: String = "地域ごとの情報",
        selected: String? = nil,
        confidence: Double = 0.9,
        pNone: Double? = nil,
        probabilities: [String: Double] = [:],
        reviewSelected: String? = nil,
        reviewProbability: Double? = nil,
        docID: String = "S-geo-golden",
        assignCurrentPeriod: Bool = true,
        salesLabel: String? = nil,
        nestedHeaderSelected: String? = NestedGeographyHeaderJevPicker.dropChildAsSpanning,
        nestedHeaderFail: Bool = false,
        nestedHeaderProbability: Double = 0.95
    ) async -> (BreakdownSnapshot?, LLMBreakdownAudit?) {
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: heading)
        if assignCurrentPeriod, !tables.isEmpty {
            tables[0].period = "当期"
        }
        return await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: sales,
            decider: FakeRevenueRecognitionColumnDecider(
                selected: selected, confidence: confidence, pNone: pNone,
                probabilities: probabilities,
                reviewSelected: reviewSelected, reviewProbability: reviewProbability,
                nestedHeaderSelected: nestedHeaderSelected,
                nestedHeaderProbability: nestedHeaderProbability,
                nestedHeaderFail: nestedHeaderFail),
            fiscalYearEnd: "2026-03-31",
            docID: docID,
            salesLabel: salesLabel)
    }

    /// 1. 通常の複数地域（行=地域）。公開形は日本/北米/欧州/その他。
    @Test func multiRegionPublishedShape() async throws {
        let html = """
            <p>当連結会計年度（自 2025年4月1日 至 2026年3月31日）</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>北米</td><td>250</td></tr>
              <tr><td>欧州</td><td>100</td></tr>
              <tr><td>その他</td><td>50</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshotOrNil, audit) = await normalize(html: html, sales: yen(1_000))
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.axis == breakdownAxisGeography)
        #expect(snapshot.sourceKind == "html_table")
        #expect(segmentLabels(snapshot) == ["日本", "北米", "欧州", "その他"])
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(600))
        #expect(snapshot.denominator == yen(1_000))
        #expect(snapshot.denominatorTag == "income_statement.sales")
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(audit?.columnJev != nil)
        let shareSum = snapshot.rows.filter { $0.rowKind == "segment" }.compactMap(\.share).reduce(0, +)
        #expect(abs(shareSum - 1.0) < 0.01)
    }

    /// 2. 日本のみ。単一地域でも公開する。
    @Test func japanOnlySingleRegionIsPublished() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>1,000</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(html: html, sales: yen(1_000), docID: "S-japan-only")
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot) == ["日本"])
        #expect(snapshot.rows[0].amount == yen(1_000))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 3. フジックス型: 報告セグメントは日本/アジア、製品は90％省略。
    /// product_service は geography_only。仕向地（日本/中国/アジア(中国除く)/その他）は geography。
    @Test func fujixGeographyOnlyKeepsRegionsOnGeographyAxis() async throws {
        let html = """
            <p>当連結会計年度（自 2025年4月1日 至 2026年3月31日）</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>報告セグメント</td><td>報告セグメント</td><td>報告セグメント</td><td>調整額</td><td>連結財務諸表計上額</td></tr>
              <tr><td></td><td>日本</td><td>アジア</td><td>計</td><td></td><td></td></tr>
              <tr><td>外部顧客に対する売上高</td><td>4,334</td><td>1,141</td><td>5,475</td><td>-</td><td>5,475</td></tr>
              <tr><td>セグメント損失</td><td>△193</td><td>△31</td><td>△224</td><td>1</td><td>△222</td></tr>
            </table>
            <p>１．製品及びサービスごとの情報 単一の製品・サービスの区分の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。</p>
            <p>２．地域ごとの情報</p>
            <table>
              <tr><td></td><td>日本</td><td>中国</td><td>アジア(中国除く)</td><td>その他の地域</td><td>合計</td></tr>
              <tr><td>外部顧客への売上高</td><td>4,249</td><td>743</td><td>442</td><td>41</td><td>5,475</td></tr>
            </table>
            """
        let sales = yen(5_475)
        let (product, productAudit) = await SegmentInfoLLMNormalizer.normalize(
            ExtractedBreakdown(
                method: "html_table",
                tables: BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "セグメント情報"),
                facts: []),
            consolidatedSales: sales,
            decider: FakeRevenueRecognitionColumnDecider(),
            fiscalYearEnd: "2026-03-31",
            docID: "S100YHMW")
        #expect(product == nil)
        #expect(productAudit?.notApplicableReason == breakdownNotApplicableGeographyOnly)

        let geoHTML = """
            <p>当連結会計年度（自 2025年4月1日 至 2026年3月31日）</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>中国</td><td>アジア(中国除く)</td><td>その他の地域</td><td>合計</td></tr>
              <tr><td>外部顧客への売上高</td><td>4,249</td><td>743</td><td>442</td><td>41</td><td>5,475</td></tr>
            </table>
            """
        let (geoOrNil, _) = await normalize(html: geoHTML, sales: sales, docID: "S100YHMW")
        let geo = try #require(geoOrNil)
        let labels = Set(segmentLabels(geo))
        #expect(labels.contains("日本"))
        #expect(labels.contains("中国"))
        #expect(labels.contains(where: { $0.contains("アジア") }))
        #expect(labels.contains(where: { $0.contains("その他") }))
        #expect(geo.rows.first { $0.labelRaw == "日本" }?.amount == yen(4_249))
        #expect(!geo.needsReview)
        #expect(publiclyServable(geo))
    }

    /// 4. うち内数は親 segment の下に subtotal 明細として残す。
    @Test func ofWhichChildIsKeptAsSubtotalDetail() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>254,181</td></tr>
              <tr><td>北米</td><td>37,897</td></tr>
              <tr><td>米国</td><td>37,220</td></tr>
              <tr><td>欧州</td><td>38,201</td></tr>
              <tr><td>その他</td><td>21,084</td></tr>
              <tr><td>合計</td><td>351,363</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(html: html, sales: yen(351_363))
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot) == ["日本", "北米", "欧州", "その他"])
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(37_220))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 3382 型: 北米見出しに（うち米国）が縦積み。北米は segment、米国は subtotal 明細。
    @Test func stackedOfWhichUnitedStatesKeepsNorthAmericaParent() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td><td></td><td></td><td>（単位：百万円）</td>
              </tr>
              <tr>
                <td>日本</td>
                <td><p>北米</p><p>（うち米国）</p></td>
                <td>その他の地域</td>
                <td>計</td>
              </tr>
              <tr>
                <td rowspan="2">1,844,286</td>
                <td>7,960,998</td>
                <td rowspan="2">624,984</td>
                <td rowspan="2">10,430,269</td>
              </tr>
              <tr>
                <td>(7,624,333)</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(10_430_269), docID: "S100Y4VB")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "北米", "その他の地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "北米" }?.amount == yen(7_960_998))
        #expect(snapshot.rows.first { $0.labelRaw == "北米" }?.rowKind == "segment")
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(7_624_333))
        #expect(!segmentLabels(snapshot).contains { $0.contains("うち") })
        #expect(!snapshot.needsReview)
        #expect(!snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(publiclyServable(snapshot))
    }

    /// 3382 型: PL に営業収益（計）と売上高が並ぶ。カバー判定はトップラインの営業収益
    /// （表の総合計）を使い、Summary の売上高では NR にしない。
    @Test func operatingRevenueBesideNetSalesUsesTopLineAnchor() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td><td></td><td></td><td>（単位：百万円）</td>
              </tr>
              <tr>
                <td>日本</td>
                <td><p>北米</p><p>（うち米国）</p></td>
                <td>その他の地域</td>
                <td>計</td>
              </tr>
              <tr>
                <td rowspan="2">1,844,286</td>
                <td>7,960,998</td>
                <td rowspan="2">624,984</td>
                <td rowspan="2">10,430,269</td>
              </tr>
              <tr>
                <td>(7,624,333)</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(8_893_693), docID: "S100Y4VB", salesLabel: "営業収益")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "北米", "その他の地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "北米" }?.amount == yen(7_960_998))
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(7_624_333))
        #expect(!segmentLabels(snapshot).contains { $0.contains("うち") })
        #expect(!snapshot.needsReview)
        #expect(!snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(publiclyServable(snapshot))
    }

    /// 4005 型: 北米(うち、米国) の見出しと金額が同一セル。北米は親、米国は内数。
    @Test func stackedOfWhichInSameCellKeepsNorthAmericaParent() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td>
                <td>日本</td>
                <td>中国</td>
                <td><p>北米</p><p>(うち、米国)</p></td>
                <td>東南アジア</td>
                <td>その他</td>
                <td>合計</td>
              </tr>
              <tr>
                <td></td>
                <td>675,899</td>
                <td>304,923</td>
                <td><p>490,399</p><p>(474,795)</p></td>
                <td>220,815</td>
                <td>636,479</td>
                <td>2,328,515</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(2_328_515), docID: "S100YAUO")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "中国", "北米", "東南アジア", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "北米" }?.amount == yen(490_399))
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(474_795))
        #expect(!segmentLabels(snapshot).contains { $0.contains("うち") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6762 型: 製品×地域マトリクスがあっても、同じ合計の地域行表を使う。
    @Test func prefersSimpleGeographyRowsOverProductRegionMatrix() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>前連結会計年度</td><td>当連結会計年度</td></tr>
              <tr><td>日本</td><td>110,403</td><td>117,205</td></tr>
              <tr><td>米州</td><td>96,135</td><td>96,666</td></tr>
              <tr><td>欧州</td><td>148,254</td><td>148,443</td></tr>
              <tr><td>中国</td><td>714,011</td><td>840,129</td></tr>
              <tr><td>アジア他</td><td>294,234</td><td>276,565</td></tr>
              <tr><td>合計</td><td>1,363,037</td><td>1,479,008</td></tr>
            </table>
            <table>
              <tr>
                <td>2021年度</td><td>日本</td><td>米州</td><td>欧州</td>
                <td>中国</td><td>アジア他</td><td>合計</td>
              </tr>
              <tr>
                <td>コンデンサ</td><td>18,495</td><td>22,830</td><td>36,328</td>
                <td>54,210</td><td>26,319</td><td>158,182</td>
              </tr>
              <tr>
                <td>インダクティブデバイス</td><td>18,805</td><td>13,660</td><td>37,281</td>
                <td>53,310</td><td>16,934</td><td>139,990</td>
              </tr>
              <tr>
                <td>売上高 合計</td><td>117,205</td><td>96,666</td><td>148,443</td>
                <td>840,129</td><td>276,565</td><td>1,479,008</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(1_479_008), docID: "S100LMH9")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州", "欧州", "中国", "アジア他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(117_205))
        #expect(!segmentLabels(snapshot).contains("2021年度"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// カバレッジ: 公開行が IS 売上の 95–105% を外れるときは既存の llm_row_sum_mismatch。correct では覆さない。
    @Test func coverageGuardIsHardAndNotRecoveredByFinalReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>その他の地域</td><td>計</td></tr>
              <tr><td>外部顧客への売上高</td><td>1,844,286</td><td>624,984</td><td>10,430,269</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(10_430_269),
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.99, docID: "S-coverage-golden")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(!publiclyServable(snapshot))
    }

    /// 小さすぎる内部小計は総合計にせず、既存の llm_row_sum_mismatch で fail-closed。
    @Test func tooSmallSubtotalDenominatorStillNeedsReviewAgainstSales() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>1,844,286</td></tr>
              <tr><td>その他の地域</td><td>624,984</td></tr>
              <tr><td>小計</td><td>2,469,270</td></tr>
              <tr><td>計</td><td>10,430,269</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(10_430_269),
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.99, docID: "S-coverage-small-subtotal")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.denominatorTag == "income_statement.sales")
        #expect(abs(snapshot.denominator - yen(10_430_269)) < 1)
        #expect(snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(!publiclyServable(snapshot))
    }

    /// 4. 脚注マーカーは公開ラベルから落ちる。
    @Test func footnoteMarkersStrippedFromPublishedLabels() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>395,472</td></tr>
              <tr><td>アメリカ</td><td>92,074</td></tr>
              <tr><td>米州（注）2</td><td>8,482</td></tr>
              <tr><td>欧州他（注）3</td><td>110,982</td></tr>
              <tr><td>中国</td><td>170,772</td></tr>
              <tr><td>アジア</td><td>95,409</td></tr>
              <tr><td>合計</td><td>873,191</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(873_190), docID: "S-teijin-geo")
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot) == ["日本", "アメリカ", "米州", "欧州他", "中国", "アジア"])
        #expect(publiclyServable(snapshot) || snapshot.needsReview == false)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 4. クレディセゾン型: 表合計が IS 売上の 95–105% を外れるときは既存 mismatch で NR。
    @Test func creditSaisonStyleDenominatorFromTableSubtotal() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>484,060</td></tr>
              <tr><td>インド</td><td>56,056</td></tr>
              <tr><td>その他</td><td>6,154</td></tr>
              <tr><td>合計</td><td>546,271</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(472_770), docID: "S-saison")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.denominatorTag == "llm_table_subtotal")
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(!publiclyServable(snapshot))
    }

    /// 4. 列=地域の転置表。合計列を選び行へ展開する。
    @Test func transposedRegionColumnsPublishDestinationRows() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>中国</td><td>アジア(中国除く)</td><td>その他の地域</td><td>合計</td></tr>
              <tr><td>外部顧客への売上高</td><td>4,249</td><td>743</td><td>442</td><td>41</td><td>5,475</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(html: html, sales: yen(5_475), docID: "S-transposed")
        let snapshot = try #require(snapshotOrNil)
        let labels = Set(segmentLabels(snapshot))
        #expect(labels.contains("日本"))
        #expect(labels.contains("中国"))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(4_249))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 5. 列サンプルが一致すれば生 confidence 0.5 未満でも公開する。
    @Test func unanimousLowRawConfidencePublishes() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshotOrNil, audit) = await normalize(
            html: html, sales: yen(1_000), confidence: 0.49, docID: "S-low-conf")
        let snapshot = try #require(snapshotOrNil)
        #expect(!snapshot.needsReview)
        #expect(!snapshot.warnings.contains(RevenueRecognitionColumnNormalizer.warningLowConfidence))
        #expect(publiclyServable(snapshot))
        #expect(audit?.jev?.calls.filter {
            $0.question == RevenueRecognitionColumnNormalizer.question
        }.count == JevChoiceAggregate.sampleCount)
        #expect(segmentLabels(snapshot) == ["日本", "海外"])
    }

    /// 5. none_of_these を高確信で受理したらスナップショット無し。
    @Test func noneOfTheseHighConfidenceYieldsNoSnapshot() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>1,000</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshot, audit) = await normalize(
            html: html, sales: yen(1_000),
            selected: RevenueRecognitionColumnNormalizer.noneOfThese,
            confidence: 0.9, pNone: 0.9, docID: "S-none")
        #expect(snapshot == nil)
        #expect(audit?.jev != nil)
    }

    /// 5. none_of_these が弱いときは実列へ落として NR（fail-closed）。
    @Test func weakNoneOfTheseFallsBackToRealColumnNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(1_000),
            selected: RevenueRecognitionColumnNormalizer.noneOfThese,
            confidence: 0.6, pNone: 0.2, docID: "S-none-weak")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(
            RevenueRecognitionColumnNormalizer.warningNoneOfTheseOverridden))
        #expect(!publiclyServable(snapshot))
        #expect(!segmentLabels(snapshot).isEmpty)
    }

    /// 5. 7734 型: 海外計と構成行が合わない HTML は subtotal_mismatch NR。
    @Test func overseasSubtotalMismatchIsNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>29,122,646</td></tr>
              <tr><td>アジア</td><td>13,442,307</td></tr>
              <tr><td>北米</td><td>10,127,597</td></tr>
              <tr><td>欧州</td><td>2,143,634</td></tr>
              <tr><td>その他の地域</td><td>3,760,490</td></tr>
              <tr><td>海外合計</td><td>26,089,588</td></tr>
              <tr><td>連結売上高</td><td>55,212,234</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(55_212_234), docID: "S100YIB1-mismatch")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.subtotalMismatchWarning))
        #expect(!publiclyServable(snapshot))
    }

    /// 5. 7734 正しい海外計は公開する。
    @Test func matchingOverseasSubtotalPublishes() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>29,122,646</td></tr>
              <tr><td>アジア</td><td>13,442,307</td></tr>
              <tr><td>北米</td><td>10,127,597</td></tr>
              <tr><td>欧州</td><td>2,143,634</td></tr>
              <tr><td>その他の地域</td><td>376,049</td></tr>
              <tr><td>海外合計</td><td>26,089,588</td></tr>
              <tr><td>連結売上高</td><td>55,212,234</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(55_212_234), docID: "S100YIB1")
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot).contains("日本"))
        #expect(snapshot.rows.first { $0.labelRaw.contains("その他") }?.amount == yen(376_049))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 5. 分母が IS とも表小計とも合わないときは NR（fail-closed）。
    @Test func denominatorMismatchWithoutSubtotalIsNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>400,000</td></tr>
              <tr><td>海外</td><td>100,000</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(1_000_000), docID: "S-denom-nr")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(!publiclyServable(snapshot))
    }

    /// アサヒ型: 日本 / 海外の2区分。うち内数は出さない。
    @Test func asahiStyleJapanOverseasPublished() async throws {
        let html = """
            <p>当年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>対外部売上収益</td></tr>
              <tr><td>日本</td><td>1,281,768</td></tr>
              <tr><td>海外</td><td>1,229,340</td></tr>
              <tr><td>（うちオーストラリア）</td><td>500,000</td></tr>
              <tr><td>合計</td><td>2,511,108</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(2_511_108), docID: "S100QG09")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "海外"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(1_281_768))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// キヤノン型: 売上高と長期性資産が同じ表。売上行だけ公開し資産行は落とす。
    @Test func salesRowPreferredOverLongLivedAssets() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>米州</td><td>欧州</td><td>アジア・オセアニア</td><td>合計</td></tr>
              <tr><td>売上高</td><td>961,480</td><td>1,489,639</td><td>1,225,475</td><td>948,133</td><td>4,624,727</td></tr>
              <tr><td>長期性資産</td><td>1,027,857</td><td>800,000</td><td>400,000</td><td>300,000</td><td>2,527,857</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(4_624_727), docID: "S100XTLJ")
        let snapshot = try #require(snapshotOrNil)
        let labels = Set(segmentLabels(snapshot))
        #expect(labels.contains("日本"))
        #expect(labels.contains("米州"))
        #expect(!labels.contains("長期性資産"))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(961_480))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// フジックス型: 行ラベルが空の転置表（列=地域、唯一の数値行が売上）。
    @Test func unlabeledTransposedSalesRowPublishesRegions() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：千円）</p>
            <table>
              <tr><td></td><td></td><td></td><td></td><td>(単位：千円)</td></tr>
              <tr><td>日本</td><td>中国</td><td>アジア(中国除く)</td><td>その他の地域</td><td>合計</td></tr>
              <tr><td>4,249,123</td><td>743,000</td><td>442,000</td><td>41,000</td><td>5,475,123</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: 5_475_123 * 1_000, docID: "S100YHMW-unlabeled")
        let snapshot = try #require(snapshotOrNil)
        let labels = Set(segmentLabels(snapshot))
        #expect(labels.contains("日本"))
        #expect(labels.contains("中国"))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == 4_249_123_000.0)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// source: code=8439 fy_end=2026-03-31 doc_id=S100YDRI page=152 field=geography
    /// 8439 型: 親「欧米」の colspan 下に 米国 / アイルランド / その他。
    /// 既知地域名の先頭子だけ spanning として落ちない。兄弟列で 親 / 子 に戻す（Jev 不要）。
    @Test func nestedEuropeAmericaFirstChildKeepsParentAndChild() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td rowspan="2"></td>
                <td rowspan="2">日本</td>
                <td colspan="3">欧米</td>
                <td rowspan="2">アジア</td>
                <td rowspan="2">中南米</td>
                <td rowspan="2">合計</td>
              </tr>
              <tr>
                <td>米国</td><td>アイルランド</td><td>その他</td>
              </tr>
              <tr>
                <td>売上高</td>
                <td>959,867</td><td>346,448</td><td>12,696</td><td>45,254</td>
                <td>38,695</td><td>54,708</td><td>1,457,670</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(1_457_670), docID: "S100YDRI")
        let snapshot = try #require(snapshotOrNil)
        #expect(
            Set(segmentLabels(snapshot))
                == Set(["日本", "欧米/米国", "欧米/アイルランド", "欧米/その他", "アジア", "中南米"]))
        #expect(snapshot.rows.first { $0.labelRaw == "欧米/米国" }?.amount == yen(346_448))
        #expect(snapshot.rows.first { $0.labelRaw == "欧米" } == nil)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(959_867))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 兄弟が無い入れ子（親「欧米」の下に「米国」だけ）は Jev が 親 / 子 を選ぶ。
    @Test func isolatedNestedGeographyHeaderKeepsParentAndChildViaJev() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td rowspan="2">日本</td>
                <td>欧米</td>
                <td rowspan="2">合計</td>
              </tr>
              <tr><td>米国</td></tr>
              <tr>
                <td>100</td><td>200</td><td>300</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(300), docID: "S-isolated-eu",
            nestedHeaderSelected: NestedGeographyHeaderJevPicker.keepParentAndChild)
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "欧米/米国"]))
        #expect(snapshot.rows.first { $0.labelRaw == "欧米/米国" }?.amount == yen(200))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 兄弟が無い入れ子で Jev が合意できないときは親ラベルのまま needs_review。
    @Test func isolatedNestedGeographyHeaderFailsClosedToNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td rowspan="2">日本</td>
                <td>欧米</td>
                <td rowspan="2">合計</td>
              </tr>
              <tr><td>米国</td></tr>
              <tr>
                <td>100</td><td>200</td><td>300</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(300), docID: "S-isolated-eu-fail",
            nestedHeaderFail: true)
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot).contains("欧米"))
        #expect(!segmentLabels(snapshot).contains("欧米/米国"))
        #expect(snapshot.needsReview)
        #expect(
            snapshot.warnings.contains(
                GeographyBreakdownLLMNormalizer.warningNestedGeographyHeaderUnresolved))
        #expect(!publiclyServable(snapshot))
    }

    /// 7734 型: 日本 × 海外内訳（アジア/北米/欧州/その他）× 連結の入れ子見出し。
    /// Ⅰ売上高行を転置し、海外合計・連結は subtotal。
    @Test func nestedJapanOverseasConsolidatedPublishesLeaves() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td rowspan="2"></td>
                <td rowspan="2">日本</td>
                <td colspan="5">海外売上高</td>
                <td rowspan="2">連結売上高</td>
              </tr>
              <tr>
                <td>アジア</td><td>北米</td><td>欧州</td><td>その他の地域</td><td>合計</td>
              </tr>
              <tr>
                <td>Ⅰ売上高（千円）</td>
                <td>29,122,646</td><td>13,442,307</td><td>10,127,597</td>
                <td>2,143,634</td><td>376,049</td><td>26,089,588</td><td>55,212,234</td>
              </tr>
              <tr>
                <td>Ⅱ連結売上高に占める割合（％）</td>
                <td>52.7</td><td>24.3</td><td>18.3</td><td>3.9</td><td>0.7</td><td>47.3</td><td>100</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: 55_212_234 * 1_000, docID: "S100YIB1-nested")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "アジア", "北米", "欧州", "その他の地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == 29_122_646_000.0)
        #expect(snapshot.rows.first { $0.labelRaw == "アジア" }?.amount == 13_442_307_000.0)
        #expect(!segmentLabels(snapshot).contains { $0.contains("合計") || $0.contains("連結") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 177A 型: 日本 | 海外（アジア/欧州）の入れ子。葉のアジア/欧州を出す。
    @Test func nestedOverseasLeavesDropCoarseOverseasParent() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：千円）</p>
            <table>
              <tr>
                <td rowspan="2">日本</td>
                <td colspan="2">海外</td>
                <td rowspan="2">合計</td>
              </tr>
              <tr><td>アジア</td><td>欧州</td></tr>
              <tr>
                <td>3,963,534</td><td>975,040</td><td>450</td><td>4,939,025</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: 4_939_025 * 1_000, docID: "S100YB5D")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "アジア", "欧州"]))
        #expect(snapshot.rows.first { $0.labelRaw == "アジア" }?.amount == 975_040_000.0)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 1514 型: その他の地域（豪州 / その他）。豪州は葉、残余は親とつなげる。
    @Test func nestedOtherRegionAustraliaAndResidual() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td rowspan="2">日本</td>
                <td colspan="2">その他の地域</td>
                <td rowspan="2">合計</td>
              </tr>
              <tr><td>豪州</td><td>その他</td></tr>
              <tr>
                <td>14,386</td><td>8,182</td><td>30</td><td>22,599</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(22_599), docID: "S100TVLR")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "豪州", "その他の地域その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "豪州" }?.amount == yen(8_182))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 1887 型: 行が前期/当期、列が地域。当期行を転置する。
    @Test func periodAsRowsPrefersCurrentYear() async throws {
        let html = """
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>アジア</td><td>合計</td></tr>
              <tr>
                <td>前連結会計年度(自 2024年６月１日 至 2025年５月31日)</td>
                <td>113,009</td><td>10,339</td><td>123,349</td>
              </tr>
              <tr>
                <td>当連結会計年度(自 2025年６月１日 至 2026年５月31日)</td>
                <td>121,492</td><td>13,715</td><td>135,207</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(135_207), docID: "S100YXXI")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "アジア"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(121_492))
        #expect(snapshot.rows.first { $0.labelRaw == "アジア" }?.amount == yen(13_715))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 3659 型: 行=地域、列=事業別＋合計。合計列の金額を公開する。
    @Test func regionRowsBusinessColumnsUseTotalColumn() async throws {
        let html = """
            <p>当連結会計年度(自 2025年1月1日 至 2025年12月31日)</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td><td colspan="3">事業別の売上収益</td><td rowspan="2">合計</td>
              </tr>
              <tr>
                <td></td><td>PCオンライン</td><td>モバイル</td><td>その他</td>
              </tr>
              <tr><td>日本</td><td>8,235</td><td>5,733</td><td>46</td><td>14,014</td></tr>
              <tr><td>韓国</td><td>186,830</td><td>60,122</td><td>3,021</td><td>249,973</td></tr>
              <tr><td>中国</td><td>59,283</td><td>50,209</td><td>21</td><td>109,513</td></tr>
              <tr>
                <td>北米及び欧州</td><td>61,139</td><td>7,218</td><td>225</td><td>68,582</td>
              </tr>
              <tr><td>その他</td><td>19,826</td><td>12,000</td><td>1,194</td><td>33,020</td></tr>
              <tr><td>合計</td><td>335,313</td><td>135,282</td><td>4,507</td><td>475,102</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(475_102), docID: "S100XSM4")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "韓国", "中国", "北米及び欧州", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "韓国" }?.amount == yen(249_973))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(14_014))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6875 型: 先頭行が「(1) 売上高」の単位見出し。列0の日本を落とさない。
    @Test func sectionSalesHeaderKeepsJapanColumn() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr><td>(1) 売上高</td><td></td><td></td><td>（単位：千円）</td></tr>
              <tr><td>日本</td><td>台湾</td><td>その他</td><td>合計</td></tr>
              <tr>
                <td>70,611,521</td><td>9,577,883</td><td>3,625,381</td><td>83,814,786</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: 83_814_786 * 1_000, docID: "S100O9OH")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "台湾", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == 70_611_521_000.0)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 4575 型: 米国のみの転置表のあとに主要顧客表があっても地域表を使う。
    @Test func singleUnitedStatesTableIgnoresFollowingCustomerTable() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：千円）</p>
            <table>
              <tr><td>米国</td><td>合計</td></tr>
              <tr><td>108,945</td><td>108,945</td></tr>
            </table>
            <table>
              <tr><td>顧客の氏名または名称</td><td>売上高</td><td>関連するセグメント名</td></tr>
              <tr><td>Stemline Therapeutics, Inc.</td><td>108,945</td><td>医薬品事業</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: 108_945 * 1_000, docID: "S100MHTV")
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot) == ["米国"])
        #expect(snapshot.rows.first { $0.labelRaw == "米国" }?.amount == 108_945_000.0)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 7211 型: 空の売上高見出しの下に顧客契約行と外部顧客合計行。うち米国列は落とす。
    @Test func emptySalesHeaderUsesExternalCustomerSubtotalAndDropsOfWhichUS() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td><td>日本</td><td>北米</td><td>北米</td>
                <td>欧州</td><td>アジア</td><td>オセアニア</td><td>その他</td><td>合計</td>
              </tr>
              <tr>
                <td></td><td></td><td></td><td>内、米国</td>
                <td></td><td></td><td></td><td></td><td></td>
              </tr>
              <tr>
                <td>売上高</td><td></td><td></td><td></td><td></td><td></td><td></td><td></td><td></td>
              </tr>
              <tr>
                <td>外部顧客に対する売上高</td>
                <td></td><td></td><td></td><td></td><td></td><td></td><td></td><td></td>
              </tr>
              <tr>
                <td>顧客との契約から生じる収益</td>
                <td>638,986</td><td>661,310</td><td>373,349</td><td>211,992</td>
                <td>623,566</td><td>286,015</td><td>452,846</td><td>2,874,718</td>
              </tr>
              <tr>
                <td>その他の収益</td>
                <td>20,414</td><td>405</td><td>405</td><td>－</td>
                <td>978</td><td>19</td><td>－</td><td>21,818</td>
              </tr>
              <tr>
                <td></td><td>659,400</td><td>661,715</td><td>373,754</td><td>211,992</td>
                <td>624,545</td><td>286,035</td><td>452,846</td><td>2,896,536</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(2_896_536), docID: "S100YCMC")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "北米", "欧州", "アジア", "オセアニア", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(659_400))
        #expect(!segmentLabels(snapshot).contains("米国"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6963 型: 見出しが「日 本」「合 計」。空白を潰して日本を残し合計列で転置する。
    @Test func spacedJapanAndTotalHeadersPublishChina() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr><td>日 本</td><td>中国</td><td>その他</td><td>合 計</td></tr>
              <tr><td>145,144</td><td>146,600</td><td>189,402</td><td>481,148</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(481_148), docID: "S100YF41")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "中国", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "中国" }?.amount == yen(146_600))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 9412 型: 国内|海外|計 の2行表。海外列を全社列にしない。
    @Test func japanOverseasTwoRowTableKeepsOverseas() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td>国内</td><td>海外</td><td>計</td></tr>
              <tr><td>114,902</td><td>12,682</td><td>127,584</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(127_584), docID: "S100YBNS")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["国内", "海外"]))
        #expect(snapshot.rows.first { $0.labelRaw == "海外" }?.amount == yen(12_682))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 8031 型: 列見出しが「日本（百万円）」。単位付き地域名を落とさない。
    @Test func regionHeadersWithYenUnitSuffixPublishDestinations() async throws {
        let html = """
            <p>当連結会計年度（2025年4月1日から2026年3月31日まで）</p>
            <table>
              <tr>
                <td></td>
                <td>日本（百万円）</td><td>シンガポール（百万円）</td>
                <td>アメリカ（百万円）</td><td>オーストラリア（百万円）</td>
                <td>その他（百万円）</td><td>連結合計（百万円）</td>
              </tr>
              <tr>
                <td>収益</td>
                <td>7,084,345</td><td>2,431,669</td><td>1,167,690</td>
                <td>767,524</td><td>2,543,994</td><td>13,995,222</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(13_995_222), docID: "S100YAVT")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "シンガポール", "アメリカ", "オーストラリア", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(7_084_345))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6645 型: 国別の残余表より、地域列の外部顧客売上表を使う。
    @Test func destinationSalesTablePreferredOverCountryRemainder() async throws {
        let html = """
            <p>３．当連結会計年度および翌連結会計年度以降の収益の金額を理解するための情報</p>
            <table>
              <tr><td></td><td>第89期（百万円）</td></tr>
              <tr><td>国内</td><td>8,183</td></tr>
              <tr><td>海外</td><td></td></tr>
              <tr><td>中国</td><td>8,572</td></tr>
              <tr><td>オランダ</td><td>1,024</td></tr>
              <tr><td>その他</td><td>3,066</td></tr>
              <tr><td>海外合計</td><td>12,662</td></tr>
              <tr><td>合計</td><td>20,845</td></tr>
            </table>
            <p>第89期（自 2025年4月1日 至 2026年3月31日）（単位：百万円）</p>
            <table>
              <tr>
                <td></td><td>日本</td><td>米州</td><td>欧州</td>
                <td>中華圏</td><td>東南アジア他</td><td>直接輸出</td><td>連結</td>
              </tr>
              <tr>
                <td>外部顧客に対する売上高</td>
                <td>348,638</td><td>73,283</td><td>116,770</td>
                <td>144,131</td><td>82,039</td><td>2,490</td><td>767,351</td>
              </tr>
              <tr>
                <td>有形固定資産</td>
                <td>75,657</td><td>2,485</td><td>4,004</td>
                <td>13,888</td><td>7,038</td><td>－</td><td>103,072</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(767_351), docID: "S100YG81")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州", "欧州", "中華圏", "東南アジア他", "直接輸出"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(348_638))
        #expect(!segmentLabels(snapshot).contains("オランダ"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6301 型: 行=事業・列=地域。連結列の事業行ではなく地域の計を公開する。
    @Test func productRowsByRegionColumnsPublishRegionTotals() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td><td></td><td></td><td></td><td></td><td>（百万円）</td>
              </tr>
              <tr>
                <td></td><td>米州</td><td>欧州・アフリカ・中近東</td>
                <td>オセアニア・アジア※・CIS</td><td>日本</td><td>連結</td>
              </tr>
              <tr>
                <td>建設機械・車両</td>
                <td>1,824,091</td><td>712,698</td><td>944,795</td><td>314,516</td><td>3,796,100</td>
              </tr>
              <tr>
                <td>リテールファイナンス</td>
                <td>70,906</td><td>13,972</td><td>14,154</td><td>1,488</td><td>100,520</td>
              </tr>
              <tr>
                <td>産業機械他</td>
                <td>38,674</td><td>12,417</td><td>76,461</td><td>108,579</td><td>236,131</td>
              </tr>
              <tr>
                <td>計</td>
                <td>1,933,671</td><td>739,087</td><td>1,035,410</td><td>424,583</td><td>4,132,751</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(4_132_751), docID: "S100YD25")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["米州", "欧州・アフリカ・中近東", "オセアニア・アジア・CIS", "日本"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(424_583))
        #expect(!segmentLabels(snapshot).contains("リテールファイナンス"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 8591 型: 営業収益行を使い、税引前当期純利益や長期性資産は出さない。
    @Test func operatingRevenuePreferredOverPretaxProfitAndPpe() async throws {
        let html = """
            <p>当連結会計年度末</p>
            <table>
              <tr>
                <td>当連結会計年度</td><td>当連結会計年度</td>
                <td>当連結会計年度</td><td>当連結会計年度</td><td>当連結会計年度</td>
              </tr>
              <tr>
                <td></td>
                <td>日本（百万円）</td><td>米州地域（百万円）</td>
                <td>その他海外（百万円）</td><td>連結合計（百万円）</td>
              </tr>
              <tr>
                <td>営業収益</td>
                <td>2,423,388</td><td>405,209</td><td>502,234</td><td>3,330,831</td>
              </tr>
              <tr>
                <td>税引前当期純利益</td>
                <td>442,322</td><td>35,156</td><td>213,953</td><td>691,431</td>
              </tr>
              <tr>
                <td>長期性資産残高</td>
                <td>1,961,020</td><td>70,896</td><td>1,277,096</td><td>3,309,012</td>
              </tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(3_330_831), docID: "S100YG5L")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州地域", "その他海外"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(2_423_388))
        #expect(!segmentLabels(snapshot).contains("税引前当期純利益"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 2413 型: (うち米国) を落としても その他 は残す。
    @Test func ofWhichUnitedStatesKeepsOtherResidual() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度</td>
                <td>当連結会計年度</td>
              </tr>
              <tr><td>日本</td><td>195,870</td><td>254,181</td></tr>
              <tr><td>北米</td><td>37,970</td><td>37,897</td></tr>
              <tr><td>(うち米国)</td><td>(37,182)</td><td>(37,220)</td></tr>
              <tr><td>欧州</td><td>33,692</td><td>38,201</td></tr>
              <tr><td>その他</td><td>17,368</td><td>21,084</td></tr>
              <tr><td>合計</td><td>284,900</td><td>351,363</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(351_363), docID: "S100YJ25")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "北米", "欧州", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "その他" }?.amount == yen(21_084))
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(37_220))
        #expect(!segmentLabels(snapshot).contains { $0.contains("米国") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 4507 型: 北米とうちアメリカが同額でも北米を残す。
    @Test func ofWhichAmericaEqualToNorthAmericaKeepsParent() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度</td>
                <td>当連結会計年度</td>
              </tr>
              <tr><td>日本</td><td>130,003</td><td>152,107</td></tr>
              <tr><td>欧州</td><td>265,673</td><td>298,810</td></tr>
              <tr><td>うち、イギリス</td><td>245,512</td><td>266,860</td></tr>
              <tr><td>北米</td><td>23,437</td><td>33,088</td></tr>
              <tr><td>うち、アメリカ</td><td>23,437</td><td>33,088</td></tr>
              <tr><td>その他</td><td>19,154</td><td>15,670</td></tr>
              <tr><td>合計</td><td>438,268</td><td>499,677</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(499_677), docID: "S100YF57")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "欧州", "北米", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "北米" }?.amount == yen(33_088))
        let america = try #require(ofWhichDetail(snapshot, group: "北米", category: "アメリカ"))
        #expect(america.amount == yen(33_088))
        let uk = try #require(ofWhichDetail(snapshot, group: "欧州", category: "イギリス"))
        #expect(uk.amount == yen(266_860))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 7752 型: 同じ表の非流動資産ブロックを落とす。
    @Test func salesBlockPreferredOverTrailingNoncurrentAssets() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td><td></td>
                <td>前連結会計年度</td><td></td>
                <td>当連結会計年度</td>
              </tr>
              <tr><td>売上高：</td><td></td><td></td><td></td><td></td></tr>
              <tr><td>日本</td><td></td><td>963,276</td><td></td><td>1,051,655</td></tr>
              <tr><td>米州</td><td></td><td>687,066</td><td></td><td>654,677</td></tr>
              <tr><td>欧州・中東・アフリカ</td><td></td><td>648,071</td><td></td><td>672,620</td></tr>
              <tr><td>その他地域</td><td></td><td>229,463</td><td></td><td>229,362</td></tr>
              <tr><td>合計</td><td></td><td>2,527,876</td><td></td><td>2,608,314</td></tr>
              <tr><td>非流動資産：</td><td></td><td></td><td></td><td></td></tr>
              <tr><td>日本</td><td></td><td>400,000</td><td></td><td>410,000</td></tr>
              <tr><td>米州</td><td></td><td>50,000</td><td></td><td>51,000</td></tr>
              <tr><td>その他地域</td><td></td><td>60,000</td><td></td><td>61,468</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(2_608_314), docID: "S100YBFF")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州", "欧州・中東・アフリカ", "その他地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(1_051_655))
        #expect(!segmentLabels(snapshot).contains { $0.contains("非流動資産") })
        #expect(!segmentLabels(snapshot).contains { $0.contains("売上高") })
        #expect(!segmentLabels(snapshot).contains { $0.contains("米国") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 7752 実表: 売上高ブロック末尾の「上記米州のうち米国」は米州の subtotal。非流動資産は落とす。
    @Test func ofWhichUnitedStatesUnderSalesHeadingIsKeptAsSubtotal() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td><td></td>
                <td>前連結会計年度</td><td></td>
                <td>当連結会計年度</td>
              </tr>
              <tr><td>売上高：</td><td></td><td></td><td></td><td></td></tr>
              <tr><td>日本</td><td></td><td>963,276</td><td></td><td>1,051,655</td></tr>
              <tr><td>米州</td><td></td><td>687,066</td><td></td><td>654,677</td></tr>
              <tr><td>欧州・中東・アフリカ</td><td></td><td>648,071</td><td></td><td>672,620</td></tr>
              <tr><td>その他地域</td><td></td><td>229,463</td><td></td><td>229,362</td></tr>
              <tr><td>合計</td><td></td><td>2,527,876</td><td></td><td>2,608,314</td></tr>
              <tr><td>上記米州のうち米国</td><td></td><td>578,293</td><td></td><td>579,188</td></tr>
              <tr><td>非流動資産：</td><td></td><td></td><td></td><td></td></tr>
              <tr><td>日本</td><td></td><td>318,961</td><td></td><td>325,463</td></tr>
              <tr><td>カナダ</td><td></td><td>50,000</td><td></td><td>51,000</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(2_608_314), docID: "S100YBFF")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州", "欧州・中東・アフリカ", "その他地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(1_051_655))
        let us = try #require(ofWhichDetail(snapshot, group: "米州", category: "米国"))
        #expect(us.amount == yen(579_188))
        #expect(!segmentLabels(snapshot).contains { $0.contains("米国") })
        #expect(!segmentLabels(snapshot).contains("カナダ"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    private static let yamahaGeographyHTML = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度（自 2024年１月１日 至 2024年12月31日）</td>
                <td>当連結会計年度（自 2025年１月１日 至 2025年12月31日）</td>
              </tr>
              <tr><td>日本</td><td>162,636</td><td>155,330</td></tr>
              <tr><td>北米</td><td>607,654</td><td>546,655</td></tr>
              <tr><td>（うち米国）</td><td>（552,485）</td><td>（504,009）</td></tr>
              <tr><td>欧州</td><td>349,923</td><td>345,782</td></tr>
              <tr><td>アジア</td><td>1,006,141</td><td>1,016,748</td></tr>
              <tr><td>（うちインドネシア）</td><td>（309,185）</td><td>（309,462）</td></tr>
              <tr><td>その他</td><td>449,822</td><td>469,686</td></tr>
              <tr><td>合計</td><td>2,576,179</td><td>2,534,203</td></tr>
            </table>
            """

    /// 7272 型: 当期列を取り、（うち米国）（うちインドネシア）は親の subtotal。その他は残す。
    @Test func yamahaOfWhichKeepsOtherAndCurrentYear() async throws {
        let (snapshotOrNil, _) = await normalize(
            html: Self.yamahaGeographyHTML, sales: yen(2_534_203), docID: "S100XRTH",
            assignCurrentPeriod: false)
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "北米", "欧州", "アジア", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(155_330))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount != yen(137_712))
        #expect(snapshot.rows.first { $0.labelRaw == "その他" }?.amount == yen(469_686))
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(504_009))
        let indonesia = try #require(ofWhichDetail(snapshot, group: "アジア", category: "インドネシア"))
        #expect(indonesia.amount == yen(309_462))
        #expect(!segmentLabels(snapshot).contains { $0.contains("米国") })
        #expect(!segmentLabels(snapshot).contains { $0.contains("インドネシア") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(!snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
    }

    /// 7272: キャプションに 当 があっても前期列は候補から外す。
    @Test func yamahaPriorYearColumnIsNotOffered() throws {
        let tables = BreakdownExtractor.allTablesFromHtml(
            Self.yamahaGeographyHTML, defaultHeading: "地域ごとの情報")
        #expect(!tables.isEmpty)
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        let columns = RevenueRecognitionCandidates.amountColumns(in: parsed)
        let offered = GeographyBreakdownLLMNormalizer.offeredColumns(columns, tables: parsed)
        #expect(!offered.isEmpty)
        #expect(offered.allSatisfy { column in
            let table = parsed.first { $0.tableIndex == column.tableIndex }!
            return !RevenueRecognitionColumnNormalizer.isPriorOnlyColumn(column, table: table)
        })
        #expect(offered.contains { $0.header.contains("当連結会計年度") })
        #expect(!offered.contains { column in
            column.header.contains("前連結会計年度") && !column.header.contains("当連結会計年度")
        })
    }

    /// 7272: 前期列を選ぶと金額は 162,636 になり、決定論で NR（最終判定の correct では覆さない）。
    @Test func yamahaPriorYearColumnStaysNeedsReviewEvenIfReviewSaysCorrect() async throws {
        let (snapshotOrNil, _) = await normalize(
            html: Self.yamahaGeographyHTML, sales: yen(2_534_203),
            selected: "t0_c1", confidence: 0.99,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.99, docID: "S100XRTH-prior",
            assignCurrentPeriod: false)
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(162_636))
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
        #expect(!publiclyServable(snapshot))
    }

    /// 最終判定: 前期列金額は confident wrong で公開しない。
    @Test func finalReviewDemotesPriorYearAmounts() async throws {
        let (snapshotOrNil, audit) = await normalize(
            html: Self.yamahaGeographyHTML, sales: yen(2_534_203),
            selected: "t0_c1", confidence: 0.99,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewWrong,
            reviewProbability: 0.95, docID: "S100XRTH-review-prior",
            assignCurrentPeriod: false)
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(162_636))
        #expect(snapshot.needsReview)
        #expect(!publiclyServable(snapshot))
        #expect(snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
        let asked = audit?.jev?.calls.contains {
            $0.question == OpenRouterSegmentNoteDecider.reviewDecisionQuestion
        }
        #expect(asked == false || snapshot.warnings.contains(
            GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
    }

    /// 原本 S100XRTH の当期列 155,330 に、訂正 130 の 137,712 を載せると不一致（NR）。
    @Test func yamahaStaleAmountsMismatchSelectedColumn() throws {
        let tables = BreakdownExtractor.allTablesFromHtml(
            Self.yamahaGeographyHTML, defaultHeading: "地域ごとの情報")
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        let table = try #require(parsed.first)
        let current = try #require(
            RevenueRecognitionCandidates.amountColumns(in: parsed).first {
                $0.header.contains("当連結会計年度")
            })
        let stale: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: yen(137_712), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: yen(579_929), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "欧州", amount: yen(331_041), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: yen(1_016_543), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: yen(468_976), share: nil, profit: nil, rowKind: "segment"),
        ]
        #expect(
            GeographyBreakdownLLMNormalizer.extractedMismatchesSelectedColumn(
                rows: stale, table: table, selectedColumn: current, multiplier: Financial.millionYen))
        #expect(
            !GeographyBreakdownLLMNormalizer.extractedMatchesPriorYearColumn(
                rows: stale, table: table, selectedColumn: current, multiplier: Financial.millionYen))
        let currentRows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: yen(155_330), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: yen(546_655), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "欧州", amount: yen(345_782), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: yen(1_016_748), share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: yen(469_686), share: nil, profit: nil, rowKind: "segment"),
        ]
        #expect(
            !GeographyBreakdownLLMNormalizer.extractedMismatchesSelectedColumn(
                rows: currentRows, table: table, selectedColumn: current,
                multiplier: Financial.millionYen))
    }

    /// 7272 訂正 130 S100YTNF: 仕向地の当期 日本 137,712 は公開してよい（原本 120 の 155,330 ではない）。
    @Test func yamahaAmendedDestinationCurrentYearIs137712() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度（自 2024年１月１日 至 2024年12月31日）</td>
                <td>当連結会計年度（自 2025年１月１日 至 2025年12月31日）</td>
              </tr>
              <tr><td>日本</td><td>141,221</td><td>137,712</td></tr>
              <tr><td>北米</td><td>638,406</td><td>579,929</td></tr>
              <tr><td>（うち米国）</td><td>（572,571）</td><td>（527,812）</td></tr>
              <tr><td>欧州</td><td>341,778</td><td>331,041</td></tr>
              <tr><td>アジア</td><td>1,007,166</td><td>1,016,543</td></tr>
              <tr><td>（うちインドネシア）</td><td>（309,185）</td><td>（309,462）</td></tr>
              <tr><td>その他</td><td>447,605</td><td>468,976</td></tr>
              <tr><td>合計</td><td>2,576,179</td><td>2,534,203</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(2_534_203), docID: "S100YTNF",
            assignCurrentPeriod: false)
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "北米", "欧州", "アジア", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(137_712))
        #expect(snapshot.rows.first { $0.labelRaw == "北米" }?.amount == yen(579_929))
        #expect(snapshot.rows.first { $0.labelRaw == "その他" }?.amount == yen(468_976))
        let us = try #require(ofWhichDetail(snapshot, group: "北米", category: "米国"))
        #expect(us.amount == yen(527_812))
        let indonesia = try #require(ofWhichDetail(snapshot, group: "アジア", category: "インドネシア"))
        #expect(indonesia.amount == yen(309_462))
        #expect(!segmentLabels(snapshot).contains { $0.contains("米国") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(!snapshot.warnings.contains(
            GeographyBreakdownLLMNormalizer.warningSelectedColumnMismatch))
        #expect(!snapshot.warnings.contains(
            GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
    }

    /// 2146 / 1968 型: 前期だけの地域表は当期内訳にしない。
    @Test func priorOnlyRegionTableIsNotPublished() async throws {
        let html = """
            <p>前連結会計年度</p>
            <table>
              <tr><td>日本</td><td>ベトナム</td><td>合計</td></tr>
              <tr><td>165,591</td><td>29,157</td><td>194,748</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "前期" }
        let (snapshot, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(194_748),
            decider: FakeRevenueRecognitionColumnDecider(confidence: 0.9),
            fiscalYearEnd: "2026-03-31",
            docID: "S100YKK1")
        #expect(snapshot == nil)
    }

    /// 1887 S100YXXI: Prior コンテキストの比較表でも当期行 121,492 を公開する。
    @Test func priorContextComparativeTablePublishesCurrentRow() async throws {
        let html = """
            <table>
              <tr><td></td><td>日本</td><td>アジア</td><td>合計</td></tr>
              <tr><td>前連結会計年度(自2024年６月１日至2025年５月31日)</td><td>113,009</td><td>10,339</td><td>123,349</td></tr>
              <tr><td>当連結会計年度(自2025年６月１日至2026年５月31日)</td><td>121,492</td><td>13,715</td><td>135,207</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "前期" }
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(135_207),
            decider: FakeRevenueRecognitionColumnDecider(confidence: 0.9),
            fiscalYearEnd: "2026-05-31",
            docID: "S100YXXI")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(121_492))
        #expect(snapshot.rows.first { $0.labelRaw == "アジア" }?.amount == yen(13_715))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(!snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
    }

    /// 4568 S100YEY0: 列=地域・行=期間の比較表。当期 日本 580,112。
    @Test func priorContextRegionColumnsPublishCurrentPeriodRow() async throws {
        let html = """
            <table>
              <tr>
                <td></td><td>日本</td><td>米国</td><td>欧州</td><td>その他</td><td>連結</td>
              </tr>
              <tr>
                <td>前連結会計年度（自 2024年４月１日 至 2025年３月31日）</td>
                <td>583,802</td><td>642,215</td><td>418,211</td><td>242,026</td><td>1,886,256</td>
              </tr>
              <tr>
                <td>当連結会計年度（自 2025年４月１日 至 2026年３月31日）</td>
                <td>580,112</td><td>749,401</td><td>497,375</td><td>296,155</td><td>2,123,045</td>
              </tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "前期" }
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(2_123_045),
            decider: FakeRevenueRecognitionColumnDecider(confidence: 0.9),
            fiscalYearEnd: "2026-03-31",
            docID: "S100YEY0")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(580_112))
        #expect(snapshot.rows.first { $0.labelRaw == "米国" }?.amount == yen(749_401))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(!snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn))
    }

    /// 1968 S100TU63 型: 前期の日本/アジアは当期内訳にしない。
    @Test func taiheiPriorOnlyJapanAsiaIsNotPublished() async throws {
        let html = """
            <p>前連結会計年度</p>
            <table>
              <tr><td>日本</td><td>アジア</td><td>合計</td></tr>
              <tr><td>112,974</td><td>12,799</td><td>125,774</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "前期" }
        let (snapshot, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(125_774),
            decider: FakeRevenueRecognitionColumnDecider(confidence: 0.9),
            fiscalYearEnd: "2026-03-31",
            docID: "S100TU63")
        #expect(snapshot == nil)
    }

    /// 2146 型: 当期の地域列があれば日本/ベトナムを公開する。
    @Test func currentYearRegionColumnsPublishJapanVietnam() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr><td>日本</td><td>ベトナム</td><td>合計</td></tr>
              <tr><td>165,591</td><td>29,157</td><td>194,748</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(194_748), docID: "S100W94T")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "ベトナム"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(165_591))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6758 型: 売上高表を残し、日付列の非流動資産表を落とす。
    @Test func salesTablePreferredOverPpeDateColumns() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr><td>項目</td><td>2024年度</td><td>2025年度</td></tr>
              <tr><td></td><td>金額（百万円）</td><td>金額（百万円）</td></tr>
              <tr><td>売上高：</td><td></td><td></td></tr>
              <tr><td>日本</td><td>1,322,209</td><td>1,333,202</td></tr>
              <tr><td>米国</td><td>4,127,795</td><td>4,064,440</td></tr>
              <tr><td>欧州</td><td>2,630,934</td><td>2,826,805</td></tr>
              <tr><td>中国</td><td>1,244,115</td><td>1,428,677</td></tr>
              <tr><td>アジア・太平洋地域</td><td>1,640,582</td><td>1,694,889</td></tr>
              <tr><td>その他地域</td><td>1,069,282</td><td>1,131,607</td></tr>
              <tr><td>計</td><td>12,034,917</td><td>12,479,620</td></tr>
            </table>
            <table>
              <tr><td>項目</td><td>2025年３月31日</td><td>2026年３月31日</td></tr>
              <tr><td></td><td>金額（百万円）</td><td>金額（百万円）</td></tr>
              <tr><td>非流動資産（有形固定資産、使用権資産、のれん、コンテンツ資産及びその他の無形資産）：</td><td></td><td></td></tr>
              <tr><td>日本</td><td>2,090,652</td><td>1,919,158</td></tr>
              <tr><td>米国</td><td>2,915,183</td><td>3,328,940</td></tr>
              <tr><td>欧州</td><td>989,679</td><td>1,119,027</td></tr>
              <tr><td>計</td><td>6,000,000</td><td>6,500,000</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(12_479_620), docID: "S100YE2C")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米国", "欧州", "中国", "アジア・太平洋地域", "その他地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(1_333_202))
        #expect(!segmentLabels(snapshot).contains { $0.contains("2026") })
        #expect(!segmentLabels(snapshot).contains { $0.contains("金額") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 8058 型: 同じ表の非流動資産ブロック（カナダ等）を落とす。
    @Test func trailingNoncurrentAssetCountriesDropped() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度（百万円）</td>
                <td>当連結会計年度（百万円）</td>
              </tr>
              <tr><td>収益</td><td></td><td></td></tr>
              <tr><td>日本</td><td>9,134,688</td><td>8,939,316</td></tr>
              <tr><td>アメリカ</td><td>3,007,521</td><td>3,475,425</td></tr>
              <tr><td>シンガポール</td><td>1,735,868</td><td>1,953,592</td></tr>
              <tr><td>オーストラリア</td><td>821,561</td><td>805,608</td></tr>
              <tr><td>オランダ</td><td>735,358</td><td>728,806</td></tr>
              <tr><td>その他</td><td>3,182,605</td><td>3,013,248</td></tr>
              <tr><td>合計</td><td>18,617,601</td><td>18,915,995</td></tr>
              <tr><td>非流動資産（金融資産、繰延税金資産及び退職後給付資産を除く）</td><td></td><td></td></tr>
              <tr><td>オーストラリア</td><td>1,034,247</td><td>1,206,418</td></tr>
              <tr><td>カナダ</td><td>685,263</td><td>986,344</td></tr>
              <tr><td>日本</td><td>899,941</td><td>920,373</td></tr>
              <tr><td>オランダ</td><td>788,580</td><td>903,080</td></tr>
              <tr><td>その他</td><td>1,002,738</td><td>1,248,177</td></tr>
              <tr><td>合計</td><td>4,410,769</td><td>5,264,392</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(18_915_995), docID: "S100YB25")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "アメリカ", "シンガポール", "オーストラリア", "オランダ", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(8_939_316))
        #expect(!segmentLabels(snapshot).contains("カナダ"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 8604 型（野村 S100YC5C［地域別情報］の実表どおり）: 1つの表に
    /// 「収益合計（金融費用控除後）：」と「税引前当期純利益（△損失）：」の指標セクションが縦に積まれ、
    /// 同じ地域ラベル・「連　結」が二度出る。先の売上セクションだけ残し、後続セクションの
    /// 連結 539,821 を小計にしない。損益計算書売上は総額「収益合計」4,758,486 で、表は純収益
    /// （金融費用控除後）なので、分母と被覆率は表の総合計「連　結」2,167,713 で見る。
    @Test func duplicateRegionLabelsKeepFirstSalesBlock() async throws {
        let html = Self.nomuraGeographyHTML
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "［地域別情報］")
        tables[0].period = "当期"
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(4_758_486),
            decider: FakeRevenueRecognitionColumnDecider(containing: "2026年"),
            fiscalYearEnd: "2026-03-31",
            docID: "S100YC5C",
            salesLabel: "収益合計")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州", "欧州", "アジア・オセアニア"]))
        #expect(snapshot.rows.filter { $0.labelRaw == "日本" && $0.rowKind == "segment" }.count == 1)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(1_087_778))
        #expect(snapshot.rows.first { $0.labelRaw == "米州" }?.amount == yen(669_998))
        #expect(snapshot.rows.first { $0.labelRaw == "欧州" }?.amount == yen(261_522))
        #expect(snapshot.rows.first { $0.labelRaw == "アジア・オセアニア" }?.amount == yen(148_415))
        #expect(!snapshot.rows.contains { $0.amount == yen(539_821) })
        #expect(snapshot.denominator == yen(2_167_713))
        #expect(!snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.subtotalMismatchWarning))
        #expect(!snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 野村 S100YC5C［地域別情報］の表（金額は原本どおり）。
    static let nomuraGeographyHTML = """
        <p>［地域別情報］</p>
        <table>
          <tr><td></td><td></td><td></td><td>（単位：百万円）</td></tr>
          <tr><td></td><td>2025年３月期</td><td></td><td>2026年３月期</td></tr>
          <tr><td>収益合計（金融費用控除後）(1)：</td><td></td><td></td><td></td></tr>
          <tr><td>米　州</td><td>589,122</td><td></td><td>669,998</td></tr>
          <tr><td>欧　州</td><td>375,648</td><td></td><td>261,522</td></tr>
          <tr><td>アジア・オセアニア</td><td>61,730</td><td></td><td>148,415</td></tr>
          <tr><td>小計</td><td>1,026,500</td><td></td><td>1,079,935</td></tr>
          <tr><td>日　本</td><td>865,985</td><td></td><td>1,087,778</td></tr>
          <tr><td>連　結</td><td>1,892,485</td><td></td><td>2,167,713</td></tr>
          <tr><td></td><td></td><td></td><td></td></tr>
          <tr><td>税引前当期純利益（△損失）：</td><td></td><td></td><td></td></tr>
          <tr><td>米　州</td><td>65,753</td><td></td><td>61,868</td></tr>
          <tr><td>欧　州</td><td>20,348</td><td></td><td>△31,128</td></tr>
          <tr><td>アジア・オセアニア</td><td>50,878</td><td></td><td>60,790</td></tr>
          <tr><td>小計</td><td>136,979</td><td></td><td>91,530</td></tr>
          <tr><td>日　本</td><td>334,985</td><td></td><td>448,291</td></tr>
          <tr><td>連　結</td><td>471,964</td><td></td><td>539,821</td></tr>
        </table>
        """

    /// 指標セクションが1つしか無い表は切り詰めない（他社の既存表を変えない）。
    @Test func trimToSalesMetricSectionLeavesSingleSectionTablesUntouched() {
        let md = BreakdownExtractor.gridToMarkdown([
            ["", "当連結会計年度"],
            ["売上高：", ""],
            ["日本", "600"],
            ["北米", "400"],
            ["合計", "1,000"],
        ])
        #expect(GeographyBreakdownLLMNormalizer.trimToSalesMetricSection(md) == md)
    }

    /// 2セクション表は最初の売上（収益）セクションだけになる。
    @Test func trimToSalesMetricSectionDropsFollowingProfitSection() throws {
        let tables = BreakdownExtractor.allTablesFromHtml(
            Self.nomuraGeographyHTML, defaultHeading: "［地域別情報］")
        let md = try #require(tables.first).markdown
        let trimmed = GeographyBreakdownLLMNormalizer.trimToSalesMetricSection(md)
        #expect(trimmed.contains("2,167,713"))
        #expect(trimmed.contains("1,079,935"))
        #expect(!trimmed.contains("539,821"))
        #expect(!trimmed.contains("税引前"))
    }

    /// 純収益（金融費用控除後）の表では「連　結」は表の総合計。それ以外の表では従来どおり総合計にしない。
    /// 「小計」「海外計」はどちらでも総合計ではない。
    @Test func bareConsolidatedLabelIsGrandTotalOnlyInNetRevenueTables() {
        #expect(GeographyBreakdownLLMNormalizer.isTableGrandTotalLabel("連　結", netRevenueTable: true))
        #expect(GeographyBreakdownLLMNormalizer.isTableGrandTotalLabel("連結", netRevenueTable: true))
        #expect(!GeographyBreakdownLLMNormalizer.isTableGrandTotalLabel("連　結"))
        #expect(!GeographyBreakdownLLMNormalizer.isTableGrandTotalLabel("連結"))
        #expect(!GeographyBreakdownLLMNormalizer.isTableGrandTotalLabel("小計", netRevenueTable: true))
        #expect(!GeographyBreakdownLLMNormalizer.isTableGrandTotalLabel("海外計", netRevenueTable: true))
    }

    /// IFRS の「売上収益：」「非流動資産：」積み上げ表（7752 リコー S100YBFF 型）は純収益の表ではないので
    /// 切り詰めない（後段の資産表判定・小計抽出を従来どおりに保つ）。
    @Test func trimToSalesMetricSectionLeavesNonNetRevenueStackedTablesUntouched() {
        let md = BreakdownExtractor.gridToMarkdown([
            ["", "当連結会計年度"],
            ["売上収益：", ""],
            ["日本", "600"],
            ["米国", "400"],
            ["合計", "1,000"],
            ["非流動資産：", ""],
            ["日本", "300"],
            ["米国", "127"],
            ["合計", "427"],
        ])
        #expect(GeographyBreakdownLLMNormalizer.trimToSalesMetricSection(md) == md)
    }

    /// 6473 型: 北米/アジアの空見出しのあとの その他 は親に付け、続く全社その他は残す。
    @Test func nestedOtherUnderEmptyRegionHeadersKeepsCompanyResidual() async throws {
        let html = """
            <p>当連結会計年度</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度</td>
                <td>当連結会計年度</td>
              </tr>
              <tr><td>日本</td><td>706,585</td><td>732,640</td></tr>
              <tr><td>北米</td><td></td><td></td></tr>
              <tr><td>アメリカ</td><td>395,047</td><td>428,912</td></tr>
              <tr><td>その他</td><td>92,986</td><td>97,009</td></tr>
              <tr><td>欧州</td><td>212,054</td><td>199,850</td></tr>
              <tr><td>アジア・オセアニア</td><td></td><td></td></tr>
              <tr><td>中国</td><td>175,008</td><td>150,435</td></tr>
              <tr><td>その他</td><td>259,419</td><td>270,741</td></tr>
              <tr><td>その他</td><td>43,295</td><td>45,361</td></tr>
              <tr><td>合計</td><td>1,884,397</td><td>1,924,950</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(1_924_950), docID: "S100YEL3")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set([
            "日本", "アメリカ", "北米その他", "欧州", "中国", "アジア・オセアニアその他", "その他",
        ]))
        #expect(snapshot.rows.first { $0.labelRaw == "その他" }?.amount == yen(45_361))
        #expect(snapshot.rows.first { $0.labelRaw == "北米その他" }?.amount == yen(97_009))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 最終判定: 公開直前の confident wrong は NR（fail-closed）。
    @Test func finalReviewDemotesPublishedWhenConfidentWrong() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshotOrNil, audit) = await normalize(
            html: html, sales: yen(1_000),
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewWrong,
            reviewProbability: 0.95, docID: "S-review-demote")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningFinalReviewWrong))
        #expect(!publiclyServable(snapshot))
        #expect(audit?.jev?.decisionSource == SegmentNoteDecision.reviewDecisionSource)
        #expect(audit?.jev?.calls.contains {
            $0.question == OpenRouterSegmentNoteDecider.reviewDecisionQuestion && $0.applied
        } == true)
    }

    /// 最終判定: 列が一致していれば生 confidence 0.5 未満でも公開する（review の 0.9 correct に頼らない）。
    @Test func finalReviewRecoversLowConfidenceAtHighCorrect() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (snapshotOrNil, audit) = await normalize(
            html: html, sales: yen(1_000), confidence: 0.49,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.9, docID: "S-review-recover")
        let snapshot = try #require(snapshotOrNil)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(audit?.jev?.decisionSource != SegmentNoteDecision.reviewDecisionSource)
        #expect(segmentLabels(snapshot) == ["日本", "海外"])
    }

    /// 最終判定: 列が一致していれば弱い review でも公開のまま（降格しない）。
    @Test func finalReviewKeepsLowConfidenceWhenReviewIsWeak() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        let (weakCorrect, _) = await normalize(
            html: html, sales: yen(1_000), confidence: 0.49,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.5, docID: "S-review-keep-correct")
        let keptCorrect = try #require(weakCorrect)
        #expect(!keptCorrect.needsReview)
        #expect(!keptCorrect.warnings.contains(GeographyBreakdownLLMNormalizer.warningFinalReviewWrong))
        #expect(publiclyServable(keptCorrect))

        let (unavailable, audit) = await normalize(
            html: html, sales: yen(1_000), confidence: 0.49, docID: "S-review-keep-missing")
        let keptMissing = try #require(unavailable)
        #expect(!keptMissing.needsReview)
        #expect(audit?.jev?.decisionSource == nil)
        #expect(audit?.jev?.calls.contains {
            $0.question == OpenRouterSegmentNoteDecider.reviewDecisionQuestion && !$0.applied
        } == true)
    }

    /// 最終判定: 小計ハードガードは 0.9 の correct でも覆さない（8604）。
    @Test func finalReviewDoesNotRecoverHardGuardSubtotalMismatch() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>29,122,646</td></tr>
              <tr><td>アジア</td><td>13,442,307</td></tr>
              <tr><td>北米</td><td>10,127,597</td></tr>
              <tr><td>欧州</td><td>2,143,634</td></tr>
              <tr><td>その他の地域</td><td>3,760,490</td></tr>
              <tr><td>海外合計</td><td>26,089,588</td></tr>
              <tr><td>連結売上高</td><td>55,212,234</td></tr>
            </table>
            """
        let (snapshotOrNil, audit) = await normalize(
            html: html, sales: yen(55_212_234),
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.99, docID: "S-review-hard-guard")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.subtotalMismatchWarning))
        #expect(audit?.jev?.decisionSource != SegmentNoteDecision.reviewDecisionSource)
        #expect(!publiclyServable(snapshot))
    }

    /// 表 markdown が切れても列サンプルが一致すれば公開する（回復経路に頼らない）。
    @Test func finalReviewDoesNotRecoverWhenTableTruncated() async throws {
        let html = paddedGeographyHTML()
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        let table = try #require(parsed.first)
        #expect(BreakdownExtractor.gridToMarkdown(table.grid).count
            > GeographyBreakdownLLMNormalizer.reviewMarkdownLimit)
        let decider = FakeRevenueRecognitionColumnDecider(
            confidence: 0.49,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.99)
        let (snapshotOrNil, audit) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-truncated-recover")
        let snapshot = try #require(snapshotOrNil)
        #expect(await decider.lastReviewTableTruncated == true)
        #expect(await decider.lastReviewTableMarkdown?.count
            == GeographyBreakdownLLMNormalizer.reviewMarkdownLimit)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(audit?.jev?.decisionSource != SegmentNoteDecision.reviewDecisionSource)
    }

    /// 切れた表でも confident wrong は公開を NR にする。
    @Test func finalReviewStillDemotesWhenTableTruncated() async throws {
        let html = paddedGeographyHTML()
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let decider = FakeRevenueRecognitionColumnDecider(
            confidence: 0.99,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewWrong,
            reviewProbability: 0.95)
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-truncated-demote")
        let snapshot = try #require(snapshotOrNil)
        #expect(await decider.lastReviewTableTruncated == true)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningFinalReviewWrong))
        #expect(!publiclyServable(snapshot))
    }

    /// 列サンプル不一致は NR。最終判定の correct では覆さない。
    @Test func columnSampleDisagreementIsNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>外部顧客</td><td>合計</td></tr>
              <tr><td>日本</td><td>600</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td><td>1,000</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        let keys = RevenueRecognitionCandidates.amountColumns(in: parsed).map(\.key)
        #expect(keys.count >= 2)
        let decider = FakeRevenueRecognitionColumnDecider(
            confidence: 0.9,
            reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
            reviewProbability: 0.99,
            columnPickQueue: [keys[0], keys[1], keys[0]])
        let (snapshotOrNil, audit) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-column-disagree")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(
            GeographyBreakdownLLMNormalizer.warningColumnSampleDisagreement))
        #expect(!publiclyServable(snapshot))
        #expect(audit?.jev?.decisionSource != SegmentNoteDecision.reviewDecisionSource)
        #expect(audit?.jev?.calls.filter {
            $0.question == RevenueRecognitionColumnNormalizer.question
        }.count == JevChoiceAggregate.sampleCount)
    }

    /// 列サンプルが全部失敗したらスナップショット無し。
    @Test func columnSampleAllFailuresYieldNoSnapshot() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let decider = FakeRevenueRecognitionColumnDecider(columnFailRemaining: 3)
        let (snapshot, audit) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-column-all-fail")
        #expect(snapshot == nil)
        #expect(audit?.jev?.calls.filter {
            $0.question == RevenueRecognitionColumnNormalizer.question
        }.count == JevChoiceAggregate.sampleCount)
    }

    /// 成功 1 件だけでは不足。NR。
    @Test func columnSampleInsufficientIsNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let decider = FakeRevenueRecognitionColumnDecider(
            confidence: 0.9, columnFailRemaining: 2)
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-column-insufficient")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains(
            GeographyBreakdownLLMNormalizer.warningColumnSampleInsufficient))
        #expect(!publiclyServable(snapshot))
    }

    /// 1 件失敗でも残りが一致すれば公開する。
    @Test func columnSampleOneFailureStillPublishesWhenOthersAgree() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let decider = FakeRevenueRecognitionColumnDecider(
            confidence: 0.4, columnFailRemaining: 1)
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-column-one-fail")
        let snapshot = try #require(snapshotOrNil)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(segmentLabels(snapshot) == ["日本", "海外"])
    }

    /// source: code=5016 fy_end=2026-03-31 doc_id=S100YINW page=0 field=geography 当連結会計年度 日本573,194 中国62,486 台湾70,062 他アジア82,471 米国66,909 その他29,516 合計884,638（百万円）。page は未記録（XBRL の表から取得）。同型 S100W549 は合計714,940。
    /// 5016 JX金属: 行=地域（行ラベルが2列: アジア/中国…）、列=事業＋合計。
    /// 行ラベル列の見出し「地域」と事業列の「その他」を地域列と数えて転置し、事業名の行を作っていた。
    @Test func twoLevelRowLabelsWithBusinessColumnsKeepRegionRows() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>顧客の所在地を基礎とし、国又は地域に分類しております。</p>
            <table>
              <tr><td></td><td></td><td></td><td></td><td></td><td>(単位：百万円)</td><td>(単位：百万円)</td></tr>
              <tr><td>地域</td><td>地域</td><td>半導体材料</td><td>情報通信材料</td><td>基礎材料</td><td>その他</td><td>合計</td></tr>
              <tr><td>日本</td><td>日本</td><td>28,821</td><td>157,520</td><td>384,353</td><td>2,500</td><td>573,194</td></tr>
              <tr><td>アジア</td><td>中国</td><td>13,055</td><td>49,359</td><td>6</td><td>66</td><td>62,486</td></tr>
              <tr><td>アジア</td><td>台湾</td><td>47,656</td><td>22,394</td><td>12</td><td>－</td><td>70,062</td></tr>
              <tr><td>アジア</td><td>他アジア</td><td>34,522</td><td>47,923</td><td>26</td><td>－</td><td>82,471</td></tr>
              <tr><td>米国</td><td>米国</td><td>36,754</td><td>28,661</td><td>1,494</td><td>－</td><td>66,909</td></tr>
              <tr><td>その他</td><td>その他</td><td>15,757</td><td>8,738</td><td>5,021</td><td>－</td><td>29,516</td></tr>
              <tr><td>合計</td><td>合計</td><td>176,565</td><td>314,595</td><td>390,912</td><td>2,566</td><td>884,638</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(884_638), docID: "S100YINW")
        let snapshot = try #require(snapshotOrNil)
        let rows = snapshot.rows.filter { $0.rowKind == "segment" }
        #expect(rows.count == 6)
        #expect(Set(rows.map(\.labelRaw)).isSuperset(of: ["日本", "中国", "台湾", "米国"]))
        #expect(!snapshot.warnings.contains("geography_label_mismatch"))
        #expect(!rows.contains { $0.labelRaw.contains("材料") })
    }

    /// 8518 型: 日本 | その他 | 合計。列0の日本を地域列にし、Jev には合計だけ出す。
    @Test func horizontalJapanOtherTotalKeepsJapanAsRegionColumn() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <p>売上高は顧客の所在地を基礎とし、国又は地域に分類しております。</p>
            <table>
              <tr><td>日本</td><td>その他</td><td>合計</td></tr>
              <tr><td>3,377</td><td>494</td><td>3,872</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        let columns = RevenueRecognitionCandidates.amountColumns(in: parsed)
        let offered = GeographyBreakdownLLMNormalizer.offeredColumns(columns, tables: parsed)
        #expect(parsed[0].columnHeaders[0] == "日本")
        #expect(GeographyBreakdownLLMNormalizer.regionColumnCount(parsed[0]) >= 2)
        #expect(offered.count == 1)
        #expect(offered[0].header.contains("合計"))
        #expect(!offered.contains { $0.header.contains("その他") && !$0.header.contains("合計") })
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(3_872), docID: "S100R930")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "その他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(3_377))
        #expect(snapshot.rows.first { $0.labelRaw == "その他" }?.amount == yen(494))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        #expect(!snapshot.warnings.contains("llm_row_sum_mismatch"))
    }

    /// source: code=6138 fy_end=2026-03-31 doc_id=S100YHNC page=69 field=geography 当連結会計年度 アジア=中国 1,895,894+その他 865,309 合計=9,292,071
    /// 6138 型: 横並びのアジアが 中国 / その他 に分かれ、子見出しが縦結合の金額と同じ行にある。
    /// その行は見出しとして既存の入れ子見出しに乗せ、アジアの2列とも加算に残す。
    @Test func horizontalNestedChildHeadersBesideRowspanAmounts() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（１）売上高</p>
            <table>
              <tr><td></td><td></td><td></td><td></td><td></td><td></td><td>(単位：千円)</td></tr>
              <tr><td>日本</td><td>北米</td><td>欧州</td><td colspan="2">アジア</td><td>その他</td><td>合計</td></tr>
              <tr><td rowspan="2">3,981,422</td><td rowspan="2">1,117,139</td><td rowspan="2">1,401,079</td><td>中国</td><td>その他</td><td rowspan="2">31,226</td><td rowspan="2">9,292,071</td></tr>
              <tr><td>1,895,894</td><td>865,309</td></tr>
            </table>
            <p>(注)　売上高は顧客の所在地を基礎とし、国又は地域に分類しております。</p>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        #expect(parsed[0].headerRowCount == 3)
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: 9_292_071_000, docID: "S100YHNC")
        let snapshot = try #require(snapshotOrNil)
        let segments = snapshot.rows.filter { $0.rowKind == "segment" }
        // 入れ子の見出しは「子（親）」（アジア / 中国 → 中国（アジア））。
        // source: code=6138 fy_end=2026-03-31 doc_id=S100YHNC page=69 field=geography アジア=中国 1,895,894 / その他 865,309（子見出しの表記だけ変更。セル正規化で括弧は半角、金額は不変）
        #expect(segmentLabels(snapshot) == ["日本", "北米", "欧州", "中国(アジア)", "その他(アジア)", "その他"])
        #expect(segments.count == 6)
        #expect(segments.reduce(0) { $0 + $1.amount } == 9_292_069_000)
        #expect(segments.contains { $0.amount == 1_895_894_000 })
        #expect(segments.contains { $0.amount == 865_309_000 })
        #expect(snapshot.rows.first { $0.labelRaw == "その他" }?.amount == 31_226_000)
        #expect(!snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// source: code=6237 fy_end=2026-03-31 doc_id=S100YHPM page=79 field=revenue_recognition 契約資産（期首残高）167,189千円 / －
    /// 「－」が次の行と同じでも縦結合の写しとは限らない。子見出し行として扱わない。
    @Test func dashBesideAmountWithUnitIsNotNestedChildHeader() {
        let row = ["契約資産（期首残高）", "167,189千円", "－"]
        let next = ["契約資産（期末残高）", "－", "－"]
        #expect(!RevenueRecognitionCandidates.isNestedChildHeaderBesideRowspanAmounts(row, next: next))
    }

    /// source: code=4228 fy_end=2026-03-31 doc_id=S100YI2M page=96 field=geography 当連結会計年度 ドイツ=6,836 (sibling of その他欧州=7,716)
    /// 4228 型: ドイツはその他欧州の残余ではなく並列の地域。加算に残して IS の 95% を満たす。
    @Test func germanyIsNotOfWhichChildOfOtherEurope() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>76,547</td></tr>
              <tr><td>チェコ</td><td>7,012</td></tr>
              <tr><td>ドイツ</td><td>6,836</td></tr>
              <tr><td>その他欧州</td><td>7,716</td></tr>
              <tr><td>アジア</td><td>10,340</td></tr>
              <tr><td>その他</td><td>5,481</td></tr>
              <tr><td>合計</td><td>113,932</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(113_935), docID: "S100YI2M")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "チェコ", "ドイツ", "その他欧州", "アジア", "その他"]))
        #expect(ofWhichDetail(snapshot, group: "その他欧州", category: "ドイツ") == nil)
        #expect(snapshot.rows.first { $0.labelRaw == "ドイツ" }?.rowKind == "segment")
        #expect(!snapshot.needsReview)
        #expect(!snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(publiclyServable(snapshot))
    }

    /// 1963 型: 同一レイアウトの当期キャプション2表は先=前期。当期行が IS と一致する。
    @Test func identicalCurrentCaptionPairUsesLaterTableAgainstSales() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>173,106</td></tr>
              <tr><td>東南アジア</td><td>53,791</td></tr>
              <tr><td>中東</td><td>148,463</td></tr>
              <tr><td>アフリカ</td><td>32,009</td></tr>
              <tr><td>北米</td><td>184,986</td></tr>
              <tr><td>その他の地域</td><td>14,532</td></tr>
              <tr><td>合計</td><td>606,887</td></tr>
            </table>
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>210,000</td></tr>
              <tr><td>東南アジア</td><td>70,000</td></tr>
              <tr><td>中東</td><td>180,000</td></tr>
              <tr><td>アフリカ</td><td>40,000</td></tr>
              <tr><td>北米</td><td>220,000</td></tr>
              <tr><td>その他の地域</td><td>18,000</td></tr>
              <tr><td>合計</td><td>738,000</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(738_000), docID: "S100TVFX", assignCurrentPeriod: false)
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "東南アジア", "中東", "アフリカ", "北米", "その他の地域"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(210_000))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount != yen(173_106))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 遡及修正などで表の計が IS とずれても IS をアンカーにする（表の計では NR を外さない）。
    @Test func restatedTableTotalDoesNotReplaceIncomeStatementAnchor() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>2,244,356</td></tr>
              <tr><td>米国</td><td>2,000,000</td></tr>
              <tr><td>欧州</td><td>1,500,000</td></tr>
              <tr><td>中国</td><td>1,244,115</td></tr>
              <tr><td>アジア・大洋州</td><td>1,000,000</td></tr>
              <tr><td>その他</td><td>1,010,889</td></tr>
              <tr><td>合計</td><td>8,999,360</td></tr>
            </table>
            """
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(13_020_768), docID: "S100LM4N")
        let snapshot = try #require(snapshotOrNil)
        #expect(snapshot.needsReview)
        #expect(snapshot.warnings.contains("llm_row_sum_mismatch"))
        // 公開分母は表の計に寄っても、カバレッジは IS。表の計では NR を外さない。
        #expect(snapshot.warnings.contains("llm_denominator_from_internal_subtotal"))
        #expect(snapshot.denominatorTag == "llm_table_subtotal")
        #expect(!publiclyServable(snapshot))
    }

    /// 6762 型: 年見出しが地域列に重なっても YYYY年度 列は出さず、単純地域表を使う。
    @Test func yearSpanningHeadersAreNotOfferedAsRegionColumns() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>前連結会計年度</td><td>当連結会計年度</td></tr>
              <tr><td>日本</td><td>110,403</td><td>117,205</td></tr>
              <tr><td>米州</td><td>96,135</td><td>96,666</td></tr>
              <tr><td>欧州</td><td>148,254</td><td>148,443</td></tr>
              <tr><td>中国</td><td>714,011</td><td>840,129</td></tr>
              <tr><td>アジア他</td><td>294,234</td><td>276,565</td></tr>
              <tr><td>合計</td><td>1,363,037</td><td>1,479,008</td></tr>
            </table>
            <table>
              <tr>
                <td></td><td>2021年度</td><td>2021年度</td><td>2021年度</td>
                <td>2022年度</td><td>2022年度</td><td>2022年度</td>
              </tr>
              <tr>
                <td></td><td>日本</td><td>アジア他</td><td>合計</td>
                <td>日本</td><td>アジア他</td><td>合計</td>
              </tr>
              <tr>
                <td>コンデンサ</td><td>18,495</td><td>26,319</td><td>158,182</td>
                <td>20,000</td><td>27,000</td><td>170,000</td>
              </tr>
              <tr>
                <td>インダクティブデバイス</td><td>18,805</td><td>16,934</td><td>139,990</td>
                <td>19,000</td><td>17,000</td><td>145,000</td>
              </tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
        let columns = RevenueRecognitionCandidates.amountColumns(in: parsed)
        let offered = GeographyBreakdownLLMNormalizer.offeredColumns(columns, tables: parsed)
        #expect(offered.allSatisfy { column in
            !RevenueRecognitionCandidates.isYearSlicedGeographyColumnHeader(column.header)
        })
        #expect(offered.contains { $0.header.contains("当連結会計年度") })
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: yen(1_479_008), docID: "S100LMH9-year-span")
        let snapshot = try #require(snapshotOrNil)
        #expect(Set(segmentLabels(snapshot)) == Set(["日本", "米州", "欧州", "中国", "アジア他"]))
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(117_205))
        #expect(!segmentLabels(snapshot).contains { $0.contains("2021年度") })
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 5607 型: 千円表の数値を百万円にしない。
    @Test func thousandYenGeographyTableDoesNotInflateByMillion() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：千円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>31,033,122</td></tr>
              <tr><td>中国</td><td>7,687,415</td></tr>
              <tr><td>合計</td><td>38,720,538</td></tr>
            </table>
            """
        let sales = 38_720.538 * Financial.millionYen
        let (snapshotOrNil, _) = await normalize(
            html: html, sales: sales, docID: "S100YJLT")
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot) == ["日本", "中国"])
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == 31_033_122_000)
        #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount != 31_033_122 * Financial.millionYen)
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
    }

    /// 6706 型: 当期の地域売上表が無く前期表だけのときは組まない（報告セグメントは地域ではない）。
    @Test func priorOnlyGeographyTableIsNotCurrentBreakdown() async throws {
        let html = """
            <p>前連結会計年度（自 2024年4月1日 至 2025年3月31日）</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>20,000</td></tr>
              <tr><td>アジア</td><td>5,000</td></tr>
              <tr><td>北米</td><td>4,000</td></tr>
              <tr><td>欧州</td><td>2,500</td></tr>
              <tr><td>その他</td><td>1,082</td></tr>
              <tr><td>合計</td><td>32,582</td></tr>
            </table>
            """
        let (snapshot, audit) = await normalize(
            html: html, sales: yen(35_446), docID: "S100YH6S", assignCurrentPeriod: false)
        #expect(snapshot == nil)
        // 列を選ぶ前に決まる正当な欠測。audit があるので ingest は unknown（再試行）ではなく not_found。
        #expect(audit?.notes == GeographyBreakdownLLMNormalizer.priorPeriodTablesOnlyNote)
        #expect(audit?.columnJev == nil)
    }

    /// 6706 S100YH6S 実書類の形: 地域 dedicated TextBlock は前期（Prior1YearDuration）だけ、当期は
    /// 本邦90％超で省略。Resolver は notFound と audit を返す（ingest は not_found、needs_review なし）。
    @Test func priorOnlyDedicatedGeographyResolvesNotFoundWithAudit() async throws {
        let html =
            "&lt;p&gt;（1）売上高&lt;/p&gt;&lt;p&gt;（単位：百万円）&lt;/p&gt;"
            + "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;アジア&lt;/td&gt;&lt;td&gt;北米&lt;/td&gt;"
            + "&lt;td&gt;欧州&lt;/td&gt;&lt;td&gt;その他&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;27,938&lt;/td&gt;&lt;td&gt;2,502&lt;/td&gt;&lt;td&gt;1,210&lt;/td&gt;"
            + "&lt;td&gt;43&lt;/td&gt;&lt;td&gt;887&lt;/td&gt;&lt;td&gt;32,582&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="Prior1YearDuration">\(html)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            """
        )
        try await XBRLTestSupport.withXbrlDir(xml) { dir in
            let geography = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geography.tables.count == 1)
            #expect(geography.tables.first?.period == "前期")
            let (snapshot, source, audit) = await GeographyBreakdownResolver.resolve(
                geography: geography, consolidatedSales: yen(35_446),
                columnDecider: FakeRevenueRecognitionColumnDecider(),
                fiscalYearEnd: "2026-03-31", docID: "S100YH6S")
            #expect(snapshot == nil)
            #expect(source == .notFound)
            #expect(audit?.notes == GeographyBreakdownLLMNormalizer.priorPeriodTablesOnlyNote)
        }
    }

    /// 1963 S100TVFX 実書類の形: 前期・当期の地域 dedicated TextBlock がどちらも
    /// CurrentYearDuration で提出され、contextRef では期間が決まらない。ブロックをまたいで
    /// 同一レイアウトの隣接表対として先を前期にし、当期 832,595（IS と一致）を公開する。
    @Test func duplicateCurrentContextDedicatedBlocksPairPriorThenCurrent() async throws {
        func block(_ amounts: [String]) -> String {
            let headers = ["日本", "東南アジア", "中東（注２）", "アフリカ", "北米（注３）", "その他の地域", "合計"]
            let head = headers.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined()
            let cells = amounts.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined()
            let html =
                "&lt;p&gt;１．地域ごとの情報&lt;/p&gt;&lt;p&gt;（1）売上高&lt;/p&gt;"
                + "&lt;table&gt;&lt;tr&gt;&lt;td colspan=\"7\"&gt;（単位：百万円）&lt;/td&gt;&lt;/tr&gt;"
                + "&lt;tr&gt;\(head)&lt;/tr&gt;&lt;tr&gt;\(cells)&lt;/tr&gt;&lt;/table&gt;"
            return """
                <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="CurrentYearDuration">\(html)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
                """
        }
        let xml = XBRLTestSupport.makeXbrlDuration(
            block(["173,106", "53,791", "148,463", "32,009", "184,986", "14,532", "606,890"])
                + block(["222,531", "110,834", "286,753", "22,479", "162,971", "27,025", "832,595"]))
        try await XBRLTestSupport.withXbrlDir(xml) { dir in
            let geography = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geography.tables.map(\.period) == ["前期", "当期"])
            let (snapshotOrNil, _, _) = await GeographyBreakdownResolver.resolve(
                geography: geography, consolidatedSales: yen(832_595),
                columnDecider: FakeRevenueRecognitionColumnDecider(selected: "t1_c6"),
                fiscalYearEnd: "2024-03-31", docID: "S100TVFX")
            let snapshot = try #require(snapshotOrNil)
            #expect(segmentLabels(snapshot) == ["日本", "東南アジア", "中東", "アフリカ", "北米", "その他の地域"])
            #expect(snapshot.rows.first { $0.labelRaw == "日本" }?.amount == yen(222_531))
            #expect(snapshot.denominatorTag == "income_statement.sales")
            #expect(!snapshot.needsReview)
            #expect(publiclyServable(snapshot))
        }
    }

    /// contextRef が前期・当期に分かれた通常の dedicated 2ブロックは対ラベルで上書きしない。
    @Test func distinctContextDedicatedBlocksKeepContextPeriods() throws {
        func block(_ context: String, _ japan: String) -> String {
            let html =
                "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;海外&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;"
                + "&lt;tr&gt;&lt;td&gt;\(japan)&lt;/td&gt;&lt;td&gt;30&lt;/td&gt;&lt;td&gt;140&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
            return """
                <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="\(context)">\(html)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
                """
        }
        let xml = XBRLTestSupport.makeXbrlDuration(
            block("CurrentYearDuration", "110") + block("Prior1YearDuration", "110"))
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let geography = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(Set(geography.tables.compactMap(\.period)) == Set(["当期", "前期"]))
            #expect(geography.tables.allSatisfy { $0.periodBasis == .contextRef })
        }
    }

    /// 7162 S100W62Z 実書類の形: 前期・当期の dedicated ブロックそれぞれに、事業ごとの地域表
    /// （ディーリング／アセット・マネジメント／電力取引）が3枚ずつ入る。隣接対の「先=前期」を使うと
    /// 前期ブロックの2枚目が当期・当期ブロックの1枚目が前期になる。ブロックの contextRef を全表に付ける。
    // source: code=7162 fy_end=2025-03-31 doc_id=S100W62Z page=99-100 field=geography 関連情報 地域ごとの情報 (1) 営業収益
    @Test func splitContextBlocksWithSeveralTablesUseBlockPeriodForAll() throws {
        func table(_ caption: String, _ japan: String, _ overseas: String, _ total: String) -> String {
            "&lt;p&gt;\(caption)&lt;/p&gt;"
                + "&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;(単位：千円)&lt;/td&gt;&lt;/tr&gt;"
                + "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;海外&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;"
                + "&lt;tr&gt;&lt;td&gt;\(japan)&lt;/td&gt;&lt;td&gt;\(overseas)&lt;/td&gt;&lt;td&gt;\(total)&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        }
        func block(_ context: String, _ tables: [String]) -> String {
            """
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="\(context)">&lt;p&gt;(1) 営業収益&lt;/p&gt;\(tables.joined())</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            """
        }
        let xml = XBRLTestSupport.makeXbrlDuration(
            block("Prior1YearDuration", [
                table("① ディーリング事業における営業収益", "△223,687", "560,974", "337,287"),
                table("② アセット・マネジメント事業における営業収益", "186,652", "－", "186,652"),
                table("④ 電力取引関連事業における営業収益", "8,015,676", "△104,916", "7,910,760"),
            ])
            + block("CurrentYearDuration", [
                table("① ディーリング事業における営業収益", "△108,640", "198,082", "89,441"),
                table("② アセット・マネジメント事業における営業収益", "195,661", "－", "195,661"),
                table("④ 電力取引関連事業における営業収益", "12,849,412", "6,260", "12,855,672"),
            ]))
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let geography = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geography.tables.map(\.period) == ["前期", "前期", "前期", "当期", "当期", "当期"])
            #expect(geography.tables.allSatisfy { $0.periodBasis == .contextRef })
        }
    }

    /// 6762 S100LMH9 実書類の形: 製品×地域マトリクスが年度ごとに2表（単位行・年度行・地域行の3段見出し）、
    /// 単純な地域表は無い。見出しの年が1つだけなら年は期間見出しで、日本／米州／…が地域列。
    /// 売上高 合計 の行を地域ごとに読む（製品行をアジア他の列で読まない）。
    // source: code=6762 fy_end=2021-03-31 doc_id=S100LMH9 page=139 field=geography 売上高 合計 by region
    @Test func singleYearHeaderProductRegionMatricesReadTotalRowByRegion() async throws {
        func matrix(_ year: String, _ rows: [(String, [String])]) -> String {
            let regions = ["日本", "米州", "欧州", "中国", "アジア他", "合計"]
            let unit = "<tr><td></td><td></td>" + String(repeating: "<td></td>", count: 4)
                + "<td>（単位　百万円）</td><td>（単位　百万円）</td></tr>"
            let years = "<tr><td></td><td></td>"
                + String(repeating: "<td>\(year)</td>", count: regions.count) + "</tr>"
            let head = "<tr><td></td><td></td>" + regions.map { "<td>\($0)</td>" }.joined() + "</tr>"
            let body = rows.map { label, cells in
                "<tr><td></td><td>\(label)</td>" + cells.map { "<td>\($0)</td>" }.joined() + "</tr>"
            }.joined()
            return "<table>\(unit)\(years)\(head)\(body)</table>"
        }
        let html = matrix("2020年度", [
            ("コンデンサ", ["18,480", "25,830", "37,556", "46,300", "25,716", "153,882"]),
            ("磁気応用製品", ["18,888", "6,836", "7,404", "43,223", "143,317", "219,668"]),
            ("その他", ["73,035", "63,469", "103,294", "624,488", "125,201", "989,487"]),
            ("売上高 合計", ["110,403", "96,135", "148,254", "714,011", "294,234", "1,363,037"]),
        ]) + matrix("2021年度", [
            ("コンデンサ", ["18,495", "22,830", "36,328", "54,210", "26,319", "158,182"]),
            ("磁気応用製品", ["18,855", "4,040", "9,490", "42,036", "124,832", "199,253"]),
            ("その他", ["79,855", "69,796", "102,625", "743,883", "125,414", "1,121,573"]),
            ("売上高 合計", ["117,205", "96,666", "148,443", "840,129", "276,565", "1,479,008"]),
        ])
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域別")
        for index in tables.indices { tables[index].period = "当期" }
        let parsed = RevenueRecognitionCandidates.parse(tables: tables)
            .map(GeographyBreakdownLLMNormalizer.collapsingSingleYearHeader)
        let second = try #require(parsed.last)
        #expect(GeographyBreakdownLLMNormalizer.regionColumnCount(second) >= 2)
        #expect(second.columnHeaders.values.contains("日本"))
        #expect(!second.columnHeaders.values.contains { $0.contains("2021年度") })
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_479_008),
            decider: FakeRevenueRecognitionColumnDecider(selected: "t1_c7"),
            fiscalYearEnd: "2021-03-31", docID: "S100LMH9")
        let snapshot = try #require(snapshotOrNil)
        #expect(segmentLabels(snapshot) == ["日本", "米州", "欧州", "中国", "アジア他"])
        #expect(snapshot.rows.first { $0.labelRaw == "中国" }?.amount == yen(840_129))
        #expect(!segmentLabels(snapshot).contains("コンデンサ"))
        #expect(!snapshot.needsReview)
        #expect(publiclyServable(snapshot))
        // 前年度の表（合計 1,363,037）を選べば IS と合わず既存の llm_row_sum_mismatch で止まる。
        let (priorOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_479_008),
            decider: FakeRevenueRecognitionColumnDecider(selected: "t0_c7"),
            fiscalYearEnd: "2021-03-31", docID: "S100LMH9-prior")
        let prior = try #require(priorOrNil)
        #expect(prior.warnings.contains("llm_row_sum_mismatch"))
        #expect(!publiclyServable(prior))
    }

    /// 6758 S100TS7P 型: PL は 売上高 11,260,037 の上に 売上高及び金融ビジネス収入合計 13,020,768 がある。
    /// 地域表の計はトップラインと一致する。トップラインで照らせば公開、売上高だけで照らすと不当に NR。
    @Test func incomeStatementTopLineIsTheCoverageAnchor() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td>項目</td><td>2022年度修正再表示</td><td>2023年度</td></tr>
              <tr><td>売上高及び金融ビジネス収入：</td><td></td><td></td></tr>
              <tr><td>日本</td><td>2,126,508</td><td>3,027,526</td></tr>
              <tr><td>米国</td><td>3,401,402</td><td>3,751,239</td></tr>
              <tr><td>欧州</td><td>2,190,311</td><td>2,632,963</td></tr>
              <tr><td>中国</td><td>855,437</td><td>1,000,907</td></tr>
              <tr><td>アジア・太平洋地域</td><td>1,563,414</td><td>1,659,776</td></tr>
              <tr><td>その他地域</td><td>837,301</td><td>948,357</td></tr>
              <tr><td>計</td><td>10,974,373</td><td>13,020,768</td></tr>
            </table>
            """
        let lines = [
            StatementLineItem(tag: "NetSalesIFRS", label: nil, value: yen(11_260_037), unit: "JPY", order: 6),
            StatementLineItem(
                tag: "InsuranceIncomeFinancialServicesRevenueIFRS", label: "保険収益",
                value: yen(586_115), unit: "JPY", order: 8),
            StatementLineItem(
                tag: "OtherFinancialServicesRevenueFinancialServicesRevenueIFRS",
                label: "その他の金融ビジネス収入", value: yen(1_174_616), unit: "JPY", order: 9),
            StatementLineItem(
                tag: "FinancialServicesRevenueSalesAndOperatingRevenueIFRS", label: "金融ビジネス収入合計",
                value: yen(1_760_731), unit: "JPY", order: 10, isTotal: true,
                components: [
                    StatementLineComponent(tag: "InsuranceIncomeFinancialServicesRevenueIFRS", weight: 1),
                    StatementLineComponent(
                        tag: "OtherFinancialServicesRevenueFinancialServicesRevenueIFRS", weight: 1),
                ]),
            StatementLineItem(
                tag: "SalesAndFinancialServicesRevenueIFRS", label: "売上高及び金融ビジネス収入合計",
                value: yen(13_020_768), unit: "JPY", order: 11, isTotal: true,
                components: [
                    StatementLineComponent(tag: "NetSalesIFRS", weight: 1),
                    StatementLineComponent(
                        tag: "FinancialServicesRevenueSalesAndOperatingRevenueIFRS", weight: 1),
                ]),
            StatementLineItem(tag: "CostOfSalesIFRS", label: nil, value: yen(8_089_317), unit: "JPY", order: 13),
            StatementLineItem(
                tag: "OperatingIncomeIFRS", label: "営業利益", value: yen(1_208_831), unit: "JPY", order: 24),
        ]
        let topLine = try #require(
            StatementFinancialsResolver.incomeStatementTopLineRevenue(lines, sales: yen(11_260_037)))
        #expect(topLine == yen(13_020_768))

        let (publishedOrNil, _) = await normalize(
            html: html, sales: topLine, docID: "S100TS7P", salesLabel: "売上収益")
        let published = try #require(publishedOrNil)
        #expect(published.rows.first { $0.labelRaw == "日本" }?.amount == yen(3_027_526))
        #expect(published.denominatorTag == "income_statement.sales")
        #expect(!published.needsReview)
        #expect(publiclyServable(published))

        let (subLineOrNil, _) = await normalize(
            html: html, sales: yen(11_260_037), docID: "S100TS7P-sub-line", salesLabel: "売上収益")
        let subLine = try #require(subLineOrNil)
        #expect(subLine.warnings.contains("llm_row_sum_mismatch"))
        #expect(!publiclyServable(subLine))
    }

    /// 最終判定サンプルが食い違えば降格しない（提案維持）。
    @Test func reviewSampleDisagreementKeepsPublishedProposal() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let decider = FakeRevenueRecognitionColumnDecider(
            confidence: 0.9,
            reviewPickQueue: [
                (GeographyBreakdownLLMNormalizer.reviewWrong, 0.95),
                (GeographyBreakdownLLMNormalizer.reviewCorrect, 0.95),
                (GeographyBreakdownLLMNormalizer.reviewWrong, 0.95),
            ])
        let (snapshotOrNil, audit) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: yen(1_000),
            decider: decider,
            fiscalYearEnd: "2026-03-31",
            docID: "S-review-disagree")
        let snapshot = try #require(snapshotOrNil)
        #expect(!snapshot.needsReview)
        #expect(!snapshot.warnings.contains(GeographyBreakdownLLMNormalizer.warningFinalReviewWrong))
        #expect(publiclyServable(snapshot))
        #expect(audit?.jev?.calls.filter {
            $0.question == OpenRouterSegmentNoteDecider.reviewDecisionQuestion && $0.applied
        }.isEmpty == true)
    }

    private func paddedGeographyHTML() -> String {
        let notes = (0..<160).map { i in
            "<tr><td>脚注\(String(repeating: "あ", count: 80))\(i)</td><td></td></tr>"
        }.joined()
        return """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>600</td></tr>
              <tr><td>海外</td><td>400</td></tr>
              <tr><td>合計</td><td>1,000</td></tr>
              \(notes)
            </table>
            """
    }
}
