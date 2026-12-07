// 事業別・地域別売上の比較用コモンモデル（内訳取り込み, docs/breakdown.md）
// BreakdownExtractor の xbrl_facts 結果を BreakdownSnapshot（比較可能な正規化スナップショット）へ写す。
//
// html_table 由来（method == "html_table"）は行パース未実装のため対象外（nil を返す）。
// 銀行等の金融機関は segmentExternalRevenueTags に一致するタグを持たないため、
// 自然に nil（対象外）になる。

import Foundation

struct BreakdownRow: Equatable {
    var labelRaw: String
    // XBRL ラベルリンクベースから解決した日本語ラベル（xbrl_facts 経路のみ。html_table/LLM 経路は
    // labelRaw が既に開示書類のテキストそのもの＝日本語のため nil のまま。公開層で
    // `label ?? labelRaw` にフォールバックする）。
    var label: String? = nil
    var amount: Double
    var share: Double?
    var profit: Double?  // 対応する利益タグが無ければ nil（任意フィールド）
    var rowKind: String  // "segment" | "subtotal" | "reconciling"
    /// notes「設備投資等の概要」の設備内容・目的。その他の軸は nil。
    var description: String? = nil
    /// 収益分解・うち内数の親区分。他軸の加算行は nil。
    var categoryGroup: String? = nil
    /// 収益分解・うち内数の明細。フラット表・加算行は nil。
    var category: String? = nil
    /// `segment` 軸の行: business / geographic。
    var segmentBasis: String? = nil
    /// 90%省略の1行など。
    var disclosureBasis: String? = nil
    /// XBRL `decimals` 属性。HTML 行は nil。
    var decimals: Int? = nil
}

struct BreakdownSnapshot: Equatable {
    var axis: String  // "segment" | "product_service" | "geography"
    var denominator: Double
    // 採用した分母の出所（監査・再現用）。xbrl_facts 経路は実際に使った XBRL タグ名
    // （例: "SalesToExternalCustomersIFRS"）、html_table 経路は XBRL タグが存在しないため
    // sentinel 文字列 "income_statement.sales" を使う（意図的な語彙の使い分け）。
    var denominatorTag: String
    var rows: [BreakdownRow]
    var sourceKind: String  // "xbrl_facts"（本ファイル） | "html_table"（GeographyBreakdownLLMNormalizer） | "revenue_recognition"（RevenueRecognitionColumnNormalizer） | "segment_info"（SegmentInfoLLMNormalizer） | "same_as"
    var needsReview: Bool
    var warnings: [String]
    var sameAs: String? = nil
    var disclosureBasis: String? = nil
    var employeesJoin: String? = nil
}

enum BreakdownFactPeriod {
    case current
    case prior
}

enum BreakdownNormalizer {

    /// ExtractedBreakdown（xbrl_facts）と連結外部売上から BreakdownSnapshot を組み立てる。
    /// 適用不可（html_table / not_found / 該当タグなし）の場合は nil。
    /// 銀行等、外部売上高に相当する概念を持たない金融機関は粗利益/営業純益基準へフォールバックする。
    /// 財務取り込み の `sales` が欠損していても（保険の経常収益ラベルのみ・東宝など）、
    /// セグメント注記に外部顧客売上タグがあれば内部小計基準で解決する
    /// （実データ: SOMPO / MS&AD / 第一生命 / T&D / 東宝、2026-07-24）。
    /// セグメント dimension が付かない全社合計 fact は `EntityTotal` 小計行として残す
    /// （第一生命: 計 11,373,330 ≠ 連結財務諸表計上額 9,873,251）。
    /// `profitTagOverride` は決定論で利益タグが決まらず、Jev が既存の行から選んだタグ
    ///（`SegmentProfitJevPicker`）。外部売上基準の経路だけに効く（銀行・保険は専用タグ）。
    /// `reportableSegmentAxis` は segment 軸から呼ぶとき true。報告セグメントの member は
    /// 地域名でも事業名でもそのまま報告セグメントなので、事業／地域の軸判定で要レビューにしない。
    static func normalize(
        _ result: ExtractedBreakdown, consolidatedSales: Double?,
        labelsByTag: [String: String] = [:], profitTagOverride: String? = nil,
        reportableSegmentAxis: Bool = false, salesTagOverride: String? = nil
    ) -> BreakdownSnapshot? {
        guard result.method == "xbrl_facts", !result.facts.isEmpty else { return nil }

        if let consolidatedSales, consolidatedSales != 0,
           let snapshot = normalizeSalesBasis(
               facts: result.facts, tables: result.tables, rowLabelsByTag: result.rowLabelsByTag,
               consolidatedSales: consolidatedSales, labelsByTag: labelsByTag,
               profitTagOverride: profitTagOverride, reportableSegmentAxis: reportableSegmentAxis,
               salesTagOverride: salesTagOverride)
        {
            return snapshot
        }
        // 連結売上が取れないときでも、セグメント側の外部顧客売上タグで分母を組む
        // （財務取り込み sales=null の保険・一部事業会社向け。LLM 経路に落とさない）。
        if let external = normalizeInternalSubtotalBasis(
            facts: result.facts, tables: result.tables, rowLabelsByTag: result.rowLabelsByTag,
            amountTags: Xbrl.segmentExternalRevenueTags,
            profitTags: Xbrl.segmentProfitTags, warningPrefix: "external_revenue",
            labelsByTag: labelsByTag, profitTagOverride: profitTagOverride)
        {
            return external
        }
        if let bank = normalizeInternalSubtotalBasis(
            facts: result.facts, tables: result.tables, rowLabelsByTag: result.rowLabelsByTag,
            amountTags: Xbrl.segmentBankGrossProfitTags,
            profitTags: Xbrl.segmentBankNetOperatingProfitTags, warningPrefix: "bank",
            labelsByTag: labelsByTag)
        {
            return bank
        }
        return normalizeInternalSubtotalBasis(
            facts: result.facts, tables: result.tables, rowLabelsByTag: result.rowLabelsByTag,
            amountTags: Xbrl.segmentInsuranceRevenueTags,
            profitTags: Xbrl.segmentInsuranceServiceResultTags, warningPrefix: "insurance",
            labelsByTag: labelsByTag)
    }

    /// 外部売上高を分母とする通常経路（ホワイトリスト → カバレッジ発見フォールバック）。
    private static func normalizeSalesBasis(
        facts: [BreakdownFact], tables: [BreakdownTable], rowLabelsByTag: [String: Set<String>],
        consolidatedSales: Double, labelsByTag: [String: String] = [:],
        profitTagOverride: String? = nil, reportableSegmentAxis: Bool = false,
        salesTagOverride: String? = nil
    ) -> BreakdownSnapshot? {
        var denominatorNeedsReview = false
        let denominatorTag: String
        if let salesTagOverride {
            denominatorTag = salesTagOverride
        } else if let whitelisted = Xbrl.segmentExternalRevenueTags.first(where: { tag in
            facts.contains(where: { $0.tag == tag })
        }) {
            denominatorTag = whitelisted
        } else if let discovered = discoverDenominatorTagByCoverage(
            facts: facts, consolidatedSales: consolidatedSales)
        {
            denominatorTag = discovered.tag
            denominatorNeedsReview = discovered.needsReview
        } else {
            return nil
        }

        let perMember = withEntityTotal(
            resolvePerMember(facts: facts, tag: denominatorTag), facts: facts, tag: denominatorTag)
        guard !perMember.isEmpty else { return nil }

        // 利益は任意フィールド（対応する利益タグが無い/取れない member は profit=nil のまま）。
        let profitTag = profitTagOverride ?? segmentProfitTag(
            facts: facts, tables: tables, rowLabelsByTag: rowLabelsByTag, amountTag: denominatorTag,
            fallbackTags: Xbrl.segmentProfitTags)
        var profitByMember = profitTag.map { resolvePerMember(facts: facts, tag: $0) } ?? [:]
        if let profitTag {
            profitByMember = withEntityTotal(profitByMember, facts: facts, tag: profitTag)
        }

        // 1次判定: タクソノミ標準の小計・調整 member を名称で分類する。
        var kinds: [String: String] = [:]
        for member in perMember.keys {
            if BreakdownMemberRoles.isReconciling(member) {
                kinds[member] = "reconciling"
            } else if Xbrl.segmentSubtotalMemberNames.contains(member) {
                kinds[member] = "subtotal"
            } else {
                kinds[member] = "segment"
            }
        }
        // 2次判定（数値の安全網）: 名称未収載の合計行を分母一致で補足する。
        // ただし segment 候補が1件しかない場合は適用しない
        // （単一セグメント企業では amount ≈ denominator が正しい姿であり、小計ではない）。
        // 売上の99%超を占める主力セグメント（IIJ のネットワークサービス及びSI事業）は小計にしない。
        // 本物の合計なら残りのセグメントの和も同じ規模になる。
        let segmentCandidates = perMember.keys.filter { kinds[$0] == "segment" }
        if segmentCandidates.count > 1 {
            for member in segmentCandidates {
                let amount = perMember[member]!.value
                let others = segmentCandidates.filter { $0 != member }
                    .reduce(0.0) { $0 + perMember[$1]!.value }
                if abs(amount - consolidatedSales) / abs(consolidatedSales) < 0.01,
                   abs(others) >= abs(amount) * 0.5
                {
                    kinds[member] = "subtotal"
                }
            }
        }

        // 3次判定（親子の二重計上）: 報告セグメントの親（子の合計に一致する member）が子と同居し、
        // 足すと連結を 5% 超えるとき、親を小計に落とす（花王 S100VFNW: コンシューマープロダクツ事業が
        // 化粧品・HBC・ハイジーン・ライフケアの親）。社名・member 名は見ない。
        demoteAggregateParentSegments(
            kinds: &kinds, amounts: perMember.mapValues(\.value), total: consolidatedSales)

        // 高島屋型: 財務取り込み が NetSales（売上高）を取る一方、セグメント注記の
        // RevenuesFromExternalCustomers は営業収益ベース。財務取り込み 売上を分母にしたままだと
        // amount/denominator が 1 を大きく超え比較不能になる（実データ: S100Y4X5、2026-07-25）。
        // 小計（または segment 合計）が 財務取り込み 売上と ±5% 超乖離するときは注記側に揃える。
        // segmentSum は 2 次判定後の kinds で再集計する（小計へ昇格した行を含めない）。
        let segmentSum = perMember.keys.filter { kinds[$0] == "segment" }
            .reduce(0.0) { $0 + perMember[$1]!.value }
        let subtotalCandidates = perMember.keys.filter { kinds[$0] == "subtotal" }
        let segmentConsistentDenominator: Double? = {
            if let closest = subtotalCandidates.min(by: {
                abs(perMember[$0]!.value - segmentSum) < abs(perMember[$1]!.value - segmentSum)
            }) {
                let subtotalValue = perMember[closest]!.value
                if abs(subtotalValue) > 0,
                   abs(subtotalValue - segmentSum) / abs(subtotalValue) <= 0.05
                {
                    return subtotalValue
                }
            }
            return segmentSum != 0 ? segmentSum : nil
        }()

        var denominator = consolidatedSales
        var warnings: [String] = []
        // 名称一致小計で裏取りできた揃えは needs_review にしない（高島屋型）。
        // 小計が無く segmentSum だけに落ちる揃えは抽出不全の疑いがあるため要レビュー
        // （Opus 監査 2026-07-25）。
        var uncorroboratedDenominatorAlignment = false
        // セグメント和と小計がほぼ一致（0.5%以内）して、財務の売上が2%超ずれるときも揃える
        // （8699 S100YJQ6: 財務の売上高 55,263 は営業収益 57,879 の一部。5%未満のずれで
        // 揃えず、構成比の合計が 104.7% になっていた）。調整額込みで売上に合う保険会社
        // （8750 S100YC7A / 8725 S100YNCJ）は、報告セグメント小計と一致しても揃えない。
        let reconcilingSum = perMember.keys.filter { kinds[$0] == "reconciling" }
            .reduce(0.0) { $0 + perMember[$1]!.value }
        let closesWithReconciling = consolidatedSales != 0
            && abs(segmentSum + reconcilingSum - consolidatedSales) / abs(consolidatedSales) <= 0.005
        let tightlyCorroborated = !closesWithReconciling && segmentConsistentDenominator.map { aligned in
            aligned != 0 && abs(segmentSum - aligned) / abs(aligned) <= 0.005
                && subtotalCandidates.contains { member in
                    abs(perMember[member]!.value - aligned) / abs(aligned) <= 0.005
                }
        } ?? false
        let alignmentThreshold = tightlyCorroborated ? 0.02 : 0.05
        if let aligned = segmentConsistentDenominator, aligned != 0,
           abs(consolidatedSales - aligned) / abs(aligned) > alignmentThreshold
        {
            denominator = aligned
            warnings.append("sales_denominator_aligned_to_segment_total")
            let corroboratedBySubtotal = subtotalCandidates.contains { member in
                let value = perMember[member]!.value
                return abs(value) > 0 && abs(value - aligned) / abs(aligned) <= 0.05
            }
            if !corroboratedBySubtotal {
                uncorroboratedDenominatorAlignment = true
            }
        }

        let rows = perMember.keys.sorted().map { member -> BreakdownRow in
            let fact = perMember[member]!
            return BreakdownRow(
                labelRaw: member,
                label: labelsByTag[member],
                amount: fact.value,
                share: fact.value / denominator,
                profit: profitByMember[member]?.value,
                rowKind: kinds[member]!,
                decimals: parseXBRLDecimals(fact.decimals)
            )
        }

        let (axis, axisAmbiguous) = classifyAxis(rows: rows)
        let axisNeedsReview = axisAmbiguous && !reportableSegmentAxis
        if axisNeedsReview { warnings.append("axis_ambiguous") }
        if denominatorNeedsReview { warnings.append("denominator_tag_ambiguous") }

        return BreakdownSnapshot(
            axis: axis,
            denominator: denominator,
            denominatorTag: denominatorTag,
            rows: rows,
            sourceKind: "xbrl_facts",
            needsReview: axisNeedsReview || denominatorNeedsReview || uncorroboratedDenominatorAlignment,
            warnings: warnings
        )
    }

