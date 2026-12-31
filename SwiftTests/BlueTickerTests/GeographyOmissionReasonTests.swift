// geography 軸の欠測理由（国内売上 90% 超 / 海外売上なし / not_found）を文だけで分ける純関数のテスト。
// 文言は有報の関連情報「地域ごとの情報」の定型文。

import Foundation
import SwiftSoup
import Testing

@testable import BlueTickerCore

@Suite struct GeographyOmissionReasonTests {
    private func classify(_ sentences: [String]) -> String? {
        BreakdownExtractor.classifyGeographyOmission(sentences: sentences)
    }

    @Test func domesticNinetyPercentIsDomesticDominant() {
        #expect(classify(["本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["本邦の外部顧客への売上高が連結損益及び包括利益計算書の売上高の90%を超えるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        // IFRS の言い回し
        #expect(classify(["日本の外部顧客からの売上収益が連結損益計算書の売上収益の90％を超えるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        // 売上と有形固定資産を1文で省略
        #expect(classify(["本邦の外部顧客への売上高及び本邦に所在している有形固定資産の金額がいずれも90％を超えるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
    }

    /// same_as の取りこぼし(判定漏れ)の省略文。原文は実XBRLの「地域ごとの情報」節。
    /// source: code=2340 doc_id=S100LTT9 page=0 field=geography 報告セグメントは「日本」のみ
    @Test func staleSameAsOmissionWordings() {
        let noOverseas = [
            "当社グループの報告セグメントは「日本」のみであり、セグメント情報の開示の重要性が乏しいため、記載を省略しております。",
            "本邦以外の外部顧客への事業収益がないため、該当事項はありません。",
            "本邦以外の外部顧客への営業総収入がないため、該当事項はありません。",
            "連結損益計算書の営業収入の金額が、本邦における営業収入であるため、記載を省略しております。",
        ]
        for sentence in noOverseas {
            #expect(classify([sentence]) == breakdownNotApplicableNoOverseasSales, "\(sentence)")
        }
        let dominant = [
            "本邦の外部顧客への売上高が連結損益計算書の売上高の90%を越えるため、記載を省略しております。",
            "当行グループは、本邦の外部顧客に対する経常収益に区分した金額が連結損益計算書の経常収益の90％を超えるため、記載を省略しています。",
            "本邦の外部顧客への売上高が損益計算書の売上高のほぼすべてを占めるため、記載を省略しております。",
            "本邦に所在している非流動資産および本邦の外部顧客売上高が大半を占めるため、記載を省略しております。",
            "本邦の外部顧客への営業収入が連結損益計算書の営業収入の90％を超えるため、記載を省略しております。",
        ]
        for sentence in dominant {
            #expect(classify([sentence]) == breakdownNotApplicableDomesticDominant90pct, "\(sentence)")
        }
        // 有形固定資産だけの文・売上の欄が「該当事項はありません」だけの文は拾わない
        #expect(classify(["本邦以外に所在している有形固定資産がないため、該当事項はありません。"]) == nil)
        #expect(classify(["本邦に所在している有形固定資産の金額が連結貸借対照表の有形固定資産の金額の90％を超えるため、記載を省略しております。"]) == nil)
        #expect(classify(["該当事項はありません。"]) == nil)
    }

    /// 省略文が見出し要素（h5）の中にあっても拾う。
    /// source: code=9235 doc_id=S100UL5C page=0 field=geography
    @Test func omissionSentenceInsideHeadingElementIsPicked() {
        let html = "<h5>(1) 売上高</h5><h5>本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。</h5>"
        let sources = BreakdownExtractor.omissionSentenceSources(in: html)
        let sentences = sources.flatMap { BreakdownExtractor.omissionSentences(in: $0) }
        #expect(classify(sentences) == breakdownNotApplicableDomesticDominant90pct)
    }