    /// 銀行・保険等、外部売上高に相当する概念を持たない業種向けの共通フォールバック経路
    /// （実データ検証: 三菱UFJ「NetRevenue」＝粗利益／「OperatingProfit」＝営業純益、
    /// 三井住友「ConsolidatedGrossProfit」／「ConsolidatedNetBusinessProfit」、
    /// 東京海上「InsuranceRevenueIFRS」＝保険収益／「InsuranceServiceResultIFRS」＝
    /// 保険サービス損益、issue調査 2026-07-21）。分母は外部から渡される連結売上高ではなく、
    /// `segmentSubtotalMemberNames` に名称一致する小計 member 自身の値を使う。複数の
    /// 小計候補がある場合（三菱UFJ: 全社合計と顧客部門のみの部分合計の2種）は、segment 行の
    /// 合計に最も近い値（＝真の全社合計）を採用する。単純な最大値採用だと、市場部門が赤字の期に
    /// 部分合計の方が全社合計より大きくなり誤って選ばれることがあるため（golden データ検証）。
    /// 名称一致する小計が無い場合は segment 行の合計にフォールバックし needsReview を立てる
    /// （裏取りが名称一致より弱いため）。軸は常に business 固定（`classifyAxis` は
    /// 「Japanese...」のような事業本部名を地域名の部分一致で誤検知するため、この経路では
    /// 地域別開示が来る想定が無く再利用しない）。
    private static func normalizeInternalSubtotalBasis(
        facts: [BreakdownFact], tables: [BreakdownTable], rowLabelsByTag: [String: Set<String>],
        amountTags: [String], profitTags: [String], warningPrefix: String,
        labelsByTag: [String: String] = [:], profitTagOverride: String? = nil
    ) -> BreakdownSnapshot? {
        guard let amountTag = amountTags.first(where: { tag in
            facts.contains(where: { $0.tag == tag })
        }) else { return nil }

        let perMember = withEntityTotal(
            resolvePerMember(facts: facts, tag: amountTag), facts: facts, tag: amountTag)
        guard !perMember.isEmpty else { return nil }

        var kinds: [String: String] = [:]
        for member in perMember.keys {
            if BreakdownMemberRoles.isReconciling(member) {
                kinds[member] = "reconciling"
            } else if Xbrl.segmentSubtotalMemberNames.contains(member) {
                kinds[member] = "subtotal"
            } else {
                kinds[member] = "segment"
            }
        }

        let subtotalCandidates = perMember.keys.filter { kinds[$0] == "subtotal" }
        let segmentSum = perMember.keys.filter { kinds[$0] == "segment" }
            .reduce(0.0) { $0 + perMember[$1]!.value }
        let reconcilingSum = perMember.keys.filter { kinds[$0] == "reconciling" }
            .reduce(0.0) { $0 + perMember[$1]!.value }
        // 本社勘定等の reconciling を除くと、報告セグメント小計との距離が 5% を超えて
        // 誤って needs_review になる（8316 S100LU5N）。分母照合は内部合計で見る。
        let internalSum = segmentSum + reconcilingSum
        let denominator: Double
        var denominatorWarning: String?
        if let closestToInternalSum = subtotalCandidates.min(by: {
            abs(perMember[$0]!.value - internalSum) < abs(perMember[$1]!.value - internalSum)
        }) {
            denominator = perMember[closestToInternalSum]!.value
            // 小計候補が1件しかない場合（例: 全社合計タグが名称未収載で
            // 部分合計しか無い）、距離チェックそのものがスキップされ needsReview が立たない穴が
            // あった。内部合計と大きく乖離する小計を採用したときは要確認とする。
            if abs(denominator) > 0, abs(denominator - internalSum) / abs(denominator) > 0.05 {
                denominatorWarning = "\(warningPrefix)_denominator_far_from_segment_sum"
            }
        } else {
            denominator = internalSum != 0 ? internalSum : segmentSum
            denominatorWarning = "\(warningPrefix)_denominator_derived_from_segment_sum"
        }
        guard denominator != 0 else { return nil }

        let profitTag = profitTagOverride ?? segmentProfitTag(
            facts: facts, tables: tables, rowLabelsByTag: rowLabelsByTag, amountTag: amountTag,
            fallbackTags: profitTags)
        var profitByMember = profitTag.map { resolvePerMember(facts: facts, tag: $0) } ?? [:]
        if let profitTag {
            profitByMember = withEntityTotal(profitByMember, facts: facts, tag: profitTag)
        }

        let rows = perMember.keys.sorted().map { member -> BreakdownRow in
            let fact = perMember[member]!
            return BreakdownRow(
                labelRaw: member,
                label: labelsByTag[member],
                amount: fact.value,
                share: fact.value / denominator,
                profit: profitByMember[member]?.value,
                rowKind: kinds[member]!,
                decimals: parseXBRLDecimals(fact.decimals)
            )
        }

        var warnings: [String] = []
        if let denominatorWarning { warnings.append(denominatorWarning) }

        return BreakdownSnapshot(
            axis: breakdownAxisProductService,
            denominator: denominator,
            denominatorTag: amountTag,
            rows: rows,
            sourceKind: "xbrl_facts",
            needsReview: denominatorWarning != nil,
            warnings: warnings
        )
    }

    // MARK: - セグメント利益の行選択

    /// セグメント利益に使うタグ。会社自身が「セグメント利益」と定義した測度を優先する。
    ///
    /// タグ名の優先リスト（`fallbackTags`）だけで選ぶと、会社がセグメント利益に使った測度と
    /// 食い違う。経常利益基準の日本基準金融・電力（`OrdinaryIncome` はリスト外で profit が全行 null）、
    /// 税引前利益と親会社所有者帰属利益を両方載せる IFRS 保険（リスト上位の税引前を拾う）、
    /// 実質業務純益と与信費用控除後業務純益を両方載せる銀行（リストの実質業務純益を拾う）がその例。
    /// 会社の定義は注記の表そのものにあるので、次の順に読む（タグ名・業種では分岐しない）。
    /// 1. セグメント表で行名が「セグメント利益／損益／損失」の行のタグ（`rowLabelsByTag`、
    ///    inline XBRL の当期セグメント member fact の行名）。その行名が見出しで、下に
    ///    営業利益・持分法投資損益等の内訳と「計」があるときは見出しの「計」行のタグ
    ///    （計の報告セグメント計が差異調整表の起点と食い違うときは採用しない）。
    /// 2. 差異調整表の利益の部の「報告セグメント計」と `ReportableSegmentsMember` 値が一致するタグ
    ///    （表の行名が測度名だけで、どれをセグメント利益とするかが本文にある会社。差異調整の起点は
    ///    会社のセグメント利益）。
    /// 3. どちらでも決まらなければ従来どおり `fallbackTags` の先頭一致。
    ///
    /// 当期のセグメント member 値がすべて 0 のタグは候補にしない。表の「－」セルは `xsi:nil` で
    /// 0 として読まれるため、測度が別タグの会社で税引前利益タグ（全セグメント nil）を拾い、
    /// profit を 0 で公開してしまう（9201 日本航空 S100YFIO: セグメント利益は財務・法人所得税前利益）。
    static func segmentProfitTag(
        facts: [BreakdownFact], tables: [BreakdownTable], rowLabelsByTag: [String: Set<String>],
        amountTag: String, fallbackTags: [String]
    ) -> String? {
        let allMembersZero: (String) -> Bool = { tag in
            let perMember = resolvePerMember(facts: facts, tag: tag)
            return !perMember.isEmpty && perMember.values.allSatisfy { $0.value == 0 }
        }
        let fallback = fallbackTags.first(where: { tag in
            facts.contains(where: { $0.tag == tag }) && !allMembersZero(tag)
        })
        let candidateTags = Set(facts.map(\.tag)).subtracting([amountTag]).filter { tag in
            !resolvePerMember(facts: facts, tag: tag).isEmpty && !allMembersZero(tag)
        }
        let reconciliationStarts = profitReconciliationStarts(in: tables)

        // 1a. セグメント利益が見出しで、その下の「計」が会社の測度
        if let tag = headingTotalSegmentProfitTag(
            facts: facts, tables: tables, candidateTags: candidateTags,
            reconciliationStarts: reconciliationStarts, fallbackTags: fallbackTags)
        {
            return tag
        }

        // 1b. 行名がセグメント利益の行（数値の載った測度行。見出しではない）
        let labelled = candidateTags.filter { tag in
            (rowLabelsByTag[tag] ?? []).contains(where: isSegmentProfitRowLabel)
        }
        if let tag = labelled.min(by: { preferred($0, over: $1, in: fallbackTags) }) {
            return tag
        }

        // 2. 差異調整表の利益の部の起点（報告セグメント計）
        if let tag = tagMatchingShown(
            reconciliationStarts, in: candidateTags, facts: facts, fallbackTags: fallbackTags)
        {
            return tag
        }
        return fallback
    }

    /// 銀行（粗利益）・保険（保険収益）基準の分母タグ。利益タグはその業種の専用タグで、
    /// `profitTagOverride` は効かない。
    static func isFinancialBasisDenominatorTag(_ tag: String) -> Bool {
        Xbrl.segmentBankGrossProfitTags.contains(tag) || Xbrl.segmentInsuranceRevenueTags.contains(tag)
    }

    /// 当期のセグメント member 値（member → 値）。`SegmentProfitJevPicker` の候補作り用。
    static func currentSegmentMemberValues(facts: [BreakdownFact], tag: String) -> [String: Double] {
        resolvePerMember(facts: facts, tag: tag).mapValues(\.value)
    }

    /// 当期のセグメント dimension 無しの全社値（連結列）。
    static func currentEntityTotalValue(facts: [BreakdownFact], tag: String) -> Double? {
        resolveEntityTotal(facts: facts, tag: tag)?.value
    }

    /// 同順位の候補は `fallbackTags` の順、次にタグ名で決める（決定的）。
    private static func preferred(_ lhs: String, over rhs: String, in order: [String]) -> Bool {
        let l = order.firstIndex(of: lhs) ?? order.count
        let r = order.firstIndex(of: rhs) ?? order.count
        return l != r ? l < r : lhs < rhs
    }

    /// 差異調整表の利益の部にある「報告セグメント計」（会社のセグメント利益の起点）。
    private static func profitReconciliationStarts(in tables: [BreakdownTable]) -> [Double] {
        var starts: [Double] = []
        for grid in tables.map({ BreakdownExtractor.markdownToGrid($0.markdown) }) {
            var inProfitSection = false
            for row in grid {
                let (label, numbers) = splitRow(row)
                if numbers.isEmpty {
                    if !label.isEmpty { inProfitSection = isProfitSectionHeader(label) }
                    continue
                }
                if inProfitSection, compact(label).hasPrefix("報告セグメント計") {
                    starts.append(contentsOf: numbers)
                }
            }
        }
        return starts
    }

    /// セグメント利益の行名が数値の無い見出しで、直下の内訳のあと「計」があるときの「計」行タグ。
    /// 差異調整の報告セグメント計があるときは、計行の報告セグメント計と一致するタグだけ採用する。
    private static func headingTotalSegmentProfitTag(
        facts: [BreakdownFact], tables: [BreakdownTable], candidateTags: Set<String>,
        reconciliationStarts: [Double], fallbackTags: [String]
    ) -> String? {
        var totals: [Double] = []
        for grid in tables.map({ BreakdownExtractor.markdownToGrid($0.markdown) }) {
            var underHeading = false
            for row in grid {
                let (label, numbers) = splitRow(row)
                if isSegmentProfitRowLabel(label) && numbers.isEmpty {
                    underHeading = true
                    continue
                }
                guard underHeading else { continue }
                if isHeadingTotalRowLabel(label), !numbers.isEmpty {
                    totals.append(contentsOf: numbers)
                    underHeading = false
                    continue
                }
                if isHeadingComponentSectionBreak(label) {
                    underHeading = false
                }
            }
        }
        guard !totals.isEmpty else { return nil }
        var matching = tagsMatchingShown(totals, in: candidateTags, facts: facts)
        if !reconciliationStarts.isEmpty {
            let confirmed = Set(
                tagsMatchingShown(reconciliationStarts, in: Set(matching), facts: facts))
            matching = matching.filter { confirmed.contains($0) }
        }
        return matching.min(by: { preferred($0, over: $1, in: fallbackTags) })
    }

    /// 「計」「合計」（注記マーカーだけが付いたもの含む）。報告セグメント計や事業セグメント合計は含めない。
    static func isHeadingTotalRowLabel(_ label: String) -> Bool {
        var c = compact(label)
        if let range = c.range(of: "（注") ?? c.range(of: "(注") {
            c = String(c[..<range.lowerBound])
        }
        return c == "計" || c == "合計"
    }

    /// 見出しの内訳ブロックを閉じる行（資産・減価償却など次の指標）。
    private static func isHeadingComponentSectionBreak(_ label: String) -> Bool {
        let c = compact(label)
        return c.hasPrefix("セグメント資産") || c.hasPrefix("その他の項目") || c.hasPrefix("減価償却")
            || c.hasPrefix("売上") || c.hasPrefix("営業収益") || c.hasPrefix("資本的支出")
            || c.hasPrefix("有形固定資産") || c.hasPrefix("のれん")
    }

    /// 表示単位（百万円・千円・円・億円）に丸めて `shown` と照合するタグ。
    private static func tagsMatchingShown(
        _ shown: [Double], in candidateTags: Set<String>, facts: [BreakdownFact]
    ) -> [String] {
        guard !shown.isEmpty else { return [] }
        let rounded = Set(shown.map { $0.rounded() })
        return candidateTags.filter { tag in
            guard let value = resolvePerMember(facts: facts, tag: tag)["ReportableSegmentsMember"]?.value,
                  value != 0
            else { return false }
            return [1e6, 1e3, 1.0, 1e8].contains { rounded.contains((value / $0).rounded()) }
        }
    }

    private static func tagMatchingShown(
        _ shown: [Double], in candidateTags: Set<String>, facts: [BreakdownFact], fallbackTags: [String]
    ) -> String? {
        tagsMatchingShown(shown, in: candidateTags, facts: facts)
            .min(by: { preferred($0, over: $1, in: fallbackTags) })
    }

    /// 行の先頭の非数値セル（行名。2列に割れた行名は連結）と数値セルに分ける。
    private static func splitRow(_ row: [String]) -> (label: String, numbers: [Double]) {
        var labelParts: [String] = []
        var numbers: [Double] = []
        for cell in row {
            if let value = XBRLUtils.parseHtmlNumber(cell.replacingOccurrences(of: " ", with: "")) {
                numbers.append(value)
            } else if numbers.isEmpty {
                labelParts.append(cell)
            }
        }
        return (labelParts.joined(), numbers)
    }

    private static func compact(_ text: String) -> String {
        text.filter { !$0.isWhitespace && $0 != "\u{3000}" }
    }

    /// 「セグメント利益」「セグメント利益（事業利益）又は損失（△）」「セグメント損益」等。
    /// 括弧で測度名を足した行も接頭辞がセグメント利益／損益／損失なら測度の行。
    /// 「セグメント利益の調整額」のような調整行は測度の行ではない。
    static func isSegmentProfitRowLabel(_ label: String) -> Bool {
        let c = compact(label)
        guard c.hasPrefix("セグメント利益") || c.hasPrefix("セグメント損益")
            || c.hasPrefix("セグメント損失")
        else { return false }
        return !c.contains("調整")
    }

    /// 差異調整表の部見出し（「利益」「セグメント利益」「損益」等）。売上・資産・負債の部は除く。
    private static func isProfitSectionHeader(_ label: String) -> Bool {
        let c = compact(label)
        guard c.contains("利益") || c.contains("損益") else { return false }
        return !(c.contains("売上") || c.contains("収益") || c.contains("資産") || c.contains("負債"))
    }

    /// 従業員数のセグメント別内訳（内訳取り込み employees 軸）。`normalizeCountBasis` 参照。
    /// `memberParents` は presentation の報告セグメント直親（`operatingSegmentMemberParents`）。
    /// 「うち」の子を `subtotal` に落とすために使う。空なら従来どおり花王型の親落としだけ。
    /// うち落としとタグ付き合計列の subtotal 化は employees 限定（RD / goodwill / セグメント指標には付けない）。
    static func normalizeEmployees(
        facts: [BreakdownFact], total: Double?, axis: String, labelsByTag: [String: String] = [:],
        memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeCountBasis(
            facts: facts, amountTags: Xbrl.employeeTags, total: total, axis: axis,
            warningPrefix: "employees", labelsByTag: labelsByTag, memberParents: memberParents,
            applyOfWhichNestedChildDemotion: true, applyTaggedTotalEqualToDenominator: true)
    }

    /// 従業員数・研究開発費など「セグメント dimension 付き fact ＋ 別途取得済みの全社合計値」から
    /// 内訳スナップショットを組み立てる共通処理（内訳取り込み employees / research_and_development 軸）。
    ///
    /// 当初 `normalizeInternalSubtotalBasis`（銀行・保険の売上/粗利益向け）をそのまま転用したが、
    /// 実データ検証（S100TSIJ・S100VXJA、2026-08-01）で誤りが発覚したため専用実装にした。
    /// `Xbrl.segmentSubtotalMemberNames` には `CorporateSharedMember`（全社共通）が含まれるが、
    /// これは売上文脈では「全社合計」を表す会社があるための登録であり、従業員数・研究開発費文脈では
    /// 「本社機能等の少額バケツ」でしかない。これを分母に採用すると常にシェアが100%を超える
    /// （実データ: S100TSIJ 従業員数で分母3,645人に対し1セグメントだけで39,450人＝1082%）。
    /// 全社合計は呼び出し側（`BreakdownIngest.swift` が `company_financials` から取得。財務取り込み と
    /// 同じ値を再利用し自前で XBRL から再抽出しない）が渡す前提とし、小計 member 名の
    /// マッチングには依存しない。
    ///
    /// `CorporateSharedMember`/`UnallocatedAmountsAndEliminationMember` は代替総合計ではなく
    /// 「本社機能等の少額バケツ」または消去行であり、売上文脈の subtotal とは別物。これを
    /// 「subtotal」（合計チェック対象外）に分類すると sum(segment) が常に total を下回り、
    /// 5%乖離チェックが恒常的に誤検知して needs_review=true が固定化する（監査指摘、2026-08-01、
    /// 実データ: S100TSIJ 従業員は segment + `CorporateSharedMember` が総数と一致）。
    /// count-basis 文脈では「reconciling」（合計チェックには算入するが代替分母としては採用しない）。
    /// `UnallocatedAmountsAndEliminationMember` は加算（味の素 R&D の未配賦）と減算
    /// （NTT R&D のセグメント間取引消去）の両方があり、符号は分母との一致で決める。
    private static let countBasisAdditiveBucketMemberNames: Set<String> = [
        "CorporateSharedMember",
        "UnallocatedAmountsAndEliminationMember",
    ]

    private static let countBasisEliminationMemberName = "UnallocatedAmountsAndEliminationMember"
    /// セグメント間消去・調整の符号は EntityTotal（連結 BS 等）との一致で決める。
    private static let countBasisEliminationMemberNames: [String] = [
        "UnallocatedAmountsAndEliminationMember",
        "ReconcilingItemsMember",
    ]
    private static let countBasisReportableSegmentsMemberName = "ReportableSegmentsMember"
    /// 人数は整数。タグ付き「合計」列と分母の一致判定に 5% は使わない。
    private static let countBasisPeopleEqualityEpsilon = 0.5