    /// J-GAAP の収益認識注記・「収益を分解した」見出し・豪州の行を地域表として拾う(仕分け(b))。
    /// source: code=7060 doc_id=S100YJZ1 page=0 field=geography 国内17,089,485 豪州9,237,950 その他48,191
    @Test func staleSameAsRegionTableKeywordsAreRegistered() {
        #expect(Xbrl.geographyRevenueDecompositionTextBlockTags.contains(
            "NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock"))
        #expect(Xbrl.jgaapSegmentNoteGeographyFallbackHeadingKeywords.contains("収益を分解した"))
        #expect(Xbrl.jgaapSegmentNoteGeographyFallbackHeadingKeywords.contains("地域別に関する情報"))
        #expect(Xbrl.geographyRegionTableExtraRowLabelKeywordsJa.contains("豪州"))
        #expect(!Xbrl.geographyRegionTableExtraRowLabelKeywordsJa.contains("タイ"))
    }

    /// source: code=2813 doc_id=S100OGSP page=0 field=geography member=JapanMember,UsaMember
    @Test func usaMemberCountsAsGeographicSegment() {
        #expect(BreakdownExtractor.segmentMembersAreGeographic(["JapanMember", "UsaMember"]))
        #expect(BreakdownExtractor.segmentMembersAreGeographic(["JapanReportableSegmentMember", "UsaReportableSegmentMember"]))
        #expect(!BreakdownExtractor.segmentMembersAreGeographic(["JapanMember", "UsageMember"]))
        #expect(!BreakdownExtractor.segmentMembersAreGeographic([]))
    }

    /// 2813: 日本・米国の2行の後に収益認識の時期の行が続く表は、行数をセグメント数(2)以下と数える。
    /// 電通: 日本・EMEA・米州・APAC の4行は、小計の前までで4行。
    @Test func decompositionRowCountStopsAtTotalOrTimingRows() {
        func rows(_ md: String) -> Int { BreakdownExtractor.decompositionDataRowCount(md) }
        let s2813 = "| 地域 | 金額 |\n|---|---|\n| 日本 | 100 |\n| 米国 | 50 |\n| 収益認識の時期 | |\n| 一時点で移転される財 | 90 |\n| 一定期間にわたり移転されるサービス | 60 |"
        #expect(rows(s2813) == 2)
        let dentsu = "| 地域市場別内訳 | 金額 |\n|---|---|\n| 日本 | 530,133 |\n| EMEA | 275,411 |\n| 米州 | 324,013 |\n| APAC | 115,523 |\n| 小計 | 1,245,082 |"
        #expect(rows(dentsu) == 4)
    }

    /// 列が地域の売上表(型A)。source: code=2776 doc_id=S100VL2N page=0 field=geography 日本11,054,172 中国1,225,124 その他17,504 合計12,296,801(千円)
    @Test func regionColumnSalesTableIsRecognized() {
        let table = BreakdownTable(
            heading: "２．地域ごとの情報",
            markdown: "| | 日本 | 中国 | その他 | 合計 |\n|---|---|---|---|---|\n| 売上高 | 11,054,172 | 1,225,124 | 17,504 | 12,296,801 |", period: "当期")
        #expect(BreakdownExtractor.tableHasRegionColumnHeaders(table))
        // 列が事業の表、列数が少ない表は対象外
        let business = BreakdownTable(
            heading: "報告セグメント",
            markdown: "| | 食品 | 機械 | 合計 |\n|---|---|---|---|\n| 売上高 | 1 | 2 | 3 |", period: "当期")
        #expect(!BreakdownExtractor.tableHasRegionColumnHeaders(business))
        let two = BreakdownTable(
            heading: "地域",
            markdown: "| | 日本 | 合計 |\n|---|---|---|\n| 売上高 | 1 | 2 |", period: "当期")
        #expect(!BreakdownExtractor.tableHasRegionColumnHeaders(two))
    }

    /// source: code=2776 doc_id=S100VL2N page=0 field=segment_note_geography (行ラベル列なし)
    @Test func regionColumnTableWithoutRowLabelColumnIsRecognized() {
        let noLabel = BreakdownTable(
            heading: "地域ごとの情報",
            markdown: "| 日本 | 中国 | その他 | 合計 |\n|---|---|---|---|\n| 11,054,172 | 1,225,124 | 17,504 | 12,296,801 |", period: "当期")
        #expect(BreakdownExtractor.tableHasRegionColumnHeaders(noLabel))
        // source: code=5632 doc_id=S100YCQQ page=0 field=segment_note_geography (単位行が見出しの上)
        let unitAbove = BreakdownTable(
            heading: "地域ごとの情報",
            markdown: "| (単位：百万円) | | | |\n|---|---|---|---|\n| 日本 | 北米 | アジア | 合計 |\n| 86,328 | 8,296 | 32,271 | 126,895 |", period: "当期")
        #expect(BreakdownExtractor.tableHasRegionColumnHeaders(unitAbove))
        // source: code=7599 doc_id=S100O5E0 page=0 field=major_customers (主要な顧客の表。値の列に日本が出る)
        let customers = BreakdownTable(
            heading: "主要な顧客ごとの情報",
            markdown: "| 顧客の名称又は氏名 | 売上高 | 関連するセグメント名 |\n|---|---|---|\n| 株式会社ユー・エス・エス | 5,000 | 日本 |", period: "当期")
        #expect(!BreakdownExtractor.tableHasRegionColumnHeaders(customers))
        let impairment = BreakdownTable(
            heading: "減損損失",
            markdown: "| 減損損失 | 日本 | 米国 | その他 | 合計 |\n|---|---|---|---|---|\n| 減損損失 | 1 | 2 | 3 | 6 |", period: "当期")
        #expect(!BreakdownExtractor.tableHasRegionColumnHeaders(impairment))
    }

    @Test func regionTableWithAustraliaRowCountsAsGeographyTable() {
        let table = BreakdownTable(
            heading: "4.地域別に関する情報", markdown: "| 地域 | 外部顧客への売上高 |\n|---|---|\n| 国内(日本) | 17,089,485 |\n| 豪州 | 9,237,950 |\n| その他 | 48,191 |\n| 計 | 26,375,627 |", period: "当期")
        #expect(BreakdownExtractor.tableHasGeographyRegionLabels(table))
    }

    /// 90% の数字を書かず「大部分を占める」と書く省略。
    /// source: code=2148 アイティメディア doc_id=S100YHX3 page=78 field=geography
    @Test func domesticMajorityWithoutNumberIsDomesticDominant() {
        #expect(classify([
            "（4）地域別に関する情報国内収益とされた外部顧客からの売上収益が連結損益計算書の売上収益の大部分を占めるため、地域別の売上収益の記載を省略しております。"
        ]) == breakdownNotApplicableDomesticDominant90pct)
        // 省略しない説明文、本邦以外の文は拾わない
        #expect(classify(["当社の売上収益は国内の顧客が大部分を占めております。"]) == nil)
        #expect(classify(["海外の外部顧客からの売上収益が大部分を占めるため、記載を省略しております。"]) == nil)
        // 有形固定資産だけの文
        #expect(classify(["本邦に所在している有形固定資産の金額が大部分を占めるため、記載を省略しております。"]) == nil)
    }

    @Test func noOverseasSalesWinsOverNinetyPercent() {
        #expect(classify(["本邦以外の外部顧客への売上高がないため、該当事項はありません。"])
            == breakdownNotApplicableNoOverseasSales)
        #expect(classify(["海外売上高がないため、記載を省略しております。"])
            == breakdownNotApplicableNoOverseasSales)
        #expect(classify(["外部顧客への売上高は、全て本邦の外部顧客への売上高であるため、記載を省略しております。"])
            == breakdownNotApplicableNoOverseasSales)
        #expect(classify([
            "本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。",
            "本邦以外の外部顧客への売上高がないため、該当事項はありません。",
        ]) == breakdownNotApplicableNoOverseasSales)
    }

    /// のれん注記の「セグメント情報に同様」は地域ごとの情報ではない。本邦90%文だけを残す。
    /// source: code=6577 fy_end=2026-07-31 doc_id=S100Z940 page=77 field=geography
    @Test func goodwillSameAsSentenceIsNotGeographyDisclosure() {
        let ninety =
            "本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。"
        let goodwill =
            "（注）のれん償却額に関しては、セグメント情報に同様の情報を開示しているため、記載を省略しております。"
        #expect(!BreakdownExtractor.isGeographyDisclosureSentence(goodwill))
        #expect(BreakdownExtractor.isGeographyDisclosureSentence(ninety))
        #expect(
            BreakdownExtractor.geographyDisclosureSentences(from: [goodwill, ninety]) == [ninety])
        #expect(
            classify([goodwill, ninety]) == breakdownNotApplicableDomesticDominant90pct)
        #expect(
            BreakdownExtractor.geographyOmissionTakesPriority(
                overSameAs: breakdownNotApplicableDomesticDominant90pct))
        #expect(
            BreakdownExtractor.geographyOmissionTakesPriority(
                overSameAs: breakdownNotApplicableNoOverseasSales))
        #expect(
            !BreakdownExtractor.geographyOmissionTakesPriority(
                overSameAs: breakdownNotApplicableNotFound))
    }

    @Test func unrelatedNinetyPercentSentencesStayNil() {
        // 有形固定資産だけの 90% 文
        #expect(classify(["本邦に所在している有形固定資産の金額が連結貸借対照表の有形固定資産の金額の90％を超えるため、記載を省略しております。"]) == nil)
        // 製品 90% 文
        #expect(classify(["単一の製品・サービスの区分の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。"]) == nil)
        // 本邦以外に拠点が無い文は、ユーザー判断で海外売上なし（売上の語は無いが、地域別を分ける対象が無い）
        #expect(classify(["本邦以外の国又は地域に所在する連結子会社及び在外支店がないため、該当事項はありません。"])
            == breakdownNotApplicableNoOverseasSales)
        #expect(classify(["本邦以外の国又は地域に所在する支店及び連結子会社がないため該当事項はありません。"])
            == breakdownNotApplicableNoOverseasSales)
        // セグメントと同一の省略は same_as 側で扱う
        #expect(classify(["セグメント情報に同様の情報を開示しているため、記載を省略しています。"]) == nil)
        #expect(classify([]) == nil)
    }

    @Test func splitSentencesKeepsNonOmissionSentences() {
        let sentences = BreakdownExtractor.splitSentences("(1) 売上高\n本邦以外の外部顧客への売上高がないため、該当事項はありません。(2) 有形固定資産\n記載を省略しております。")
        #expect(sentences == [
            "(1) 売上高本邦以外の外部顧客への売上高がないため、該当事項はありません。",
            "(2) 有形固定資産記載を省略しております。",
        ])
    }

    /// 言い回し漏れ（地域別が未算出だった会社）。原文は実有報の「地域ごとの情報」。
    /// source: code=3201 doc_id=S100XLV8 / code=2594 doc_id=S100YK1N / code=2961 doc_id=S100XCJ8 / code=9252
    @Test func overseasSmallAndAllDomesticWordings() {
        #expect(classify(["連結売上高に占める海外売上高の割合が10％未満であるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["本邦以外の外部顧客への売上高が僅少なため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["本邦の外部顧客への売上収益が当社グループの売上収益のほとんどを占めるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["本邦の外部顧客への売上高が連結損益計算書の売上高の全てを占めるため、記載を省略しております。"])
            == breakdownNotApplicableNoOverseasSales)
        // 有形固定資産だけの文や、事業説明の文は拾わない
        #expect(classify(["海外に所在する有形固定資産が僅少なため、記載を省略しております。"]) == nil)
        #expect(classify(["海外売上高の割合は10％未満です。"]) == nil)
    }

    /// 3993 PKSHA: 25/09期は「本邦以外の顧客、所在資産がない」、26/09期は「重要性が乏しい」（割合の記載なし）。
    /// 7354: 国内の顧客への売上収益だけで「地域毎」の情報を省略。
    @Test func overseasCustomersAndAssetsWordings() {
        #expect(classify(["本邦以外の顧客、所在資産がないため、記載を省略しております。"])
            == breakdownNotApplicableNoOverseasSales)
        #expect(classify(["本邦以外の顧客、所在資産に重要性が乏しいため、記載を省略しております。"])
            == breakdownNotApplicableDomesticImmaterialOverseas)
        #expect(isDeterministicBreakdownNotApplicableReason(breakdownNotApplicableDomesticImmaterialOverseas))
        #expect(BreakdownExtractor.geographyOmissionTakesPriority(
            overSameAs: breakdownNotApplicableDomesticImmaterialOverseas))
        #expect(classify(["連結損益計算書の売上収益は、日本国内の顧客への売上収益によるものであることから、地域毎の売上収益の記載を省略しています。"])
            == breakdownNotApplicableNoOverseasSales)
        // 有形固定資産だけの重要性文は拾わない。
        #expect(classify(["本邦に所在している有形固定資産に重要性が乏しいため、記載を省略しております。"]) == nil)
    }

    /// 一国で売上の10%を超える国がない（国内の割合は述べない）。source: code=1952 doc_id=S100W6DZ / S100YDMT、3627
    @Test func singleCountryUnderTenPercentIsNoCountryOver10pct() {
        let revenue = "外部顧客への売上高の一国に係る金額が連結損益計算書の売上高の10％を超える国はないため、記載を省略しています。"
        let ppe = "有形固定資産の一国に係る金額が連結貸借対照表の有形固定資産の10％を超える国はないため、記載を省略しています。"
        #expect(classify([revenue]) == breakdownNotApplicableNoCountryOver10pct)
        #expect(classify([ppe]) == nil)
        #expect(isDeterministicBreakdownNotApplicableReason(breakdownNotApplicableNoCountryOver10pct))
        // 国内の割合は述べないので、国内90%超にも海外売上なしにもしない。
        #expect(classify([revenue]) != breakdownNotApplicableDomesticDominant90pct)
    }

    /// 語順が逆の90%超と、販売先の把握困難。source: code=7595 / 7490 / 9857 / 3668 / 4176 / 7048
    @Test func shareWordingAndCustomerNotTrackable() {
        #expect(classify(["連結損益計算書の売上高に占める本邦の割合が90％を超えているため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["外部顧客への売上高の合計に占める日本の割合が90％を超えるため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["当社グループはネットワーク上でプラットフォームを通じて外部顧客へ販売を行っていることから個別の販売先の把握が困難であるため、記載を省略しております。"])
            == breakdownNotApplicableRegionNotDisclosed)
        #expect(classify(["個別の役務の提供を受ける者の把握が困難であるため、記載を省略しております。"])
            == breakdownNotApplicableRegionNotDisclosed)
        // 有形固定資産の割合だけの文は拾わない
        #expect(classify(["有形固定資産に占める本邦の割合が90％を超えているため、記載を省略しております。"]) == nil)
    }

    /// 当期の注記に前期の文が並ぶ。当期に別の地域の記述があるとき、前期の「本邦90％超」を理由にしない。
    /// source: code=1952 doc_id=S100W6DZ（2025年3月期。当期は「一国に係る金額が10％を超える国はない」）
    @Test func priorPeriodSentenceIsNotUsedWhenCurrentPeriodHasItsOwn() {
        let prior = "本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。"
        let currentOwn = "外部顧客への売上高の一国に係る金額が連結損益計算書の売上高の10％を超える国はないため、記載を省略しています。"
        let block = [
            "【関連情報】", "前連結会計年度(自 2023年4月1日 至 2024年3月31日)", "2 地域ごとの情報", "(1)売上高", prior,
            "当連結会計年度(自 2024年4月1日 至 2025年3月31日)", "2\u{00A0}地域ごとの情報", "(1)売上高", currentOwn,
        ]
        let all = [prior, currentOwn]
        #expect(BreakdownExtractor.classifyGeographyOmissionForCurrentPeriod(blocks: [(block, false)], allSentences: all)
            == breakdownNotApplicableNoCountryOver10pct)
        // 当期の文が同じ言い回しなら当期の文で判定する（2024年3月期）。
        let sameBlock = [
            "前連結会計年度(自 2022年4月1日 至 2023年3月31日)", "(1)売上高", prior,
            "当連結会計年度(自 2023年4月1日 至 2024年3月31日)", "(1)売上高", prior,
        ]
        #expect(BreakdownExtractor.classifyGeographyOmissionForCurrentPeriod(blocks: [(sameBlock, false)], allSentences: [prior])
            == breakdownNotApplicableDomesticDominant90pct)
        // 前期の context の TextBlock は見出しが無くても前期の文（1952 S100W6DZ: 当期の本文は別タグ）。
        #expect(BreakdownExtractor.classifyGeographyOmissionForCurrentPeriod(
            blocks: [([prior], true), (["2 地域ごとの情報", "(1)売上高", currentOwn], false)], allSentences: all) == breakdownNotApplicableNoCountryOver10pct)
        // 当期に地域の記述が無ければ従来どおり全文で判定する。
        let priorOnly = ["前連結会計年度(自 2022年4月1日 至 2023年3月31日)", "(1)売上高", prior, "当連結会計年度(自 2023年4月1日 至 2024年3月31日)"]
        #expect(BreakdownExtractor.classifyGeographyOmissionForCurrentPeriod(blocks: [(priorOnly, false)], allSentences: [prior])
            == breakdownNotApplicableDomesticDominant90pct)
        // 前期の見出しが無いブロックは全文で判定する。
        #expect(BreakdownExtractor.classifyGeographyOmissionForCurrentPeriod(blocks: [([prior], false)], allSentences: [prior])
            == breakdownNotApplicableDomesticDominant90pct)
    }

    /// 銀行: 顧客の地域別に収益を把握できず記載しない。有形固定資産の90%省略文だけでは売上の理由にしない。
    /// source: code=8304 doc_id=S100TV01 field=geography.segment_note
    @Test func regionNotTrackableIsRegionNotDisclosed() {
        let revenue = "資金運用収益、有価証券の売却益等及びデリバティブ取引関連収益等については、顧客の地域別に把握することが困難なため、地域毎の経常収益は記載しておりません。"
        let ppe = "本邦に所在している有形固定資産の金額が連結貸借対照表の有形固定資産の金額の90％を超えるため、記載を省略しております。"
        #expect(classify([revenue, ppe]) == breakdownNotApplicableRegionNotDisclosed)
        #expect(classify([ppe]) == nil)
        #expect(isDeterministicBreakdownNotApplicableReason(breakdownNotApplicableRegionNotDisclosed))
    }

    @Test func newReasonsAreDeterministic() {
        #expect(isDeterministicBreakdownNotApplicableReason(breakdownNotApplicableDomesticDominant90pct))
        #expect(isDeterministicBreakdownNotApplicableReason(breakdownNotApplicableNoOverseasSales))
    }

    /// 省略文を 1 セルだけの表で包む有報（7963 興研）。表のセルでも地の文として拾う。
    @Test func omissionSentenceInsideSingleCellTableIsKept() {
        let html = """
            <p>(1）売上高</p><div><table><tbody><tr><td><p>本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。</p></td></tr></tbody></table></div>
            """
        let sentences = BreakdownExtractor.omissionSentenceSources(in: html)
            .flatMap(BreakdownExtractor.splitSentences)
        #expect(classify(sentences) == breakdownNotApplicableDomesticDominant90pct)
    }

    /// 空の余白セルがあっても、中身のあるセルが1つだけなら地の文（6549 の型）。
    @Test func omissionSentenceInTableWithEmptySpacerCellIsKept() {
        let html = """
            <table><tbody><tr><td/></tr><tr><td><p>本邦の外部顧客への売上高が損益計算書の売上高の90％を超えるため、記載を省略しております。</p></td></tr></tbody></table>
            """
        let sentences = BreakdownExtractor.omissionSentenceSources(in: html)
            .flatMap(BreakdownExtractor.splitSentences)
        #expect(classify(sentences) == breakdownNotApplicableDomesticDominant90pct)
    }

    /// 複数セルの表（数値の表）は地の文に混ぜない。
    @Test func multiCellTableIsNotMixedIntoProse() {
        let html = "<p>注記</p><table><tr><td>日本</td><td>本邦の売上高は90％を超える</td></tr></table>"
        let joined = BreakdownExtractor.omissionSentenceSources(in: html).joined()
        #expect(!joined.contains("90％"))
    }

    // MARK: 地域ごとの情報（売上）がセグメント情報への参照だけの書類 → same_as: segment

    private func sameAs(_ sentences: [String]) -> String? {
        BreakdownExtractor.geographySameAsSegmentStatement(in: sentences)
    }

    /// source: code=7928 旭化学工業 doc_id=S100ZJE8 page=58 field=geography
    @Test func sameAsSegmentStatementOmittedBySameInformation() {
        let sentence = "２．地域ごとの情報(１）売上高セグメント情報に同様の情報を開示しているため、記載を省略しております。"
        #expect(sameAs([sentence]) == sentence)
        // 積水化学 4204 S100YBAY の文言（「いる」止まり、空白あり）
        #expect(sameAs(["２．地域ごとの情報 (１）売上高 セグメント情報に同様の情報を開示しているため、記載を省略している。"]) != nil)
    }

    /// source: code=7637 白銅 doc_id=S100YI9D page=90 field=geography（報告セグメントが地域別）
    @Test func sameAsSegmentStatementWhenReportableSegmentsAreRegions() {
        let sentence =
            "２．地域ごとの情報（１）売上高当社グループは報告セグメントを地域別のセグメントとしていることから、地域ごとの売上高については、「セグメント情報　３．報告セグメントごとの売上高、利益又は損失、資産、負債その他の項目の金額に関する情報」をご参照下さい。"
        #expect(sameAs([sentence]) == sentence)
    }

    /// source: code=7972 イトーキ doc_id=S100XRIU page=97 field=geography（記載の通り）
    @Test func sameAsSegmentStatementWhenPointedToSegmentTable() {
        let sentence =
            "２．地域ごとの情報(1) 売上高「３．報告セグメントごとの売上高、利益又は損失、資産、負債その他の項目の金額に関する情報及び収益の分解情報」に記載の通りです。"
        #expect(sameAs([sentence]) != nil)
    }

    @Test func sameAsSegmentStatementIgnoresOtherSentences() {
        // 有形固定資産だけがセグメント情報と同様
        #expect(sameAs(["２．地域ごとの情報(１）売上高(２）有形固定資産セグメント情報に同様の情報を開示しているため、記載を省略している。"]) == nil)
        // 製品及びサービスごとの情報（地域の見出しが無い）
        #expect(sameAs(["１．製品及びサービスごとの情報セグメント情報に同様の情報を開示しているため、記載を省略している。"]) == nil)
        // のれん注記の同様文
        #expect(sameAs(["（注）のれん償却額に関しては、セグメント情報に同様の情報を開示しているため、記載を省略しております。"]) == nil)
        // 本邦90%超の省略文（same_as ではない）
        #expect(sameAs(["２．地域ごとの情報(１）売上高本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略しております。"]) == nil)
        #expect(sameAs([]) == nil)
    }

    // MARK: 見出しごとの判定（製品及びサービスの省略文を地域と取り違えない）

    private func headedSameAs(_ sentences: [String]) -> String? {
        BreakdownExtractor.geographySameAsSegmentStatement(
            headed: BreakdownExtractor.headedSentences(from: sentences))
    }

    /// source: code=1959 クラフティア doc_id=S100YI0L 関連情報（製品の下の同様文、地域の下は本邦90%超）
    @Test func productHeadingSameAsSentenceIsNotGeography() {
        let sentences = [
            "１．製品及びサービスごとの情報",
            "セグメント情報に同様の情報を開示しているため、記載を省略している。",
            "２．地域ごとの情報",
            "(1)売上高",
            "本邦の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略している。",
            "(2)有形固定資産",
            "本邦に所在している有形固定資産の金額が連結貸借対照表の有形固定資産の金額の90％を超えるため、記載を省略している。",
        ]
        #expect(headedSameAs(sentences) == nil)
        let headed = BreakdownExtractor.headedSentences(from: sentences)
        #expect(headed.map(\.heading) == [.product, .geographySales, .geographyAssets])
        #expect(
            BreakdownExtractor.sentencesOnlyUnderNonGeographyHeadings(headed)
                == ["セグメント情報に同様の情報を開示しているため、記載を省略している。"])
    }

    /// source: code=7928 旭化学 doc_id=S100ZJE8（見出しと本文が別の文）
    @Test func geographySameAsWhenHeadingAndBodyAreSeparateSentences() {
        let body = "セグメント情報に同様の情報を開示しているため、記載を省略しております。"
        #expect(headedSameAs(["１．製品及びサービスごとの情報", "セグメント情報に同様の情報を開示しているため、記載を省略しております。", "２．地域ごとの情報", body]) == body)
        #expect(headedSameAs(["２．地域ごとの情報", "(1)売上高", body]) == body)
    }

    /// source: code=7637 白銅 doc_id=S100YI9D（「地域ごとの売上高については…ご参照」）
    @Test func geographySameAsWhenSalesReferenceLacksInformationWord() {
        let body = "当社グループは報告セグメントを地域別のセグメントとしていることから、地域ごとの売上高については、「セグメント情報　３．報告セグメントごとの売上高、利益又は損失、資産、負債その他の項目の金額に関する情報」をご参照下さい。"
        #expect(headedSameAs(["２．地域ごとの情報", "(1)売上高", body]) == body)
    }

    @Test func geographyAssetsReferenceIsNotSameAs() {
        #expect(
            headedSameAs([
                "２．地域ごとの情報", "(1)売上高", "本邦以外の外部顧客への売上高がないため、該当事項はありません。",
                "(2)有形固定資産", "セグメント情報に同様の情報を開示しているため、記載を省略している。",
            ]) == nil)
    }

    @Test func selfContainedGeographySentenceStillWorksUnderProductHeading() {
        let sentence = "地域ごとの情報は、セグメント情報に同様の情報を開示しているため、記載を省略しております。"
        #expect(headedSameAs(["１．製品及びサービスごとの情報", sentence]) == sentence)
    }

    // MARK: 地域の表が前期のものだけのとき（ダイキン S100OG1V）

    @Test func priorPeriodOnlyGeographyTablesAreDetected() {
        let prior = BreakdownTable(heading: "地域ごとの情報", markdown: "| 日本 | 100 |", period: "前期")
        let current = BreakdownTable(heading: "地域ごとの情報", markdown: "| 日本 | 110 |", period: "当期")
        func extracted(_ tables: [BreakdownTable]) -> ExtractedBreakdown {
            ExtractedBreakdown(method: tables.isEmpty ? "not_found" : "html_table", tables: tables, facts: [])
        }
        #expect(BreakdownExtractor.geographyTablesAreAllPriorPeriod(extracted([prior])))
        #expect(!BreakdownExtractor.geographyTablesAreAllPriorPeriod(extracted([prior, current])))
        #expect(!BreakdownExtractor.geographyTablesAreAllPriorPeriod(extracted([current])))
        #expect(!BreakdownExtractor.geographyTablesAreAllPriorPeriod(extracted([])))
    }

    /// source: code=6367 ダイキン doc_id=S100W3XO（セグメント注記の表は売上の節の後に利益・資産・その他の項目が続く）
    @Test func segmentNoteTableIsTrimmedToSalesSection() {
        let markdown = """
            | | 空調・冷凍機事業 | 化学事業 | 計 | その他 | 合計 | 調整額 | 連結財務諸表計上額 |
            | --- | --- | --- | --- | --- | --- | --- | --- |
            | 売上高 | | | | | | | |
            | 日本 | 700,000 | 80,000 | 780,000 | 5,044 | 785,044 | | 785,044 |
            | 米国 | 1,600,000 | 30,000 | 1,630,000 | 6,043 | 1,636,043 | | 1,636,043 |
            | 外部顧客への売上高 | 4,600,000 | 140,000 | 4,740,000 | 12,335 | 4,752,335 | | 4,752,335 |
            | セグメント利益 | 500,000 | 20,000 | 520,000 | 1,000 | 521,000 | -1,000 | 520,000 |
            | その他の項目 | | | | | | | |
            | 減価償却費 | 190,000 | 7,000 | 197,000 | 431 | 197,431 | | 197,431 |
            """
        let trimmed = BreakdownExtractor.trimToSegmentSalesSection(markdown)
        #expect(trimmed.contains("日本"))
        #expect(trimmed.contains("外部顧客への売上高"))
        #expect(!trimmed.contains("セグメント利益"))
        #expect(!trimmed.contains("減価償却費"))
        // 区切りの行が無い表はそのまま。
        let plain = "| | 売上高 |\n| --- | --- |\n| 日本 | 100 |\n| 米国 | 200 |"
        #expect(BreakdownExtractor.trimToSegmentSalesSection(plain) == plain)
    }

    @Test func consolidatedColumnIsKeptWhenPresent() {
        let markdown = """
            | | 空調・冷凍機事業 | 化学事業 | 計 | その他 | 合計 | 調整額 | 連結財務諸表計上額 |
            | --- | --- | --- | --- | --- | --- | --- | --- |
            | 日本 | 700,000 | 80,000 | 780,000 | 5,044 | 785,044 | | 785,044 |
            | 米国 | 1,600,000 | 30,000 | 1,630,000 | 6,043 | 1,636,043 | | 1,636,043 |
            """
        let narrowed = BreakdownExtractor.keepingConsolidatedColumn(markdown)
        #expect(narrowed.contains("連結財務諸表計上額"))
        #expect(narrowed.contains("785,044"))
        #expect(!narrowed.contains("780,000"))
        #expect(!narrowed.contains("空調・冷凍機事業"))
        // 該当列が無い表はそのまま。
        let plain = "| | 売上高 |\n| --- | --- |\n| 日本 | 100 |\n| 米国 | 200 |"
        #expect(BreakdownExtractor.keepingConsolidatedColumn(plain) == plain)
    }

    /// source: code=4204 積水化学 doc_id=S100YBAY（「計」が報告セグメント小計と総合計の2列）
    @Test func rightmostTotalColumnIsKeptWhenNoConsolidatedColumn() {
        let markdown = """
            | | 住宅 | 環境 | 計 | その他 | 調整額 | 計 |
            | --- | --- | --- | --- | --- | --- | --- |
            | 日本 | 500,000 | 300,000 | 800,000 | 88,981 | 2,476 | 891,457 |
            | 北米 | 100,000 | 40,000 | 140,000 | 3,000 | 737 | 143,737 |
            """
        let narrowed = BreakdownExtractor.keepingConsolidatedColumn(markdown)
        #expect(narrowed.contains("891,457"))
        #expect(narrowed.contains("143,737"))
        #expect(!narrowed.contains("800,000"))
        #expect(!narrowed.contains("住宅"))
    }

    /// source: code=7972 イトーキ doc_id=S100XRIU（表の直前の「４．…増加額には、…」は脚注）
    @Test func numberedProseFootnoteIsNotAnAssetCaption() {
        #expect(BreakdownExtractor.isNumberedFootnoteLine(
            "４．減価償却費、有形固定資産及び無形固定資産の増加額には、長期前払費用とその償却額が含まれております。"))
        #expect(!BreakdownExtractor.isNumberedFootnoteLine("２．有形固定資産"))
        #expect(!BreakdownExtractor.isNumberedFootnoteLine("２．地域ごとの情報"))
    }

    /// source: code=7508 S100YI5T（句点が無いまま段落が2つに分かれた「90％超」の省略文）
    @Test func domesticDominantSentenceSplitAcrossParagraphs() {
        let sentences = [
            "本邦の売上高及び資産の金額は、全セグメントの売上高の合計及び資産の金額の合計に占める割合",
            "　がいずれも 90％超であるため、地域ごとの情報の記載を省略しております。",
        ]
        #expect(BreakdownExtractor.classifyGeographyOmission(sentences: sentences)
            == breakdownNotApplicableDomesticDominant90pct)
        // 句点で終わる文はつなげない。
        #expect(BreakdownExtractor.classifyGeographyOmission(sentences: [
            "本邦の売上高及び資産の金額は、全セグメントの売上高の合計に占める割合。",
            "がいずれも 90％超であるため、記載を省略しております。",
        ]) == nil)
    }

    /// source: code=335A doc_id=S100ZQPX（25/09期 S100XCAD も同文）
    @Test func overseasNotReachingTenPercentIsDomesticDominant() {
        #expect(classify(["本邦以外の外部顧客への売上高が損益計算書の売上高の10％に満たないため、記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
    }

    @Test func regionRelatedInformationHeadingIsGeographyKeyword() {
        #expect(Xbrl.geographyHeadingKeywords.contains("地域に関する情報"))
        #expect(Xbrl.geographyRevenueDecompositionTextBlockTags.contains(
            "NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock"))
        #expect(Xbrl.geographyRevenueDecompositionTextBlockTags.contains(
            "NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock"))
    }

    // MARK: 前の表の脚注が、後続の売上表（当期）を資産表として落とさない

    /// source: code=6754 アンリツ doc_id=S100YH5E 地域別に関する情報（前期表・脚注・当期表の並び）
    @Test func footnoteBetweenTablesDoesNotMakeNextTableAnAssetTable() throws {
        let html = """
            <div>
            <p>(4) 地域別に関する情報</p>
            <p>売上収益及び非流動資産（金融商品、繰延税金資産及び退職給付に係る資産を除く）の地域別内訳は以下のとおりです。</p>
            <p>前連結会計年度（自　2024年４月１日　至　2025年３月31日）</p>
            <table><tr><td>日本</td><td>36,378</td></tr></table>
            <p>（注4）米国及び中国における非流動資産（金融商品、繰延税金資産及び退職給付に係る資産を除く）につきましては、重要性が乏しいため、記載を省略しております。</p>
            <p>当連結会計年度（自　2025年４月１日　至　2026年３月31日）</p>
            <table><tr><td>日本</td><td>39,885</td></tr></table>
            </div>
            """
        let doc = try SwiftSoup.parse(html)
        let tables = try doc.select("table").array()
        #expect(tables.count == 2)
        for table in tables {
            let caption = try #require(BreakdownExtractor.nearestGeographyMetricCaption(before: table))
            #expect(!BreakdownExtractor.isGeographyAssetMetricCaption(caption))
        }
    }

    /// 前の表を説明する文（句点つき）は、次の表の指標のキャプションにしない。
    /// source: code=2120 doc_id=S100X8TY（前期の売上表・当期の非流動資産表の間の注記文）、code=4536 doc_id=S100YDH1（スイスの注記）
    @Test func trailingNoteSentenceDoesNotMakeNextTableAnAssetTable() throws {
        let html = """
            <div>
            <p>地域に関する情報</p>
            <p>外部顧客からの売上収益</p>
            <table><tr><td>日本</td><td>26,249</td></tr></table>
            <p>地域別非流動資産は、資産の所在地によっており、金融商品、繰延税金資産及び退職給付に係る資産を含んでおりません。</p>
            <table><tr><td>日本</td><td>28,094</td></tr></table>
            <p>３　スイスにおける非流動資産は16,167百万円です。</p>
            <table><tr><td>日本</td><td>146,800</td></tr></table>
            </div>
            """
        let doc = try SwiftSoup.parse(html)
        let tables = try doc.select("table").array()
        #expect(tables.count == 3)
        for table in tables.dropFirst() {
            let caption = try #require(BreakdownExtractor.nearestGeographyMetricCaption(before: table))
            #expect(!BreakdownExtractor.isGeographyAssetMetricCaption(caption), "\(caption)")
        }
        #expect(BreakdownExtractor.isTrailingNoteSentence("３　スイスにおける非流動資産は16,167百万円です。"))
        #expect(!BreakdownExtractor.isTrailingNoteSentence("地域別非流動資産は次のとおりです。"))
        #expect(!BreakdownExtractor.isTrailingNoteSentence("地域別非流動資産"))
    }

    /// 本邦以外の売上は「重要性が乏しい」として省略（国内中心）。source: code=7514 doc_id=S100ZJ6D、6037・6230・7610・7822
    @Test func overseasImmaterialIsDomesticDominant() {
        #expect(classify(["本邦以外の外部顧客への売上高は重要性が乏しいため記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        #expect(classify(["本邦以外の外部顧客への売上高は、金額的に重要性が乏しいため記載を省略しております。"])
            == breakdownNotApplicableDomesticDominant90pct)
        // 有形固定資産だけの文は拾わない
        #expect(classify(["本邦以外に所在する有形固定資産は重要性が乏しいため記載を省略しております。"]) == nil)
    }

    @Test func numberedFootnoteLineDetection() {
        #expect(BreakdownExtractor.isNumberedFootnoteLine("（注4）米国及び中国における非流動資産"))
        #expect(BreakdownExtractor.isNumberedFootnoteLine("(注１)連結子会社"))
        #expect(BreakdownExtractor.isNumberedFootnoteLine("（注）１．調整額"))
        #expect(!BreakdownExtractor.isNumberedFootnoteLine("所在地別の非流動資産（注4）"))
        #expect(!BreakdownExtractor.isNumberedFootnoteLine("売上収益及び非流動資産の地域別内訳"))
    }

    /// source: code=4324 doc_id=S100QHOJ fy_end=2022-12-31（収益の注記。「主要なサービス」の節の後に「地域市場別内訳」の節、列は事業・小計・内部取引調整・合計）
    @Test func regionMarketSectionIsNarrowedToSubtotalColumn() {
        let markdown = """
            | 当連結会計年度 | 当連結会計年度 | 当連結会計年度 | 当連結会計年度 | （単位：百万円） | （単位：百万円） |
            | --- | --- | --- | --- | --- | --- |
            | | セグメント | セグメント | セグメント | 内部取引調整 | 合計 |
            | | 国内事業 | 海外事業 | 小計 | 内部取引調整 | 合計 |
            | 主要なサービス | | | | | |
            | 広告業 | 421,126 | 714,948 | 1,136,075 | － | － |
            | 合計 | 530,133 | 714,948 | 1,245,082 | △1,198 | 1,243,883 |
            | 地域市場別内訳 | | | | | |
            | 日本 | 530,133 | － | 530,133 | － | － |
            | EMEA（欧州・中東・アフリカ） | － | 275,411 | 275,411 | － | － |
            | Americas（米州） | － | 324,013 | 324,013 | － | － |
            | APAC（アジア太平洋） | － | 115,523 | 115,523 | － | － |
            | 合計 | 530,133 | 714,948 | 1,245,082 | △1,198 | 1,243,883 |
            """
        let narrowed = BreakdownExtractor.narrowingToRegionMarketSection(markdown)
        #expect(narrowed.contains("日本"))
        #expect(narrowed.contains("275,411"))
        #expect(narrowed.contains("1,245,082"))
        #expect(!narrowed.contains("海外事業"))
        #expect(!narrowed.contains("広告業"))
        #expect(!narrowed.contains("1,243,883"))
        // 地域の節が無い表はそのまま。
        let plain = "| | 小計 |\n| --- | --- |\n| 日本 | 100 |\n| 合計 | 100 |"
        #expect(BreakdownExtractor.narrowingToRegionMarketSection(plain) == plain)
    }

    /// 省略理由が無く表も作れなかった書類のうち、地域別の売上が開示されている形。
    @Test func disclosedGeographySalesAreDetected() {
        let disclosed = [
            // 2388 S100ZR2Z: 表にせず 1 文。
            "２．地域ごとの情報 (1)売上高 日本1,036,932千円アジア136,056千円合計1,172,988千円 (2)有形固定資産",
            // 5411 S100YCUD: 収益の注記を参照。
            "(4)外部顧客への売上収益の地域別情報 「27.売上収益」に記載しております。 (5)非流動資産の地域別情報",
            // 4519 S100XTBJ: 見出しなしの表。
            "日本 506,336 海外 571,467 合計 1,077,803 （注）売上収益は顧客の所在地を基礎として分類しております。",
            // 6481 S100XRWN
            "地域別のセグメントから構成されており、「日本」、「米州」を報告セグメントとしております。",
        ]
        for text in disclosed {
            #expect(BreakdownExtractor.textShowsGeographySales(text), "\(text)")
        }
    }

    @Test func undisclosedGeographySalesAreNotDetected() {
        let undisclosed = [
            "２．地域ごとの情報 (1)売上高 該当事項はありません。 (2)有形固定資産 日本 23,102 オーストリア 450,623",
            "２．地域ごとの情報 (1)事業収益 該当事項はありません。 ３．主要な顧客ごとの情報 日本製薬 1,000,000",
            "地域ごとの情報 本邦以外の外部顧客への売上高がないため、該当事項はありません。",
        ]
        for text in undisclosed {
            #expect(!BreakdownExtractor.textShowsGeographySales(text), "\(text)")
        }
    }
}