    private static func normalizeCountBasis(
        facts: [BreakdownFact], amountTags: [String], total: Double?, axis: String, warningPrefix: String,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:],
        applyOfWhichNestedChildDemotion: Bool = false,
        applyTaggedTotalEqualToDenominator: Bool = false
    ) -> BreakdownSnapshot? {
        guard let amountTag = amountTags.first(where: { tag in
            facts.contains(where: { $0.tag == tag })
        }) else { return nil }

        let perMember = resolvePerMember(facts: facts, tag: amountTag)
        guard !perMember.isEmpty else { return nil }

        return buildCountBasisSnapshot(
            perMember: perMember, amountTag: amountTag, total: total, axis: axis,
            warningPrefix: warningPrefix, labelsByTag: labelsByTag, memberParents: memberParents,
            applyOfWhichNestedChildDemotion: applyOfWhichNestedChildDemotion,
            applyTaggedTotalEqualToDenominator: applyTaggedTotalEqualToDenominator)
    }

    /// のれんのセグメント別内訳（内訳取り込み goodwill 軸、2026-08-12追加）。
    /// `normalizeCountBasis` と異なり、候補タグ（`Xbrl.goodwillSegmentClosingTags`）は「最初に現れたタグ」
    /// ではなく「セグメント dimension 付き fact を実際に持つ最初のタグ」を選ぶ。実データ検証
    /// （三井住友・三菱UFJ）: 全社合計は無dimensionの`Goodwill`タグにしか無く、セグメント別内訳は
    /// 別タグ`GoodwillBeforeOffsetting`にしかない（同一タグの中に両方が同居するオークマ型とは限らない）。
    /// `normalizeCountBasis`のタグ選択（"最初に現れる"）だと`Goodwill`が先に見つかった時点で確定し、
    /// dimension付きfactを1件も持たないまま`perMember`が空になり誤ってnilを返してしまう。
    /// Instant を優先し、無ければ Duration（会社拡張の未償却残高）。分母は開示合計であり
    /// セグメントの和では埋めない。
    static func normalizeGoodwill(
        facts: [BreakdownFact], total: Double?, totalTag: String? = nil, axis: String,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:],
        period: BreakdownFactPeriod = .current,
        unallocatedToReportableSegments: Bool = false
    ) -> BreakdownSnapshot? {
        var amountTag: String?
        var perMember: [String: BreakdownFact] = [:]
        var requireInstant: Bool?
        for tag in Xbrl.goodwillSegmentClosingTags {
            let instant = resolvePerMember(
                facts: facts, tag: tag, period: period, requireInstant: true)
            if !instant.isEmpty {
                amountTag = tag
                perMember = instant
                requireInstant = true
                break
            }
            let duration = resolvePerMember(
                facts: facts, tag: tag, period: period, requireInstant: false)
            if !duration.isEmpty {
                amountTag = tag
                perMember = duration
                requireInstant = false
                break
            }
        }
        guard let amountTag, !perMember.isEmpty else { return nil }
        // EntityTotal は分母だけに使う（会社合計の種類別は本軸の行にしない）。
        let entity = resolveEntityTotal(
            facts: facts, tag: amountTag, period: period, requireInstant: requireInstant)
        let taggedTotal = perMember[countBasisReportableSegmentsMemberName]?.value
        let resolvedTotal = total ?? entity?.value ?? taggedTotal
        let resolvedTag = totalTag ?? entity?.tag ?? amountTag

        return buildCountBasisSnapshot(
            perMember: perMember, amountTag: resolvedTag, total: resolvedTotal, axis: axis,
            warningPrefix: "goodwill", labelsByTag: labelsByTag, memberParents: memberParents,
            warnOnDerivedTotal: false, useEntityTotalAsDenominator: resolvedTotal != nil,
            allowDerivedSumAsDenominator: false,
            unallocatedToReportableSegments: unallocatedToReportableSegments)
    }

    /// 「報告セグメントごとの情報」に載る数値指標を、指標ごとの breakdown 軸へ正規化する。
    ///
    /// 分母は通常 segment + reconciling。`segment_assets` は連結資産の内訳軸として、連結の無
    /// dimension EntityTotal（連結財務諸表の資産合計）があるとき分母をそれに固定する。
    /// 銀行の固定資産など連結 EntityTotal が無いときだけ segment+reconciling。
    /// capex の flow / Overview は連結 EntityTotal を分母にし、無いときは加算合計を分母にしない。
    /// 非分類は `reconciling`（差額表 HTML / XBRL 調整 member）。表小計・EntityTotal 行は表示用。
    /// `denominatorTag` には実際に採用した指標タグ名を残す。
    private static func normalizeSegmentMetric(
        facts: [BreakdownFact], amountTags: [String], axis: String, warningPrefix: String,
        labelsByTag: [String: String], memberParents: [String: String] = [:],
        allowNonConsolidatedEntityTotal: Bool = true,
        useConsolidatedEntityTotalAsDenominatorWhenPresent: Bool = false,
        allowDerivedSumAsDenominator: Bool = true,
        fallbackDenominatorToReportableSegmentsMember: Bool = false
    ) -> BreakdownSnapshot? {
        guard let amountTag = amountTags.first(where: { tag in
            !resolvePerMember(facts: facts, tag: tag).isEmpty
        }) else { return nil }
        let members = resolvePerMember(facts: facts, tag: amountTag)
        let perMember = withEntityTotal(
            members, facts: facts, tag: amountTag,
            allowNonConsolidatedEntityTotal: allowNonConsolidatedEntityTotal)
        guard !perMember.isEmpty else { return nil }
        let entity = resolveEntityTotal(
            facts: facts, tag: amountTag,
            allowNonConsolidatedEntityTotal: allowNonConsolidatedEntityTotal)?.value
        let taggedTotal = members[countBasisReportableSegmentsMemberName]?.value
        let total: Double?
        if let entity, entity > 0 {
            total = entity
        } else if fallbackDenominatorToReportableSegmentsMember, let taggedTotal, taggedTotal > 0 {
            total = taggedTotal
        } else {
            total = entity
        }
        let useEntityDenom = useConsolidatedEntityTotalAsDenominatorWhenPresent && total != nil
        return buildCountBasisSnapshot(
            perMember: perMember, amountTag: amountTag, total: total, axis: axis,
            warningPrefix: warningPrefix, labelsByTag: labelsByTag, memberParents: memberParents,
            warnOnDerivedTotal: false, useEntityTotalAsDenominator: useEntityDenom,
            allowDerivedSumAsDenominator: allowDerivedSumAsDenominator)
    }

    /// 外部顧客売上（SalesToExternalCustomers* 等）。セグメント間含む計は使わない。
    static func normalizeTrueExternalSales(
        facts: [BreakdownFact], labelsByTag: [String: String] = [:],
        memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeSegmentMetric(
            facts: facts, amountTags: Xbrl.segmentTrueExternalRevenueTags,
            axis: breakdownAxisSegment, warningPrefix: "external_sales",
            labelsByTag: labelsByTag, memberParents: memberParents,
            allowNonConsolidatedEntityTotal: false,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false)
    }

    /// セグメント member に付いた売上の計（その他の収益を含む）。採否は `SegmentExternalSales.resolve`。
    static func normalizeSegmentSalesTotal(
        facts: [BreakdownFact], tag: String, labelsByTag: [String: String] = [:],
        memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeSegmentMetric(
            facts: facts, amountTags: [tag],
            axis: breakdownAxisSegment, warningPrefix: "external_sales",
            labelsByTag: labelsByTag, memberParents: memberParents,
            allowNonConsolidatedEntityTotal: false,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false)
    }

    /// セグメント資産。
    static func normalizeSegmentAssets(
        facts: [BreakdownFact], axis: String = breakdownAxisSegmentAssets,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        guard let snapshot = normalizeSegmentMetric(
            facts: facts, amountTags: SegmentMetricDiscovery.segmentAssetTags(in: facts), axis: axis,
            warningPrefix: "segment_assets", labelsByTag: labelsByTag, memberParents: memberParents,
            allowNonConsolidatedEntityTotal: false,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true)
        else { return nil }
        return finalizeSegmentAssetsSnapshot(snapshot)
    }

    /// のれんの償却額。
    static func normalizeGoodwillAmortization(
        facts: [BreakdownFact], axis: String = breakdownAxisGoodwillAmortization,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeSegmentMetric(
            facts: facts, amountTags: Xbrl.segmentGoodwillAmortizationTags, axis: axis,
            warningPrefix: "goodwill_amortization", labelsByTag: labelsByTag,
            memberParents: memberParents,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false,
            fallbackDenominatorToReportableSegmentsMember: true)
    }

    /// のれん専用の減損損失。`ImpairmentLossEL`（固定資産全体）は候補に入れない。
    static func normalizeGoodwillImpairment(
        facts: [BreakdownFact], axis: String = breakdownAxisGoodwill,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        var tags = Xbrl.segmentGoodwillImpairmentTags
        for tag in Set(facts.map(\.tag)).sorted() where Xbrl.isGoodwillImpairmentTag(tag) {
            if !tags.contains(tag) { tags.append(tag) }
        }
        return normalizeSegmentMetric(
            facts: facts, amountTags: tags, axis: axis,
            warningPrefix: "goodwill_impairment", labelsByTag: labelsByTag,
            memberParents: memberParents,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false,
            fallbackDenominatorToReportableSegmentsMember: true)
    }

    /// 持分法会計処理される投資。
    static func normalizeEquityMethodInvestments(
        facts: [BreakdownFact], axis: String = breakdownAxisEquityMethodInvestments,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeSegmentMetric(
            facts: facts, amountTags: Xbrl.segmentEquityMethodInvestmentTags, axis: axis,
            warningPrefix: "equity_method_investments", labelsByTag: labelsByTag,
            memberParents: memberParents)
    }

    /// 資本的支出。capex `flow` 用。分母は連結の無 dimension EntityTotal（総額タグ）。
    /// 加算した segment+reconciling は分母にしない。
    static func normalizeCapitalExpenditures(
        facts: [BreakdownFact], axis: String = breakdownAxisCapitalExpenditures,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeSegmentMetric(
            facts: facts,
            amountTags: SegmentMetricDiscovery.capitalExpenditureTags(in: facts),
            axis: axis,
            warningPrefix: "capital_expenditures", labelsByTag: labelsByTag,
            memberParents: memberParents,
            allowNonConsolidatedEntityTotal: false,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false)
    }

    /// notes「設備投資等の概要」のCapex。報告セグメント表の資本的支出とは別軸。
    /// 分母は連結の無 dimension 総額タグ（EntityTotal）。加算合計は分母にしない。
    static func normalizeCapitalExpendituresOverview(
        facts: [BreakdownFact], axis: String = breakdownAxisCapitalExpendituresOverview,
        total: Double? = nil, totalTag: String? = nil, labelsByTag: [String: String] = [:],
        memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        if let snapshot = normalizeSegmentMetric(
            facts: facts, amountTags: Xbrl.capexOverviewTags, axis: axis,
            warningPrefix: "capital_expenditures_overview", labelsByTag: labelsByTag,
            memberParents: memberParents,
            allowNonConsolidatedEntityTotal: false,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false)
        {
            return snapshot
        }
        guard let total, total > 0 else { return nil }
        return BreakdownSnapshot(
            axis: axis, denominator: total, denominatorTag: totalTag ?? "company_financials",
            rows: [], sourceKind: "xbrl_facts", needsReview: false, warnings: [])
    }

    /// notes「設備投資等の概要」HTML表をbreakdown契約へ写す。
    /// 前年度比は移さず、設備内容・目的だけを description として保持する。
    static func normalizeCapitalExpendituresOverview(
        segments: [CapexSegmentPayload],
        axis: String = breakdownAxisCapitalExpendituresOverview
    ) -> BreakdownSnapshot? {
        guard !segments.isEmpty else { return nil }
        // segmentName=nil の単一総額fallbackは XBRL Overview タグ由来（HTML表ではない）。
        if segments.allSatisfy({ $0.segmentName == nil }) {
            guard let total = segments.compactMap(\.investmentAmount).first, total > 0 else {
                return nil
            }
            return BreakdownSnapshot(
                axis: axis, denominator: total,
                denominatorTag: "CapitalExpendituresOverviewOfCapitalExpendituresEtc",
                rows: [], sourceKind: "xbrl_facts", needsReview: false, warnings: [])
        }

        let rows = segments.compactMap { segment -> BreakdownRow? in
            guard let name = segment.segmentName, let amount = segment.investmentAmount else {
                return nil
            }
            let normalized = name.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
            let rowKind: String
            if segment.isTotal {
                rowKind = "subtotal"
            } else if normalized.contains("調整") || normalized == "全社"
                || normalized == "全社(共通)" || normalized == "全社（共通）"
            {
                rowKind = "reconciling"
            } else {
                rowKind = "segment"
            }
            return BreakdownRow(
                labelRaw: name, label: name, amount: amount, share: nil, profit: nil,
                rowKind: rowKind, description: segment.description)
        }
        guard !rows.isEmpty else { return nil }
        // 分母は HTML の総額セル（合計 / isTotal）。加算した segment+reconciling は分母にしない。
        // 複数小計があるときは加算合計に最も近いものを総額とみなし、5%超ずれなら needs_review。
        let reconciledSum = rows
            .filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
            .map(\.amount).reduce(0, +)
        var warnings: [String] = []
        let subtotals = rows.filter { $0.rowKind == "subtotal" }.map(\.amount)
        let denominator: Double
        if reconciledSum > 0,
            let nearest = subtotals.min(by: { abs($0 - reconciledSum) < abs($1 - reconciledSum) }),
            nearest > 0
        {
            denominator = nearest
            let scale = max(1.0, abs(nearest), abs(reconciledSum))
            if abs(nearest - reconciledSum) / scale > 0.05 {
                warnings.append("capital_expenditures_overview_subtotal_differs_from_segment_sum")
            }
        } else if let total = rows.last(where: { $0.rowKind == "subtotal" })?.amount, total > 0 {
            denominator = total
        } else {
            // 総額行が無い。行は残し、分母は後段（総額タグ / Jev）に任せる。
            return BreakdownSnapshot(
                axis: axis, denominator: 0,
                denominatorTag: "CapitalExpendituresOverviewOfCapitalExpendituresEtc",
                rows: rows, sourceKind: "html_table",
                needsReview: false, warnings: [])
        }
        var resolvedRows = rows
        for index in resolvedRows.indices {
            resolvedRows[index].share = resolvedRows[index].amount / denominator
        }
        return BreakdownSnapshot(
            axis: axis, denominator: denominator,
            denominatorTag: "CapitalExpendituresOverviewOfCapitalExpendituresEtc",
            rows: resolvedRows, sourceKind: "html_table",
            needsReview: !warnings.isEmpty, warnings: warnings)
    }

    /// 非流動性資産への追加額。capex `flow` 用。分母は連結の無 dimension EntityTotal。
    static func normalizeNoncurrentAssetAdditions(
        facts: [BreakdownFact], axis: String = breakdownAxisNoncurrentAssetAdditions,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) -> BreakdownSnapshot? {
        normalizeSegmentMetric(
            facts: facts, amountTags: Xbrl.segmentNoncurrentAssetAdditionTags, axis: axis,
            warningPrefix: "noncurrent_asset_additions", labelsByTag: labelsByTag,
            memberParents: memberParents,
            allowNonConsolidatedEntityTotal: false,
            useConsolidatedEntityTotalAsDenominatorWhenPresent: true,
            allowDerivedSumAsDenominator: false)
    }

    /// `normalizeCountBasis`/`normalizeGoodwill` 共通の後処理（member 分類・分母解決・行組み立て）。
    /// `amountTag`（`denominatorTag`として使う）は呼び出し側がタグ選択方式ごとに解決済みの値を渡す
    /// （`normalizeGoodwill` は全社合計の実タグ名=`totalTag` を優先し、無ければセグメント側タグに
    /// フォールバックする——セグメント別内訳タグと全社合計タグが別物のケースがあるため）。
    private static func buildCountBasisSnapshot(
        perMember: [String: BreakdownFact], amountTag: String, total: Double?, axis: String,
        warningPrefix: String, labelsByTag: [String: String], memberParents: [String: String] = [:],
        warnOnDerivedTotal: Bool = true,
        useEntityTotalAsDenominator: Bool = true,
        allowDerivedSumAsDenominator: Bool = true,
        applyOfWhichNestedChildDemotion: Bool = false,
        applyTaggedTotalEqualToDenominator: Bool = false,
        unallocatedToReportableSegments: Bool = false
    ) -> BreakdownSnapshot? {
        var kinds: [String: String] = [:]
        for member in perMember.keys {
            if BreakdownMemberRoles.isReconciling(member)
                || countBasisAdditiveBucketMemberNames.contains(member)
            {
                kinds[member] = "reconciling"
            } else if Xbrl.segmentSubtotalMemberNames.contains(member)
                || isNestedSubtotalMember(member, label: labelsByTag[member])
            {
                kinds[member] = "subtotal"
            } else {
                kinds[member] = "segment"
            }
        }
        promoteSoleReportableSegmentsMember(kinds: &kinds)
        reclassifyUnallocatedReportableSegments(
            kinds: &kinds, unallocated: unallocatedToReportableSegments)
        var amounts: [String: Double] = [:]
        for (member, fact) in perMember {
            amounts[member] = fact.value
        }
        demoteRedundantParentSegments(
            kinds: &kinds, amounts: amounts, total: total, labelsByTag: labelsByTag,
            memberParents: memberParents)
        dropDuplicatedReconcilingMember(kinds: &kinds, amounts: &amounts, total: total)
        var ofWhichMembers: Set<String> = []
        if applyOfWhichNestedChildDemotion {
            ofWhichMembers = demotePartialNestedChildren(
                kinds: &kinds, amounts: amounts, total: total, memberParents: memberParents)
        }
        applyEliminationSign(amounts: &amounts, kinds: kinds, total: total)
        if applyTaggedTotalEqualToDenominator {
            demoteTaggedTotalEqualToDenominator(kinds: &kinds, amounts: amounts, total: total)
        }

        // 合計チェック・フォールバック分母は segment に加え reconciling（本社機能等の少額バケツ）も
        // 算入する。subtotal（代替総合計 member）だけは二重計上を避けるため除外する。
        let reconciledKinds: Set<String> = ["segment", "reconciling"]

        var warnings: [String] = []
        let denominator: Double
        if useEntityTotalAsDenominator, let total, total > 0 {
            denominator = total
            let segmentSum = amounts.keys.filter { reconciledKinds.contains(kinds[$0]!) }
                .reduce(0.0) { $0 + amounts[$1]! }
            if segmentSum > 0, abs(segmentSum - total) / total > 0.05 {
                let taggedTotalCoversDenominator =
                    applyTaggedTotalEqualToDenominator
                    && hasTaggedTotalEqualToDenominator(kinds: kinds, amounts: amounts, total: total)
                    && segmentSum < total
                if !taggedTotalCoversDenominator {
                    warnings.append("\(warningPrefix)_segment_sum_far_from_total")
                }
            }
        } else if allowDerivedSumAsDenominator {
            let value = amounts.keys.filter { reconciledKinds.contains(kinds[$0]!) }
                .reduce(0.0) { $0 + amounts[$1]! }
            denominator = value
            if warnOnDerivedTotal {
                warnings.append("\(warningPrefix)_denominator_derived_from_segment_sum")
            }
            if let entityTotal = amounts[Xbrl.entityTotalMemberName], denominator > 0 {
                let scale = max(1.0, abs(entityTotal), abs(denominator))
                if abs(entityTotal - denominator) / scale > 0.05 {
                    warnings.append("\(warningPrefix)_entity_total_differs_from_table_total")
                }
            }
        } else {
            denominator = 0
        }
        if allowDerivedSumAsDenominator {
            guard denominator > 0 else { return nil }
        } else if amounts.isEmpty {
            return nil
        }

        let rows = amounts.keys.sorted().map { member -> BreakdownRow in
            let amount = amounts[member]!
            var categoryGroup: String? = nil
            var category: String? = nil
            if ofWhichMembers.contains(member),
                member != countBasisReportableSegmentsMemberName,
                let parent = memberParents[member],
                parent != countBasisReportableSegmentsMemberName
            {
                categoryGroup = labelsByTag[parent] ?? parent
                category = labelsByTag[member] ?? member
            }
            return BreakdownRow(
                labelRaw: member, label: labelsByTag[member], amount: amount,
                share: denominator > 0 ? amount / denominator : nil, profit: nil,
                rowKind: kinds[member]!,
                categoryGroup: categoryGroup, category: category,
                decimals: parseXBRLDecimals(perMember[member]?.decimals))
        }

        return BreakdownSnapshot(
            axis: axis, denominator: denominator, denominatorTag: amountTag, rows: rows,
            sourceKind: "xbrl_facts", needsReview: !warnings.isEmpty, warnings: warnings)
    }

    /// 報告セグメント fact が `ReportableSegmentsMember` 親だけ（子 member の人数・費用が無く、
    /// 残る segment はその他事業のみ）のとき、親を segment 行に昇格する。
    /// 実データ: エーザイ S100YB05 従業員は医薬品事業 9,832 人が親 member に載り、
    /// `OperatingSegmentsNotIncluded…` 711 人だけが segment 扱いになって needs_review になっていた。
    private static func promoteSoleReportableSegmentsMember(kinds: inout [String: String]) {
        guard kinds[countBasisReportableSegmentsMemberName] == "subtotal" else { return }
        let segmentMembers = kinds.keys.filter { kinds[$0] == "segment" }
        // 子が0件（報告セグメント計＋全社だけ）でも昇格する。実データ: 1605 S100L16P 従業員は
        // 報告セグメント 2,893 人＋全社 270 人。報告セグメントに配分していないのれんは
        // 後段の `reclassifyUnallocatedReportableSegments` が調整行へ戻す。
        guard segmentMembers.allSatisfy({ Xbrl.segmentOtherBusinessMemberNames.contains($0) }) else {
            return
        }
        kinds[countBasisReportableSegmentsMemberName] = "segment"
    }

    /// 子セグメント値が無く、注記が報告セグメントへ配分していないと書くとき、親を調整行にする。
    private static func reclassifyUnallocatedReportableSegments(
        kinds: inout [String: String], unallocated: Bool
    ) {
        guard unallocated, kinds[countBasisReportableSegmentsMemberName] != nil else { return }
        let childSegments = kinds.keys.filter {
            $0 != countBasisReportableSegmentsMemberName && kinds[$0] == "segment"
        }
        guard childSegments.isEmpty else { return }
        kinds[countBasisReportableSegmentsMemberName] = "reconciling"
    }

    /// 入れ子の「小計」member（ラベルまたは名前）。ReportableSegment とタグされていても小計。
    /// `XxxSegmentsReportableSegmentsMember` は葉のセグメントにも使われる命名
    /// （9537 `LPGSegmentsReportableSegmentsMember`、8798 `ASPSegmentsReportableSegmentsMember`）
    /// なので名前では判定しない。入れ子グループ（8075 金属セグメント）は
    /// `demoteRedundantParentSegments` が合計とずれるときだけ `isNestedGroupMember` で落とす。
    static func isNestedSubtotalMember(_ member: String, label: String?) -> Bool {
        if member.contains("Subtotal") { return true }
        let compact = compactMemberLabel(label)
        return compact == "小計" || compact.hasSuffix("小計")
    }

    /// 提出者の入れ子グループ（8075 S100YEV4 `MetarsSegmentsReportableSegmentMember`「金属セグメント」）。
    /// presentation では葉と兄弟に並ぶので親子では判定できない。名前とラベルの両方が
    /// グループの形のときだけ真。分類ではなく、合計とずれたときの親落としの候補選びにだけ使う。
    static func isNestedGroupMember(_ member: String, label: String?) -> Bool {
        member.contains("SegmentsReportableSegment") && compactMemberLabel(label).hasSuffix("セグメント")
    }

    private static func compactMemberLabel(_ label: String?) -> String {
        (label ?? "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
    }

    /// 親セグメント（他の 2 つ以上の segment の合計に ±0.5% で一致する member）を、子と同居して
    /// 二重計上になるときだけ `subtotal` にする。親候補を金額の大きい順に落として和が連結の ±5% に
    /// 収まるときだけ採用する（偶然の一致で落とさない）。連結売上が無い・既に ±5% 内なら何もしない。
    static func demoteAggregateParentSegments(
        kinds: inout [String: String], amounts: [String: Double], total: Double?
    ) {
        guard let total, total > 0 else { return }
        let included = reconciledAmount(kinds: kinds, amounts: amounts)
        guard included > 0, abs(included - total) / total > 0.05 else { return }
        let segments = amounts.keys.filter { kinds[$0] == "segment" && (amounts[$0] ?? 0) > 0 }.sorted()
        guard segments.count >= 3, segments.count <= 16 else { return }
        let parents = segments.filter { parent in
            let others = segments.filter { $0 != parent }.map { amounts[$0]! }
            return hasSubsetSum(of: others, near: amounts[parent]!, minCount: 2)
        }
        guard !parents.isEmpty else { return }
        // 偶然の部分和一致を避けるため、金額の大きい親候補から 1 つずつ落とし、
        // 連結の ±5% に収まった時点で止める（収まらなければ何も落とさない）。
        var trial = kinds
        for parent in parents.sorted(by: { amounts[$0]! > amounts[$1]! }) {
            trial[parent] = "subtotal"
            let sum = reconciledAmount(kinds: trial, amounts: amounts)
            if sum > 0, abs(sum - total) / total <= 0.05 {
                kinds = trial
                return
            }
        }
    }

    /// `values` のうち `minCount` 個以上の部分集合の和が `target` の ±0.5% に収まるか。
    private static func hasSubsetSum(of values: [Double], near target: Double, minCount: Int) -> Bool {
        let tolerance = target * 0.005
        for mask in 1..<(1 << values.count) where mask.nonzeroBitCount >= minCount {
            var sum = 0.0
            for (i, v) in values.enumerated() where mask & (1 << i) != 0 { sum += v }
            if abs(sum - target) <= tolerance { return true }
        }
        return false
    }

    /// 子セグメントと同居する親小計を subtotal へ落とす。含めると分母から 5% 超ずれ、
    /// その1 member を除外すると ±5% に収まる場合のみ（候補が複数なら触らない）。
    /// 実データ: 花王 S100XT6G 従業員の `GlobalConsumerCareBusinessReportableSegmentMember`
    /// は化粧品・HBC・ハイジーンの親であり、除外すると全社 31,514 人と一致する。
    /// 候補が複数でも、ラベルまたは名前が入れ子小計なものが1つだけならそれを落とす。
    private static func demoteRedundantParentSegments(
        kinds: inout [String: String], amounts: [String: Double], total: Double?,
        labelsByTag: [String: String] = [:], memberParents: [String: String] = [:]
    ) {
        guard let total, total > 0 else { return }
        let included = reconciledAmount(kinds: kinds, amounts: amounts)
        guard included > 0, abs(included - total) / total > 0.05 else { return }

        let candidates = amounts.keys.filter { kinds[$0] == "segment" }.filter { member in
            var trial = kinds
            trial[member] = "subtotal"
            let sum = reconciledAmount(kinds: trial, amounts: amounts)
            return sum > 0 && abs(sum - total) / total <= 0.05
        }
        let parent: String?
        if candidates.count == 1 {
            parent = candidates.first
        } else {
            let labelled = candidates.filter {
                isNestedSubtotalMember($0, label: labelsByTag[$0])
                    || isNestedGroupMember($0, label: labelsByTag[$0])
            }
            if labelled.count == 1 {
                parent = labelled.first
            } else {
                let nestedParents = candidates.filter { member in
                    amounts.keys.contains { child in memberParents[child] == member }
                }
                parent = nestedParents.count == 1 ? nestedParents.first : nil
            }
        }
        guard let parent else { return }
        kinds[parent] = "subtotal"
    }

    /// セグメント表の調整額（`ReconcilingItemsMember`）と、指標ごとの表の「全社・消去」
    /// （`UnallocatedAmountsAndEliminationMember`）が同じ全社分を二重に持つとき、後者を落とす。
    /// 両方を足すと全社合計を 5% 超え、片方を外すと ±5% に収まるときだけ（Solvvy 7320 S100Z3SN の
    /// のれん償却額: 調整額 3,702 と のれん表の全社・消去 3,702、合計 3,702 千円）。
    private static func dropDuplicatedReconcilingMember(
        kinds: inout [String: String], amounts: inout [String: Double], total: Double?
    ) {
        guard let total, total > 0 else { return }
        let adjustment = "ReconcilingItemsMember"
        let duplicate = countBasisEliminationMemberName
        guard kinds[adjustment] == "reconciling", kinds[duplicate] == "reconciling",
              let adjustmentAmount = amounts[adjustment], let duplicateAmount = amounts[duplicate],
              adjustmentAmount != 0,
              abs(adjustmentAmount - duplicateAmount) <= max(1.0, abs(adjustmentAmount) * 0.001)
        else { return }
        let included = reconciledAmount(kinds: kinds, amounts: amounts)
        guard abs(included - total) / total > 0.05 else { return }
        var trial = kinds
        trial[duplicate] = nil
        var trialAmounts = amounts
        trialAmounts[duplicate] = nil
        let sum = reconciledAmount(kinds: trial, amounts: trialAmounts)
        guard abs(sum - total) / total <= 0.05 else { return }
        kinds = trial
        amounts = trialAmounts
    }

    /// 親を分割しきれない presentation 子（有報の「うち」）を `subtotal` へ落とす。
    /// 花王型（子合計≈親 → 親を落とす）の逆。ラッパ（`ReportableSegmentsMember` 等）は
    /// `memberParents` 側で既に除いてある。含めても分母から 5% 超ずれ、まとめて外すと
    /// ±5% に収まるときだけ採用する（数値の偶然一致だけで個別に落とさない）。
    /// 落とした子 member を返す（category_group/category のスタンプ対象）。
    private static func demotePartialNestedChildren(
        kinds: inout [String: String], amounts: [String: Double], total: Double?,
        memberParents: [String: String]
    ) -> Set<String> {
        guard let total, total > 0, !memberParents.isEmpty else { return [] }
        let included = reconciledAmount(kinds: kinds, amounts: amounts)
        guard included > 0, abs(included - total) / total > 0.05 else { return [] }

        var ofWhich: [String] = []
        var childrenByParent: [String: [String]] = [:]
        for child in amounts.keys where kinds[child] == "segment" {
            guard let parent = memberParents[child], kinds[parent] == "segment",
                  amounts[parent] != nil
            else { continue }
            childrenByParent[parent, default: []].append(child)
        }
        for (parent, children) in childrenByParent {
            let parentAmount = amounts[parent]!
            guard parentAmount > 0 else { continue }
            let childSum = children.reduce(0.0) { $0 + amounts[$1]! }
            guard childSum > 0, childSum < parentAmount else { continue }
            if abs(childSum - parentAmount) / parentAmount <= 0.05 { continue }
            ofWhich.append(contentsOf: children)
        }
        guard !ofWhich.isEmpty else { return [] }

        var trial = kinds
        for child in ofWhich { trial[child] = "subtotal" }
        let sum = reconciledAmount(kinds: trial, amounts: amounts)
        guard sum > 0, abs(sum - total) / total <= 0.05 else { return [] }
        kinds = trial
        return Set(ofWhich)
    }

    /// タグ付き member の人数が分母と整数一致し、他の正の segment/reconciling があるとき
    /// その member を `subtotal` にする（三井住友トラスト S100O9U5 の銀行 member＝合計列）。
    /// 花王型の ±5% 一意除外は、残りが未タグ欠測で 5% 超不足すると発火しない。
    private static func demoteTaggedTotalEqualToDenominator(
        kinds: inout [String: String], amounts: [String: Double], total: Double?
    ) {
        guard let total, total > 0 else { return }
        let candidates = amounts.keys.filter { kinds[$0] == "segment" }.filter { member in
            amountsTightlyEqual(amounts[member] ?? 0, total)
        }
        guard candidates.count == 1, let taggedTotal = candidates.first else { return }
        let othersPositive = amounts.keys.contains { member in
            member != taggedTotal
                && (kinds[member] == "segment" || kinds[member] == "reconciling")
                && (amounts[member] ?? 0) > 0
        }
        guard othersPositive else { return }
        kinds[taggedTotal] = "subtotal"
    }

    private static func hasTaggedTotalEqualToDenominator(
        kinds: [String: String], amounts: [String: Double], total: Double
    ) -> Bool {
        amounts.contains { member, amount in
            kinds[member] == "subtotal" && amountsTightlyEqual(amount, total)
        }
    }

    private static func amountsTightlyEqual(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= countBasisPeopleEqualityEpsilon
    }

    /// 消去・調整 member を足すと EntityTotal からずれ、引くと ±5% に収まるとき符号を反転する
    /// （NTT S100YCP3 / NTN 6472 の `ReconcilingItemsMember`）。足す方が合う場合は正のまま
    /// （味の素 S100VXJA の未配賦 R&D）。
    private static func applyEliminationSign(
        amounts: inout [String: Double], kinds: [String: String], total: Double?
    ) {
        guard let total, total > 0 else { return }
        for member in countBasisEliminationMemberNames {
            guard kinds[member] == "reconciling", let value = amounts[member], value != 0 else {
                continue
            }
            var without = kinds
            without[member] = "subtotal"
            let sumExcl = reconciledAmount(kinds: without, amounts: amounts)
            let addErr = abs(sumExcl + value - total) / total
            let subErr = abs(sumExcl - value - total) / total
            if subErr <= 0.05, addErr > 0.05 {
                amounts[member] = -abs(value)
            }
        }
    }

    private static func reconciledAmount(kinds: [String: String], amounts: [String: Double]) -> Double {
        let reconciledKinds: Set<String> = ["segment", "reconciling"]
        return amounts.keys.filter { reconciledKinds.contains(kinds[$0] ?? "") }
            .reduce(0.0) { $0 + amounts[$1]! }
    }

    /// 差額表（HTML）の非分類行が既存 segment 行と同額のとき二重計上を避ける（ラベルは見ない）。
    /// XBRL タグ付き reconciling member（`ReconcilingItemsMember` 等）には適用しない——真正の
    /// 調整額が偶然 segment と同額でも削除しない（Devin review, PR #424）。呼び出しは
    /// `enrichSegmentAssetsWithDifferenceTable` の `parsedNoSegmentDupes` のみ（挿入前フィルタ）。
    static func segmentAssetsAmountsEqual(_ a: Double, _ b: Double) -> Bool {
        let scale = max(1.0, abs(a), abs(b))
        return abs(a - b) / scale <= 1e-9
    }

    /// `segment_assets` の分母（連結 EntityTotal 優先）・share を揃える。
    static func finalizeSegmentAssetsSnapshot(_ snapshot: BreakdownSnapshot) -> BreakdownSnapshot {
        guard snapshot.axis == breakdownAxisSegmentAssets else { return snapshot }

        let reconciledKinds: Set<String> = ["segment", "reconciling"]
        let rows = snapshot.rows
        let entityAmount = rows.first(where: { $0.labelRaw == Xbrl.entityTotalMemberName })?.amount
        let reconciledSum = rows.filter { reconciledKinds.contains($0.rowKind) }.map(\.amount).reduce(0, +)

        var warnings = snapshot.warnings.filter {
            $0 != "segment_assets_entity_total_differs_from_table_total"
                && $0 != "segment_assets_segment_sum_far_from_total"
        }

        let denominator: Double
        if let entity = entityAmount, entity > 0 {
            denominator = entity
            let scale = max(1.0, abs(entity), abs(reconciledSum))
            if reconciledSum > 0, abs(reconciledSum - entity) / scale > 0.05 {
                warnings.append("segment_assets_segment_sum_far_from_total")
            }
        } else if reconciledSum > 0 {
            denominator = reconciledSum
            if let entity = entityAmount, entity > 0 {
                let scale = max(1.0, abs(entity), abs(denominator))
                if abs(entity - denominator) / scale > 0.05 {
                    warnings.append("segment_assets_entity_total_differs_from_table_total")
                }
            }
        } else {
            return snapshot
        }

        let resolvedRows = rows.map { row -> BreakdownRow in
            var copy = row
            if reconciledKinds.contains(row.rowKind) || row.labelRaw == Xbrl.entityTotalMemberName {
                copy.share = row.amount / denominator
            }
            return copy
        }

        return BreakdownSnapshot(
            axis: snapshot.axis, denominator: denominator, denominatorTag: snapshot.denominatorTag,
            rows: resolvedRows.sorted { $0.labelRaw < $1.labelRaw }, sourceKind: snapshot.sourceKind,
            needsReview: !warnings.isEmpty, warnings: warnings)
    }

    // MARK: - 内部ロジック

    /// ConsolidatedOrNonConsolidatedAxis が明示的に非連結を指していないこと。
    private static func isConsolidated(_ fact: BreakdownFact) -> Bool {
        fact.dimensions["ConsolidatedOrNonConsolidatedAxis"] != "NonConsolidatedMember"
    }

    /// 指定タグの当期 fact を member ごとに解決する。連結を優先し、連結コンテキストが
    /// 1件もなければ非連結（子会社を持たない小規模企業）にフォールバックする
    /// （resolveItemPreferCurrent と同じ「優先→フォールバック」の非対称ルール）。
    /// facts は tag+contextRef でソート済みのため、member 内の採用順は決定的。
    static func resolvePerMember(
        facts: [BreakdownFact], tag: String, period: BreakdownFactPeriod = .current,
        requireInstant: Bool? = nil
    ) -> [String: BreakdownFact] {
        let candidateFacts = facts.filter {
            $0.tag == tag && matchesPeriod($0.contextRef, period: period, requireInstant: requireInstant)
        }
        let consolidatedFacts = candidateFacts.filter(isConsolidated)
        let source = consolidatedFacts.isEmpty ? candidateFacts : consolidatedFacts

        var perMember: [String: BreakdownFact] = [:]
        for fact in source {
            guard let member = XBRLUtils.primaryBreakdownMember(fact.dimensions), perMember[member] == nil else { continue }
            perMember[member] = fact
        }
        return perMember
    }

    /// セグメント dimension が付かない当期の全社合計 fact（表の「連結財務諸表計上額」列）。
    /// `resolvePerMember` は primaryMember 必須のため、ここでのみ拾う。
    /// employees / rd の人数・費用基準は呼ばない（既存の全社合計は呼び出し側の `total`）。
    ///
    /// 連結を優先し、連結が無ければ非連結へフォールバックする（他軸の従来動作）。
    /// `segment_assets` は原則フォールバックしない（セグメント fact 自体が個別のときだけ使う）: 銀行は連結の無 dimension `NoncurrentAssets`
    /// が無く、個別固定資産を EntityTotal に載せると表のセグメント行・分母は正しいのに
    /// `segment_assets_entity_total_differs_from_table_total` が立つ
    ///（8306 `S100YJQO` / 8411 `S100YF8Y` / 8309 `S100YBGM`）。
    /// セグメント member 行の抽出（`resolvePerMember`）は変えない。
    static func resolveEntityTotal(
        facts: [BreakdownFact], tag: String, allowNonConsolidatedEntityTotal: Bool = true,
        period: BreakdownFactPeriod = .current, requireInstant: Bool? = nil
    ) -> BreakdownFact? {
        let candidateFacts = facts.filter {
            $0.tag == tag
                && matchesPeriod($0.contextRef, period: period, requireInstant: requireInstant)
                && XBRLUtils.primaryBreakdownMember($0.dimensions) == nil
        }
        let consolidatedFacts = candidateFacts.filter {
            isConsolidated($0) && !($0.contextRef.contains("NonConsolidatedMember"))
        }
        if !consolidatedFacts.isEmpty {
            return consolidatedFacts.sorted { $0.contextRef < $1.contextRef }.first
        }
        // 単体のみの提出会社（2477 S100Z3MW）はセグメント fact 自体が個別コンテキストに載る。
        // そのときの個別 EntityTotal は財務諸表計上額そのものなので、連結限定の軸でも使う。
        guard allowNonConsolidatedEntityTotal
            || segmentFactsAreNonConsolidated(
                facts: facts, tag: tag, period: period, requireInstant: requireInstant)
        else { return nil }
        return candidateFacts.sorted { $0.contextRef < $1.contextRef }.first
    }

    private static func segmentFactsAreNonConsolidated(
        facts: [BreakdownFact], tag: String, period: BreakdownFactPeriod = .current,
        requireInstant: Bool? = nil
    ) -> Bool {
        let segmentFacts = facts.filter {
            $0.tag == tag
                && matchesPeriod($0.contextRef, period: period, requireInstant: requireInstant)
                && XBRLUtils.primaryBreakdownMember($0.dimensions) != nil
        }
        return !segmentFacts.isEmpty
            && !segmentFacts.contains(where: isConsolidated)
    }

    private static func withEntityTotal(
        _ perMember: [String: BreakdownFact], facts: [BreakdownFact], tag: String,
        allowNonConsolidatedEntityTotal: Bool = true,
        period: BreakdownFactPeriod = .current, requireInstant: Bool? = nil
    ) -> [String: BreakdownFact] {
        guard perMember[Xbrl.entityTotalMemberName] == nil,
              let entity = resolveEntityTotal(
                facts: facts, tag: tag,
                allowNonConsolidatedEntityTotal: allowNonConsolidatedEntityTotal,
                period: period, requireInstant: requireInstant)
        else { return perMember }
        var result = perMember
        result[Xbrl.entityTotalMemberName] = entity
        return result
    }

    /// `Xbrl.segmentExternalRevenueTags` ホワイトリストに一致するタグが無い場合の候補発見。
    /// 個別タグを都度ホワイトリストへ追加する Whac-A-Mole を避けるための一般化ルール
    /// （実データ検証: NTT の `TransactionsWithExternalCustomersIFRS`、
    /// ファーストリテイリングの `RevenueIFRS` はいずれも本ロジックで発見できることを確認済みだが、
    /// 両者は確認済みのためホワイトリストにも追加済み。本関数は将来の未知タグ向け）。
    ///
    /// 判定: `segmentNonRevenueTagKeywords` に一致しないタグのうち、segment 行（小計・調整を除く）の
    /// 合計が連結外部売上高の ±5% に収まるものを候補とする。複数候補が残った場合は
    /// タグ名に External/Customers を含むものを優先し、次に分母比率が 1.0 に近い順、
    /// 最後にタグ名の辞書順で決定的にタイブレークする（複数候補が残った事実自体は needsReview で示す）。
    private static func discoverDenominatorTagByCoverage(
        facts: [BreakdownFact], consolidatedSales: Double
    ) -> (tag: String, needsReview: Bool)? {
        let candidateTags = Set(facts.map(\.tag))
            .subtracting(Xbrl.segmentExternalRevenueTags)
            .subtracting(Xbrl.segmentProfitTags)
            .filter { tag in !Xbrl.segmentNonRevenueTagKeywords.contains { tag.contains($0) } }

        let passing: [(tag: String, ratio: Double)] = candidateTags.compactMap { tag in
            let perMember = resolvePerMember(facts: facts, tag: tag)
            guard !perMember.isEmpty else { return nil }

            var excluded = Set(perMember.keys.filter { member in
                Xbrl.segmentSubtotalMemberNames.contains(member)
                    || BreakdownMemberRoles.isReconciling(member)
            })
            // 数値による小計除外の安全網（本処理と同じ非対称ルール、学び7）: 企業独自の合計行名が
            // 上記の標準語彙に無くても、候補が複数あるときは金額が連結売上高に一致する member を
            // 小計とみなして除外する（除外しないと合計が概ね2倍になり、
            // 正しい売上タグが ±5% 判定で誤って弾かれる）。
            let unnamedCandidates = perMember.keys.filter { !excluded.contains($0) }
            if unnamedCandidates.count > 1 {
                for member in unnamedCandidates {
                    let amount = perMember[member]!.value
                    if abs(amount - consolidatedSales) / abs(consolidatedSales) < 0.01 {
                        excluded.insert(member)
                    }
                }
            }

            let segmentSum = perMember.reduce(0.0) { total, entry in
                let (member, fact) = entry
                return excluded.contains(member) ? total : total + fact.value
            }
            guard segmentSum > 0 else { return nil }
            let ratio = segmentSum / consolidatedSales
            guard (0.95...1.05).contains(ratio) else { return nil }
            return (tag, ratio)
        }
        guard !passing.isEmpty else { return nil }

        let sorted = passing.sorted { a, b in
            let aKeyword = a.tag.contains("External") || a.tag.contains("Customers")
            let bKeyword = b.tag.contains("External") || b.tag.contains("Customers")
            if aKeyword != bKeyword { return aKeyword }
            let aDistance = abs(a.ratio - 1.0)
            let bDistance = abs(b.ratio - 1.0)
            if aDistance != bDistance { return aDistance < bDistance }
            return a.tag < b.tag
        }
        return (sorted[0].tag, passing.count > 1)
    }

    /// 当期コンテキストかどうか（セグメント軸は Member 修飾があるため ContextHelpers は使わず判定する）。
    static func isCurrentPeriodContext(_ contextRef: String) -> Bool {
        Xbrl.durationContextPatterns.contains(where: contextRef.contains)
            || Xbrl.instantContextPatterns.contains(where: contextRef.contains)
    }

    static func isPriorPeriodContext(_ contextRef: String) -> Bool {
        Xbrl.priorDurationContextPatterns.contains(where: contextRef.contains)
            || Xbrl.priorInstantContextPatterns.contains(where: contextRef.contains)
    }

    static func isInstantContext(_ contextRef: String) -> Bool {
        Xbrl.instantContextPatterns.contains(where: contextRef.contains)
            || Xbrl.priorInstantContextPatterns.contains(where: contextRef.contains)
    }

    /// 当期コンテキストかどうか（セグメント軸は Member 修飾があるため ContextHelpers は使わず判定する）。
    private static func isCurrentPeriod(_ contextRef: String) -> Bool {
        isCurrentPeriodContext(contextRef)
    }

    private static func matchesPeriod(
        _ contextRef: String, period: BreakdownFactPeriod, requireInstant: Bool?
    ) -> Bool {
        let periodOK: Bool
        switch period {
        case .current: periodOK = isCurrentPeriodContext(contextRef)
        case .prior: periodOK = isPriorPeriodContext(contextRef)
        }
        guard periodOK else { return false }
        guard let requireInstant else { return true }
        return isInstantContext(contextRef) == requireInstant
    }

    /// segment 行の member ラベルが地域名キーワードと全一致すれば geography、
    /// 一致なしなら business、一部一致（混在）は business + needs_review（ただし下記の例外あり）。
    /// `segmentOtherBusinessMemberNames`（rowKind は segment だが事業/地域いずれの軸にも
    /// 断定できない「その他」）は候補から除外する。`BreakdownExtractor.isGeographyAxis` と同じ理由
    /// （軸判定への影響を避ける）。除外しないと、地域別報告企業にこの member が同居する場合に
    /// 全一致判定が崩れ、本来 geography のスナップショットが business + needs_review へ誤分類される。
    ///
    /// 一部一致の needs_review 判定は `segmentGeographyMemberKeywords` 全体ではなく
    /// `segmentSpecificGeographyMemberKeywords`（Domestic/Overseas を除いた特定地域名）で行う
    /// （学び11、実データ検証: 1802大林組・1812鹿島建設・1808長谷工・2413エムスリー）。
    /// 「国内◯◯事業」「海外◯◯事業」という事業区分名や「海外事業」という単独カテゴリは
    /// Domestic/Overseas のみで一致するが、これらは事業軸の一部であって地域軸との真の混在ではない
    /// （sum(segment) ≈ denominator で axis=product_service の正しさを別途確認済み）。
    ///
    /// 特定地域名（Japan 等）が事業・プロジェクト名に埋め込まれているだけの行
    /// （例: INPEX `OilAndGasJapanReportableSegmentMember`＝国内O&G）も、除去後に**固有の**
    /// 事業語幹が残るなら混在シグナルに使わない（実データ検証 2026-07-24）。
    /// ただし `JapanBusinessMember` / `AmericasBusiness…` のように地域名＋汎用の Business
    /// ラッパだけのラベルは、学び11どおり特定地域名混在として needs_review を立てる
    /// （INPEX 免除を Business ラッパまで広げない。Sonnet レビュー 2026-07-25）。
    /// 裸の地域行が1件だけ事業名と混在するケース（例: Foods + Japan）は従来どおり needs_review。
    /// 裸の地域が複数かつ非地域の専門事業が同居する NXHD 型は下記で免除する。
    private static func classifyAxis(rows: [BreakdownRow]) -> (axis: String, needsReview: Bool) {
        let segmentMembers = rows
            .filter { $0.rowKind == "segment" && !Xbrl.segmentOtherBusinessMemberNames.contains($0.labelRaw) }
            .map(\.labelRaw)
        guard !segmentMembers.isEmpty else { return (breakdownAxisProductService, false) }

        if allMembersAreGeography(segmentMembers) { return ("geography", false) }

        let geoMatches = segmentMembers.filter { member in
            Xbrl.segmentGeographyMemberKeywords.contains(where: member.contains)
        }
        if geoMatches.isEmpty { return (breakdownAxisProductService, false) }

        // TOTO型: 報告セグメントが「日本住設」＋海外住設の地域内訳（米州/アジア・オセアニア/欧州/
        // 中国大陸）＋「先進セラミック」。海外側 member は Americas / Europe 等の裸の地域名だが、
        // HousingEquipment 語幹を持つ行が同居するならマネジメント・アプローチ上の事業区分であり
        // 真の軸混在ではない（ユーザー確認 2026-07-25、S100YC72）。
        // 資生堂型の JapanBusiness のみの地域事業ユニット（製品別は記載省略）には HousingEquipment
        // が無いので、この免除は当たらない。
        if segmentMembers.contains(where: { $0.contains("HousingEquipment") }) {
            return (breakdownAxisProductService, false)
        }

        // 裸の特定地域名（＋汎用 Business ラッパのみ）を混在シグナルにする。
        // OilAndGasJapan 等、固有語幹が残る複合は除外。
        let bareSpecificGeoMatches = segmentMembers.filter { member in
            Xbrl.segmentSpecificGeographyMemberKeywords.contains(where: member.contains)
                && !hasSubstantiveNonGeographyContent(member)
        }
        if bareSpecificGeoMatches.isEmpty { return (breakdownAxisProductService, false) }

        // NXHD型: ロジスティクスを日本/米州/欧州/東アジア/南アジア・オセアニアに展開し、
        // 警備輸送・重量品建設・物流サポート等の専門事業と同居する。裸の地域行はロジスティクスの
        // 地域内訳であり、事業軸として採用する（ユーザー確認 2026-07-25、S100XTG8）。
        // 資生堂型の JapanBusiness / AmericasBusiness ラッパは「Business」を含むため除外する
        // （学び11。ラッパ付き裸地域を件数だけで免除すると資生堂型の要レビューが消える。
        // Opus 監査 2026-07-25）。
        // 地域が1件だけの混在（Foods + Japan 等）は表取り違えの疑いが残るため要レビューのまま。
        //
        // 非地域の実質事業の最低件数を1件から2件に厳格化する。旧条件（裸地域2件以上 かつ
        // 非地域事業1件以上）は、エーザイ旧filings（Americas/AsiaAndLatinAmerica/China/
        // EMEA/Japanの地域5member + 残余バケツ「OTCAndOthers」1件）にも誤って一致し、
        // 地域別データが axis=product_service, needs_review=false のまま確定していた（本番Neon実データ
        // 確認、Opus監査 finding #2、2026-07-25）。裸地域2件以上の要件は維持する（外すと
        // 「Foods + Chemicals + Japan」のような1地域だけの混在まで免除されてしまい、
        // 既存の表取り違え検知回帰が壊れる）。非地域事業を2件以上に上げると、NXHD
        // （DistributionSupport/HeavyHaulageAndConstruction/SecurityTransportationの3件）は
        // 免除が維持され、エーザイ旧filings（残余バケツ1件のみ）は免除が外れて
        // needs_review が正しく立つ。
        let nonGeographyBusinessMembers = segmentMembers.filter { member in
            !Xbrl.segmentGeographyMemberKeywords.contains(where: member.contains)
                && hasSubstantiveNonGeographyContent(member)
        }
        let bareGeoWithoutBusinessWrapper = bareSpecificGeoMatches.filter { !$0.contains("Business") }
        if bareGeoWithoutBusinessWrapper.count >= 2, nonGeographyBusinessMembers.count >= 2 {
            return (breakdownAxisProductService, false)
        }
        return (breakdownAxisProductService, true)
    }

    /// member ラベル集合が「全て地域軸相当」かを判定する共通ロジック。`classifyAxis` と
    /// `BreakdownExtractor` の axis-aware swap 判定（オークマ型検出）の双方が同じ基準を必要とする
    /// ため一本化した（重複ロジック回避。以前は各所に同型のチェックが独立して存在し、片方だけ
    /// 修正して食い違うバグがあった。issue調査 2026-07-21）。
    ///
    /// 全 member が地域キーワードにヒットしても、特定地域名（Japan 等）を1件も伴わず、かつ
    /// Domestic/Overseas を除去した後に事業名らしき語幹が残るなら「国内食品製造販売」
    /// 「海外食品製造販売」（キッコーマン型）のような事業区分×国内海外クロス集計であり、
    /// 真の地域軸ではない。「DomesticMember」「OverseasMember」のような裸の地域区分
    /// （除去後に何も残らない）はこの条件に当たらず地域軸のまま（既知のトレードオフ、学び11参照）。
    static func allMembersAreGeography(_ members: [String]) -> Bool {
        guard !members.isEmpty else { return false }
        let geoMatches = members.filter { member in
            Xbrl.segmentGeographyMemberKeywords.contains(where: member.contains)
        }
        guard geoMatches.count == members.count else { return false }

        let specificGeoMatches = members.filter { member in
            Xbrl.segmentSpecificGeographyMemberKeywords.contains(where: member.contains)
        }
        if specificGeoMatches.isEmpty, members.allSatisfy(hasSubstantiveNonGeographyContent) {
            return false
        }
        return true
    }

    /// member 名から地域キーワード・共通接尾辞・汎用 Business ラッパを除去した後、
    /// 実質的な語幹が残るか（＝固有の事業名・プロジェクト名等の修飾を伴う複合ラベルか）を判定する。
    /// Domestic/Overseas だけでなく Japan 等の特定地域名も除去する
    /// （INPEX `OilAndGasJapan…` → `OilAndGas` が残る、実データ検証 2026-07-24）。
    /// `JapanBusiness…` は Business 除去後に空になり「実質語幹なし」＝混在シグナル対象のまま
    /// （学び11。Business ラッパを事業語幹とみなすと資生堂型の要レビューが消える）。
    /// TOTO の海外住設（Americas 等）は `classifyAxis` 側の HousingEquipment 同居免除で扱う。
    private static func hasSubstantiveNonGeographyContent(_ member: String) -> Bool {
        var stripped = member
        // 長いキーワードから消す（NorthAmerica を America より先に、等）
        for keyword in Xbrl.segmentGeographyMemberKeywords.sorted(by: { $0.count > $1.count }) {
            stripped = stripped.replacingOccurrences(of: keyword, with: "")
        }
        for suffix in ["ReportableSegmentsMember", "ReportableSegmentMember", "Member"] {
            stripped = stripped.replacingOccurrences(of: suffix, with: "")
        }
        // 地域事業ユニットの汎用ラッパ。これだけ残っても固有の事業語幹とはみなさない。
        stripped = stripped.replacingOccurrences(of: "Business", with: "")
        return !stripped.isEmpty
    }

    /// 報告セグメント facts を `segment` 軸として公開する。地理 member でも geography 軸にはしない。
    static func publishingAsSegment(_ snapshot: BreakdownSnapshot) -> BreakdownSnapshot {
        var copy = snapshot
        copy.axis = breakdownAxisSegment
        let members = copy.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        let tableBasis = segmentBasis(forMembers: members)
        copy.rows = copy.rows.map { row in
            var row = row
            if row.rowKind == "segment" || row.rowKind == "reconciling" {
                row.segmentBasis = rowSegmentBasis(member: row.labelRaw, tableBasis: tableBasis)
            }
            return row
        }
        return copy
    }

    static func segmentBasis(forMembers members: [String]) -> String {
        allMembersAreGeography(members)
            ? breakdownSegmentBasisGeographic : breakdownSegmentBasisBusiness
    }

    static func rowSegmentBasis(member: String, tableBasis: String) -> String {
        if Xbrl.segmentSpecificGeographyMemberKeywords.contains(where: member.contains),
           !hasSubstantiveNonGeographyContent(member)
        {
            return breakdownSegmentBasisGeographic
        }
        return tableBasis
    }
}
