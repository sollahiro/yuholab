// 内訳取り込み（事業別・地域別売上の正規化スナップショット）の格納用 Codable 契約。
// docs/breakdown.md参照。
//
// 内部型 BreakdownSnapshot/BreakdownRow/LLMBreakdownAudit（Analysis/BreakdownNormalizer.swift,
// Analysis/GeographyBreakdownLLMNormalizer.swift, internal）は露出させず、有報セクション取り込み の
// ExtractedBreakdown → ExtractedBreakdownPayload 写経と同じパターンで公開 Codable 型へ写す。
// Foundation のみ依存（BlueTickerCore/Models 配置。Fluent モデルは BltServerCore 側）。

import Foundation

/// company_breakdowns.axis の公開定数（BltServerCore / REST / MCP / ingest で共用）。
/// 報告セグメント（セグメント情報の報告セグメント表 / XBRL ReportableSegment）。
/// 製品表・地域別関連情報からは作らない。従業員・設備投資・セグメント利益の結合キー。
public let breakdownAxisSegment = "segment"
/// 関連情報「製品及びサービスごとの情報」、または収益の分解の製品表。
/// 報告セグメント facts からは作らない。旧公開キー `business` は廃止。
public let breakdownAxisProductService = "product_service"
/// 関連情報「地域ごとの情報」。報告セグメントが地域軸でもコピーしない。
public let breakdownAxisGeography = "geography"
/// 報告セグメント行の区分（事業 / 所在地）。`segment` 軸の segment 行に付ける。
public let breakdownSegmentBasisBusiness = "business"
public let breakdownSegmentBasisGeographic = "geographic"
public let breakdownRowSegmentBasisKey = "segment_basis"
/// 90%省略で立てた1行。正確なセグメント合計ではない。
public let breakdownDisclosureBasisDominant90pct = "dominant_90pct"
/// 報告セグメント以外の事業を「重要性が乏しい」として記載を省略している書類の印。
/// 行は開示された報告セグメント（または会社全体）だけで、省略された事業の金額は分からない。
public let breakdownDisclosureBasisOtherSegmentsOmitted = "other_segments_omitted"
public let breakdownDisclosureBasisKey = "disclosure_basis"
/// 関連情報が「セグメント情報に同様の情報を開示しているため省略」のときの参照。
/// 値は複製しない。公開 JSON のキー。
public let breakdownSameAsKey = "same_as"
/// 従業員表の区分が segment 行と一致せず結合できない。
public let breakdownEmployeesJoinUnavailable = "unavailable"
public let breakdownEmployeesJoinKey = "employees_join"
public let breakdownWarningEmployeesJoinUnavailable = "employees_join_unavailable"
/// 従業員数のセグメント別内訳軸（2026-08-01追加）。決定論のみ（LLMフォールバックなし）。
public let breakdownAxisEmployees = "employees"

/// 内訳の金額フィールド（amount / denominator / 各セル）の単位。employees 軸だけ人数、他は通貨の基本単位。
public func breakdownAmountUnit(axis: String) -> AmountUnit.Code {
    axis == breakdownAxisEmployees ? .persons : .currencyAmount
}
/// 研究開発費のセグメント別内訳軸（2026-08-01追加、2026-11 に廃止）。定数だけ残し、
/// `retiredBreakdownAxes` に入れて 404 にする。
public let breakdownAxisResearchAndDevelopment = "research_and_development"
/// 報告セグメント別ののれん（2026-08-12追加、2026-10 に期首/期末/償却/減損の名前付きセルへ統合）。
/// 決定論のみ（LLMフォールバックなし）。会社合計の種類別のれんは `goodwill_and_intangibles`
/// および将来の `fixed_assets` 軸。本軸はセグメント行と開示された調整行だけ。
public let breakdownAxisGoodwill = "goodwill"
/// 旧公開軸。報告セグメント別ののれんの償却額（2026-08-20追加）。`goodwill` の
/// `amortization` セルへ統合したため REST / MCP / skills から廃止。
public let breakdownAxisGoodwillAmortization = "goodwill_amortization"
/// goodwill 行の名前付きセル。期首未償却残高（円）。
public let goodwillCellOpening = "opening"
/// goodwill 行の名前付きセル。期末未償却残高（円）。
public let goodwillCellClosing = "closing"
/// goodwill 行の名前付きセル。当期償却額（円）。IFRS は通常 null。
public let goodwillCellAmortization = "amortization"
/// goodwill 行の名前付きセル。のれんの減損損失（円）。固定資産全体の減損表は使わない。
public let goodwillCellImpairment = "impairment"
/// goodwill 軸のセル分母の状態。開示された合計がある。
public let goodwillCellStatusDisclosed = "disclosed"
/// goodwill 軸のセル分母の状態。注記が「該当事項なし」等と書く（分母 0 は合計 0 の意味）。
public let goodwillCellStatusNoneDisclosed = "none_disclosed"
/// 旧公開軸。報告セグメント別の持分法会計処理される投資（2026-08-20追加）。
/// 2026-11 に `segment` 行のセル `equity_method_investments` へ統合したため REST / MCP / skills から廃止。
public let breakdownAxisEquityMethodInvestments = "equity_method_investments"
/// `segment` 行の名前付きセル。持分法で会計処理される投資（円）。旧軸名と同じ文字列。
public let segmentCellEquityMethodInvestments = "equity_method_investments"
/// 設備投資マトリクス（資産 Instant / フロー Duration / Overview Duration）。
/// 旧 4 軸（`segment_assets` / `capital_expenditures` / `noncurrent_asset_additions` /
/// `capital_expenditures_overview`）は REST / MCP / skills から廃止。セル名としては残す。
public let breakdownAxisCapex = "capex"
/// 有利子負債（社債・借入金＋リース負債を1表にした内訳）。報告セグメント指標ではないため
/// `breakdownSegmentMetricAxes` には入れない。`needs_review` の行は公開しない（fail closed）。
public let breakdownAxisInterestBearingDebt = "interest_bearing_debt"
/// 旧公開軸。有形固定資産の種類別（IFRS 連結の注記だけ）。2026-11 に `fixed_assets` へ統合して廃止。
public let breakdownAxisPropertyPlantEquipment = "property_plant_equipment"
/// 旧公開軸。のれん及び無形資産の種類別（IFRS 連結の注記だけ）。2026-11 に `fixed_assets` へ統合して廃止。
public let breakdownAxisGoodwillAndIntangibles = "goodwill_and_intangibles"
/// 固定資産の種類別（土地・建物・ソフトウェア・のれん等の正味帳簿価額）。報告セグメント指標ではない。
/// IFRS は連結の注記（有形固定資産、のれん及び無形資産）、日本基準は連結 BS の区分科目（計算リンクの内訳）。
/// 行は `asset_class`（有形 / 無形）で分ける。報告セグメント別の `goodwill` とは別物。
public let breakdownAxisFixedAssets = "fixed_assets"
/// 資産の種類別の軸。
public let breakdownAssetCategoryAxes = [breakdownAxisFixedAssets]
/// fixed_assets 行の資産区分のキー。payload には区分ごとの合計を同じ名前のキーで載せる。
public let breakdownAssetClassKey = "asset_class"
/// fixed_assets の資産区分: 有形固定資産。
public let breakdownAssetClassPropertyPlantEquipment = "property_plant_equipment"
/// fixed_assets の資産区分: 無形固定資産（のれんを含む）。
public let breakdownAssetClassIntangibleAssets = "intangible_assets"
/// geography 行のセル。地域ごとの情報の有形固定資産（日本基準）／非流動資産（IFRS）。payload に同名キーで分母。
public let geographyCellAssets = "assets"
/// geography payload の `assets` の指標キー。値は `geographyAssetsMetric*`。
public let geographyAssetsMetricKey = "assets_metric"
/// `assets_metric`: 有形固定資産。
public let geographyAssetsMetricPropertyPlantEquipment = "property_plant_equipment"
/// `assets_metric`: 非流動資産（IFRS。金融商品・繰延税金資産等を除く）。
public let geographyAssetsMetricNoncurrentAssets = "noncurrent_assets"

/// interest_bearing_debt 行の名前付きセルキー。期首残高（円）。
public let ibdCellOpening = "opening"
/// interest_bearing_debt 行の名前付きセルキー。期末残高（円）。
public let ibdCellClosing = "closing"
/// interest_bearing_debt 明細行が合計に入るか（bool）。合計行（subtotal）は null。
/// 合計 = in_total=true の行の closing の和（クライアントは全行を足さないこと）。
public let ibdInTotalKey = "in_total"
/// interest_bearing_debt の in_total=false の行の理由（`ibdExcludedReason*` の4値だけ）。
/// in_total=true の行と合計行は null。
public let ibdExcludedReasonKey = "excluded_reason"
/// in_total=false の行が対応する合計内の行の位置（同じ payload の rows の 0 始まり添字）。
/// 対応行が1つに決まらないときは null。
public let ibdPairedRowIndexKey = "paired_row_index"

/// 除外理由: 貸借対照表の行と同じ負債（BS 側を合計に入れる）。
public let ibdExcludedReasonDuplicateOfBalanceSheet = "duplicate_of_balance_sheet"
/// 除外理由: 同じ科目だが BS と範囲・金額が違う（BS 側を合計に入れる）。
public let ibdExcludedReasonScopeDiffers = "scope_differs"
/// 除外理由: 有利子負債ではない（受入保証金・デリバティブ等）。
public let ibdExcludedReasonNonInterestBearing = "non_interest_bearing"
/// 除外理由: 別の表で同じ負債を示しただけ（例: 明細表と同額のリース注記）。
public let ibdExcludedReasonOtherTable = "other_table"
/// 除外理由の全値。これ以外の値・自由記述は使わない。
public let ibdExcludedReasons: Set<String> = [
    ibdExcludedReasonDuplicateOfBalanceSheet, ibdExcludedReasonScopeDiffers,
    ibdExcludedReasonNonInterestBearing, ibdExcludedReasonOtherTable,
]
/// interest_bearing_debt 行の出所キー（`ibdRowSource*`）。
public let ibdRowSourceKey = "source"
/// interest_bearing_debt 行の流動/非流動区分キー（`ibdMaturity*`。開示区分をそのまま取るだけで計算しない）。
public let ibdMaturityClassKey = "maturity_class"
/// interest_bearing_debt 行の値の出所 XBRL 要素キー。BS 行は数値要素のローカル名
/// （例: `BorrowingsCLIFRS`）、明細表・注記の行は読んだ表の TextBlock 要素のローカル名
/// （例: `AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock`）。名前空間・URI は付けない。
/// 会社拡張要素は提出どおりのローカル名（提出者固有で会社間比較不可）。合計行・コードで足した値は null。
public let ibdSourceTagKey = breakdownRowSourceTagKey
/// 行の値を読んだ XBRL 要素のローカル名のキー（interest_bearing_debt と資産の種類別の軸）。
public let breakdownRowSourceTagKey = "source_tag"

/// interest_bearing_debt 行の出所: 貸借対照表の科目。
public let ibdRowSourceBalanceSheet = "balance_sheet"
/// interest_bearing_debt 行の出所: 借入金等明細表／社債及び借入金注記。
public let ibdRowSourceBorrowingsSchedule = "borrowings_schedule"
/// interest_bearing_debt 行の出所: リース注記。
public let ibdRowSourceLeaseNote = "lease_note"
/// interest_bearing_debt 行の出所: 銀行の BS 有利子負債コンポーネント
/// （`Xbrl.bankIBDComponents`。借用金・社債・CP 等と一般事業会社の借入金タグ。預金・譲渡性預金は含めない）。
public let ibdRowSourceFinancialsBankComponents = "financials_bank_components"

/// interest_bearing_debt 行の maturity_class: 流動（1年以内）。
public let ibdMaturityCurrent = "current"
/// interest_bearing_debt 行の maturity_class: 非流動。
public let ibdMaturityNonCurrent = "non_current"

/// capex 行のセルキー。Instant の連結資産内訳。
public let capexCellSegmentAssets = "segment_assets"
/// capex 行のフローセル。書類単位で `capital_expenditures` があればそれ、無ければ
/// `noncurrent_asset_additions`。レベルを混ぜず、足し算もしない。
public let capexCellFlow = "flow"
/// capex 行の Overview セル。HTML 表があるときは表が正本。HTML ラベルと XBRL member は初期は結合しない。
public let capexCellCapitalExpendituresOverview = "capital_expenditures_overview"

/// フローセルが資本的支出タグ由来。
public let capexFlowMetricCapitalExpenditures = "capital_expenditures"
/// フローセルが非流動性資産／固定資産への追加額タグ由来。
public let capexFlowMetricNoncurrentAssetAdditions = "noncurrent_asset_additions"

/// segment-v3 行の外部売上セル。セグメント member 上の計（NetSalesIFRS 等）は使わない。
public let segmentCellExternalSales = "external_sales"
/// segment-v3 行の資本的支出セル（flow に混ぜない）。
public let segmentCellCapitalExpenditures = capexFlowMetricCapitalExpenditures
/// segment-v3 行の非流動資産増加額セル（flow に混ぜない）。
public let segmentCellNoncurrentAssetAdditions = capexFlowMetricNoncurrentAssetAdditions
public let breakdownRowSegmentKeyKey = "segment_key"
public let breakdownRowPrefixKey = "prefix"
public let breakdownMetricCellBasisXbrlFacts = breakdownSourceXbrlFacts
public let breakdownMetricCellBasisHtmlTable = "html_table"
public let breakdownMetricCellBasisProse = breakdownSourceCapexProse
public let breakdownMetricCellBasisExplicitZero = "explicit_zero"
public let breakdownRowKindDifference = "difference"
public let segmentWaterfallMetricExternalSales = segmentCellExternalSales
public let segmentWaterfallMetricProfit = "profit"
public let segmentWaterfallMetricSegmentAssets = capexCellSegmentAssets
public let segmentWaterfallMetricCapitalExpenditures = segmentCellCapitalExpenditures
public let segmentWaterfallMetricNoncurrentAssetAdditions = segmentCellNoncurrentAssetAdditions
public let segmentTransitionDecisionConnect = "connect"
public let segmentTransitionDecisionBreak = "break"
public let segmentTransitionDecisionNeedsReview = "needs_review"
public let segmentTransitionBasisDeterministic = "deterministic"
public let segmentTransitionBasisJev = "jev"
/// 再編の旧区分 → 新区分の Jev 判定の行（`company_segment_transitions`）。年のつなぎ（`prior` / `line_cut`）には使わない。
/// successor は移った、successor_none は当年の区分に移っていない（終了）、successor_review は決められなかった、
/// successor_split は主な移り先が無く複数の区分に分かれた（分かった行き先ごとに 1 行。分からなければ新キー無しの 1 行）。
/// successor_basis_* は再編年に 1 行（旧・新キー無し）で、区分の切り方（事業別・地域別など）を変えたかの判定。
/// ここに無い値の行は年のつなぎとして扱われるので、新しい値は必ず `segmentTransitionSuccessorDecisions` に入れ、
/// サーバーと取り込みホストを更新してから書く。
public let segmentTransitionDecisionSuccessor = "successor"
public let segmentTransitionDecisionSuccessorNone = "successor_none"
public let segmentTransitionDecisionSuccessorReview = "successor_review"
public let segmentTransitionDecisionSuccessorSplit = "successor_split"
public let segmentTransitionDecisionBasisChanged = "successor_basis_changed"
public let segmentTransitionDecisionBasisUnchanged = "successor_basis_unchanged"
public let segmentTransitionDecisionBasisReview = "successor_basis_review"
public let segmentTransitionBasisDecisions: Set<String> = [
    segmentTransitionDecisionBasisChanged, segmentTransitionDecisionBasisUnchanged,
    segmentTransitionDecisionBasisReview,
]
public let segmentTransitionSuccessorDecisions: Set<String> = Set([
    segmentTransitionDecisionSuccessor, segmentTransitionDecisionSuccessorNone,
    segmentTransitionDecisionSuccessorReview, segmentTransitionDecisionSuccessorSplit,
]).union(segmentTransitionBasisDecisions)
public let segmentTransitionMatchedReorg = "reorg"
/// 移り先の判定の入力・質問の版。「決められない」(successor_review) はこの版で判定したものだけ聞き直さない。
/// 入力や質問を直したら上げる（古い版の「決められない」は次の取り込みで聞き直す）。
public let segmentReorgJudgeVersion = 4
public let segmentTransitionMatchedReorgCurrent = "reorg:v\(segmentReorgJudgeVersion)"
/// 「決められない」の旧区分の分類（終了・分割）と、再編年の切り方の変更の質問の版。移り先の質問の版とは別に上げる。
public let segmentReorgClassVersion = 1
/// 今の版で分類まで済んだ行。`segmentTransitionMatchedReorgCurrent` だけの「決められない」行は分類だけ聞く。
public let segmentTransitionMatchedReorgClassified =
    "\(segmentTransitionMatchedReorgCurrent)/class:v\(segmentReorgClassVersion)"
public let segmentTransitionMatchedSameKey = "same_key"
public let segmentTransitionMatchedLabelAndValue = "label_and_value"
public let segmentTransitionMatchedPluralOnly = "plural_only"
/// 識別名が大文字小文字だけ違う（同じ会社・同じ種類）。
public let segmentTransitionMatchedCaseOnly = "case_only"
public let segmentTransitionMatchedPriorYear = "prior_year"
public let segmentTransitionMatchedUnmatched = "unmatched"
/// 公開ウォーターフォールのつなぎ。同じキーの継続は connect。キーが変わった決定論 connect は rename。
public let segmentWaterfallDecisionRename = "rename"
/// 公開ウォーターフォールのつなぎ。格納 needs_review、または新旧キーがある break は reorg。
public let segmentWaterfallDecisionReorg = "reorg"
public let segmentWaterfallLineCutKey = "line_cut"
public let segmentWaterfallPriorKey = "prior"
/// 再編で消えた旧区分のキー（`prior.from`）。統合先の新区分の行に付く。
public let segmentWaterfallPriorFromKey = "from"
/// 前期の書類の値と、今期の書類の前期列（今期の区分での前期値）が合わない。同じキーでも値の基準が変わった。
public let segmentTransitionMatchedRestated = "restated"
/// 年の再編の組（旧区分 → 新区分）。再編が無い年は出さない。
public let segmentWaterfallReorgsKey = "reorgs"
/// 地域別の年次推移で、範囲の中の地域別が無い年と、その年の連結売上高。
public let geographyWaterfallMissingYearsKey = "missing_years"
public let segmentWaterfallReorgKindReplace = "replace"
public let segmentWaterfallReorgKindMerge = "merge"
public let segmentWaterfallReorgKindSplit = "split"
public let segmentWaterfallReorgKindRegroup = "regroup"
/// 複数対複数の再編で、どの旧区分がどの新区分へ移ったかの組（年の `reorg_links[]`）。多対多で、
/// regroup を分けた組をまたぐこともある。対応を決められない行は載せない。
public let segmentWaterfallReorgLinksKey = "reorg_links"
/// 当年の区分に移っていない旧区分（年の `reorg_ends[]`。`from` / `basis`）。
public let segmentWaterfallReorgEndsKey = "reorg_ends"
/// 主な移り先が無く分かれた旧区分（年の `reorg_splits[]`。`from` / `to`（分かった行き先。空のことがある） / `basis`）。
public let segmentWaterfallReorgSplitsKey = "reorg_splits"
/// 年と年の間に帯を引いてよい旧区分 → 新区分（年の `reorg_flows[]`。`from` / `to` / `kind`）。
public let segmentWaterfallReorgFlowsKey = "reorg_flows"
/// 同じキーの区分の続き。
public let segmentWaterfallFlowKindContinue = "continue"
/// 同じ区分（同じキーか改称）だが、当年の有報で前年の値が組み替えられた区分（範囲が変わっている。割合は分からない）。
public let segmentWaterfallFlowKindRestated = "restated"
/// キーが変わった同じ区分。
public let segmentWaterfallFlowKindRename = "rename"
/// モデルが選んだ主な移り先。
public let segmentWaterfallFlowKindSuccessor = "successor"
/// 主な移り先が無く分かれた旧区分の、確かめられた行き先。
public let segmentWaterfallFlowKindSplit = "split"
/// merge / split / replace の組で、旧の合計と当年の有報の前年の合計が合うもの。
public let segmentWaterfallFlowKindGroup = "group"
/// 新しい区分が無く、消えた旧区分の分だけ残る 1 区分の前年の値が増えた年（その区分への吸収）。
public let segmentWaterfallFlowKindAbsorbed = "absorbed"
/// 区分の切り方を変えた再編年だけ true。
public let segmentWaterfallReorgBasisChangedKey = "reorg_basis_changed"
/// 旧と新が同じ segment_key（前期列が組み替えられた同キーの区分）。
public let segmentWaterfallReorgLinkBasisSameKey = segmentTransitionMatchedSameKey
/// 区分名の「・」などで区切った要素が一致する（通信 → 通信・エネルギー）。
public let segmentWaterfallReorgLinkBasisName = "name"
public let segmentWaterfallSegmentsKey = "segments"
public let segmentWaterfallAdjustmentKey = "adjustment"
public let segmentWaterfallAdjustmentsKey = "adjustments"
public let segmentWaterfallConsolidatedKey = "consolidated"
public let segmentSalesBasisExternal = "external"
/// 外部顧客への売上高に、顧客との契約以外の源泉（その他の収益）を足した計。連結売上高に一致する。
public let segmentSalesBasisExternalIncludingOtherRevenue = "external_including_other_revenue"
public let segmentSalesBasisIntersegmentInclusive = "intersegment_inclusive"
public let segmentSalesBasisBank = "bank"
public let segmentSalesBasisInsurance = "insurance"
public let segmentSalesBasisKey = "sales_basis"
/// 報告セグメントが 1 つか複数か。単一のときは行が事業名の 1 行、または会社全体の行だけになる。
public let segmentStructureKey = "segment_structure"
public let segmentStructureSingle = "single"
public let segmentStructureMultiple = "multiple"
public let segmentRoundingGapsKey = "rounding_gaps"

public let segmentWaterfallMetrics: Set<String> = [
    segmentWaterfallMetricExternalSales,
    segmentWaterfallMetricProfit,
    segmentWaterfallMetricSegmentAssets,
    segmentWaterfallMetricCapitalExpenditures,
    segmentWaterfallMetricNoncurrentAssetAdditions,
]

/// 財務諸表計上額（無 dimension の連結計上額）。他の「計」行（`subtotal`）とは別。
public let breakdownRowKindEntityTotal = "EntityTotal"

/// 内部の指標組み立てとセル名。公開軸ではない。
public let breakdownAxisSegmentAssets = capexCellSegmentAssets
public let breakdownAxisCapitalExpenditures = capexFlowMetricCapitalExpenditures
public let breakdownAxisCapitalExpendituresOverview = capexCellCapitalExpendituresOverview
public let breakdownAxisNoncurrentAssetAdditions = capexFlowMetricNoncurrentAssetAdditions

/// 旧公開軸。REST / MCP は 404（`.absent`）。`business` は `product_service` への
/// ハードカットオーバーで廃止（互換エイリアスなし）。
public let retiredBreakdownAxes = [
    breakdownAxisSegmentAssets,
    breakdownAxisCapitalExpenditures,
    breakdownAxisCapitalExpendituresOverview,
    breakdownAxisNoncurrentAssetAdditions,
    "business",
    breakdownAxisGoodwillAmortization,
    breakdownAxisResearchAndDevelopment,
    breakdownAxisEquityMethodInvestments,
    breakdownAxisPropertyPlantEquipment,
    breakdownAxisGoodwillAndIntangibles,
    breakdownAxisCapex,
    breakdownAxisProductService,
]

/// product_service / geography を除く、報告セグメント別の決定論指標軸。
/// capex は segment-v3 に統合したためここから外す。
public let breakdownSegmentMetricAxes = [
    breakdownAxisEmployees,
    breakdownAxisGoodwill,
]

/// `company_breakdowns.axis` として実装済みの軸か。
public func isSupportedBreakdownAxis(_ axis: String) -> Bool {
    axis == breakdownAxisSegment
        || axis == breakdownAxisGeography
        || axis == breakdownAxisInterestBearingDebt
        || breakdownAssetCategoryAxes.contains(axis)
        || breakdownSegmentMetricAxes.contains(axis)
}

/// Neon 内訳取り込み キャッシュ（company_breakdowns.cache_version）の契約スキーマバージョン。
/// **軸別に独立**（product_service / geography）。片軸の決定的ロジック変更で他軸の全件再計算を起こさない。
/// blueTickerVersion 非連動。
/// 決定論・LLM とも、`needs_review` だけでは再計算せず、本バージョンのバンプ（または欠測・行削除）
/// で再計算する。clean な `segment_info_llm` がバンプを無視すると、誤った profit が再 ingest でも残る。
///
/// 形式: `breakdown-product_service-vN` / `breakdown-geography-vN`（旧共通 `breakdown-vN` も read 時は受理）。
/// 旧公開キー `business` のスタンプ `breakdown-business-vN` は世代番号のパースだけ残し、軸としては読まない。
/// 新軸系列は v1 から（旧 `breakdown-business-v15` の番号は引き継がない。capex と同じ）。
/// 旧 business 系列の v10–v15（積み上げ PnL、うち列、分母フォールバック、member ラベル、
/// Jev 列選択）は `breakdown-business-vN` 側の履歴であり、本スタンプの N ではない。
/// v1: 公開軸キー `business` → `product_service` のハードカットオーバー。応答・主キー・
/// payload.axis の契約が変わる。金額の再計算はしない（マージ後にキー書き換え）。
/// v2: 報告セグメント facts / 報告セグメント表をこの軸から外し、関連情報・収益分解の
/// 製品表だけにする（旧 xbrl_facts 行は segment 軸へ移す）。
public let productServiceBreakdownCacheVersion = "breakdown-product_service-v2"
/// 報告セグメント軸。新軸のため v1 から。
/// v2: 行に報告セグメント表のセル（segment_assets / flow / equity_method_investments）を足す（互換追加。床は 1 のまま）。
/// v3: capex 軸を segment に統合。segment_key、セル {value,basis,source}、CE/NAA 分離、
/// Overview 別ブロック、差額行。旧 v2 の flow / flow_metric とは比較不能。
public let segmentBreakdownCacheVersion = "breakdown-segment-v3"
/// v11: 単位のみ表を捨てて dedicated contextRef の period を通し、うち列を抽出時に落とす。
/// v12: うち列ドロップの決定論を精緻化（1段うち豪州、地域コンテキスト、軸ゲート）。
/// v13: ingest 時に jpcrp 標準 member の日本語ラベルを補完（生 `*Member` 表示の誤表示）。
/// v14: 報告セグメント facts の geography コピーをやめ、省略は same_as: segment。
/// v11 のままでは決定論変更後も clean 行が skip される。
public let geographyBreakdownCacheVersion = "breakdown-geography-v14"
/// うち / タグ付き合計列の subtotal 化は targeted `--codes`（対象行削除）で定着。v2 は日経225全件再計算になるため上げない。
/// v2: ingest 時に jpcrp 標準 member の日本語ラベルを補完（生 `*Member` 表示の誤表示）。
public let employeesBreakdownCacheVersion = "breakdown-employees-v2"
/// 本文の当期総額、タグ付き行の不足分、研究開発費の外の金額を本文から足す処理は非破壊。
/// 既存行は行削除または `--codes` で再計算する。分母を製造費用込みの注記へ替えるのも同じ。
public let researchAndDevelopmentBreakdownCacheVersion = "breakdown-research-and-development-v2"
/// v2: 期末 `amount` だけのセグメント内訳。
/// v3: 名前付きセル opening / closing / amortization / impairment。旧 amount 行は比較不能。
public let goodwillBreakdownCacheVersion = "breakdown-goodwill-v3"
/// v2: 分母を segment+reconciling に固定（表小計の閾値切替を廃止）。
/// v3: 連結の無 dimension EntityTotal があるとき分母を連結 BS 計上額に固定。差額表と segment の同額 reconciling を dedupe。
/// v4: ingest 時に jpcrp 標準 member の日本語ラベルを補完（生 `*Member` 表示の誤表示）。
public let segmentAssetsBreakdownCacheVersion = "breakdown-segment-assets-v4"
public let goodwillAmortizationBreakdownCacheVersion = "breakdown-goodwill-amortization-v3"
public let equityMethodInvestmentsBreakdownCacheVersion = "breakdown-equity-method-investments-v3"
/// 旧 4 軸の最終スタンプ。公開軸ではなくなったため上げない。配信は止める。
public let capitalExpendituresBreakdownCacheVersion = "breakdown-capital-expenditures-v3"
public let capitalExpendituresOverviewBreakdownCacheVersion = "breakdown-capital-expenditures-overview-v3"
public let noncurrentAssetAdditionsBreakdownCacheVersion = "breakdown-noncurrent-asset-additions-v3"
/// 設備投資マトリクス。破壊的な新軸のため v1 から。
public let capexBreakdownCacheVersion = "breakdown-capex-v1"
/// 有利子負債。新軸のため v1 から。
public let interestBearingDebtBreakdownCacheVersion = "breakdown-interest-bearing-debt-v2"
/// 資産の種類別。新軸のため v1 から。
public let propertyPlantEquipmentBreakdownCacheVersion = "breakdown-property-plant-equipment-v1"
public let goodwillAndIntangiblesBreakdownCacheVersion = "breakdown-goodwill-and-intangibles-v1"
/// 固定資産の種類別（旧2軸の統合と日本基準 BS への拡張）。新軸のため v1 から。
public let fixedAssetsBreakdownCacheVersion = "breakdown-fixed-assets-v1"

/// 軸に対応する現行 cache_version 文字列。未知の軸は product_service 扱い（安全側に決定的バンプ対象へ）。
public func breakdownCacheVersion(forAxis axis: String) -> String {
    switch axis {
    case breakdownAxisSegment: return segmentBreakdownCacheVersion
    case breakdownAxisGeography: return geographyBreakdownCacheVersion
    case breakdownAxisEmployees: return employeesBreakdownCacheVersion
    case breakdownAxisResearchAndDevelopment: return researchAndDevelopmentBreakdownCacheVersion
    case breakdownAxisGoodwill: return goodwillBreakdownCacheVersion
    case breakdownAxisCapex: return capexBreakdownCacheVersion
    case breakdownAxisGoodwillAmortization: return goodwillAmortizationBreakdownCacheVersion
    case breakdownAxisEquityMethodInvestments: return equityMethodInvestmentsBreakdownCacheVersion
    case breakdownAxisInterestBearingDebt: return interestBearingDebtBreakdownCacheVersion
    case breakdownAxisPropertyPlantEquipment: return propertyPlantEquipmentBreakdownCacheVersion
    case breakdownAxisGoodwillAndIntangibles: return goodwillAndIntangiblesBreakdownCacheVersion
    case breakdownAxisFixedAssets: return fixedAssetsBreakdownCacheVersion
    default: return productServiceBreakdownCacheVersion
    }
}

/// product_service 軸は `BusinessBreakdownResolver` が、geography 軸は呼び出し側が
/// `GeographyBreakdownLLMNormalizer`（html_table）または xbrl_facts 経路（`BreakdownNormalizer`）で
/// 解決した経路。監査・再計算方針の判断に使う。決定論・LLM とも `cache_version` バンプで
/// 再計算する（clean な `segment_info_llm` がバンプを無視すると誤 profit が残る）。
/// `.notFound` は行を作らない方針のため、この文字列が DB に書かれることはない
/// （欠ける軸は出さない）。
public let breakdownSourceXbrlFacts = "xbrl_facts"
/// 関連情報がセグメント情報と同一のため省略。値は持たず `same_as` だけを残す。
public let breakdownSourceSameAs = "same_as"
/// 積み上げセグメント損益表の決定論寄せ（`StackedSegmentPnLNormalizer`）。
public let breakdownSourceStackedSegmentPnL = "stacked_segment_pnl"
public let breakdownSourceRevenueRecognitionLLM = "revenue_recognition_llm"
public let breakdownSourceSegmentInfoLLM = "segment_info_llm"
/// geography 軸を `GeographyBreakdownLLMNormalizer`（html_table）経由で解決した行の source。
public let breakdownSourceGeographyLLM = "geography_llm"
/// product_service 軸の内訳が解決できなかった（E/F/unknown）ことを表す行の source（issue #132）。
/// `BreakdownExtractor.classifyNotApplicableReason` による決定的判定のため、xbrl_facts と同様
/// `cache_version` 世代でゲートする（`isVersionGatedBreakdownSource` 参照）。
public let breakdownSourceNotApplicable = "not_applicable"
/// 数値タグも該当表も無く、設備投資等の概要本文から当期の会社全体の総額だけを採用した行。
/// Jev は文の Role だけを返し、金額はコードが円へ換算する。公開面は研究開発費本文総額と同じ。
public let breakdownSourceCapexProse = "capex_prose"
/// 本文総額の分母出所。数値 fact のタグが無いときの sentinel。
public let breakdownDenominatorTagCapexProse = "capex_prose"
/// セグメントへ配分できない、またはセグメント別の記載をしないため総額のみ、という開示。
/// `not_applicable_reason` にはしない。404 にすると総額が消える。
public let breakdownWarningNotAllocatableToSegments = "not_allocatable_to_segments"
/// 専用タグは単一セグメントと書くが、当期の報告セグメント売上 member が 2 以上ある。
/// タグは信じず当期 facts / 表経路で内訳を残し、`needs_review` を立てる。
public let breakdownWarningSingleSegmentTagDisagreesWithCurrentYearReportableSegments =
    "single_segment_tag_disagrees_with_current_year_reportable_segments"
public let breakdownWarningCapexProseRemainder = "capex_prose_remainder"
public let breakdownWarningCapexProseExclusion = "capex_prose_exclusion"
/// interest_bearing_debt: 行合計が BS 分母の 95–105% 帯の外。`needs_review` とセット（公開しない）。
public let breakdownWarningIBDCoverageOutOfBand = "interest_bearing_debt_coverage_out_of_band"
/// interest_bearing_debt: BS 分母が取れず coverage を検算できない。`needs_review` とセット。
public let breakdownWarningIBDCoverageUnavailable = "interest_bearing_debt_coverage_unavailable"
/// interest_bearing_debt: 分類未解決の候補行がある（分母が不完全な可能性）。`needs_review` とセット。
public let breakdownWarningIBDRowUnclassified = "interest_bearing_debt_row_unclassified"
/// interest_bearing_debt: 明細表の行の親になる BS 科目が2行以上あり決められない（needs_review）。
public let breakdownWarningIBDNestingParentUnresolved = "interest_bearing_debt_nesting_parent_unresolved"
/// interest_bearing_debt: 明細表とリース注記の近似重複を解決できなかった。明細表側を採用。
public let breakdownWarningIBDNearDuplicateUnresolved = "interest_bearing_debt_near_duplicate_unresolved"
/// interest_bearing_debt: 明細表候補が coverage 帯の外のため棄却し、BS 科目行を使った。
public let breakdownWarningIBDScheduleRejected = "borrowings_schedule_outside_coverage_band"
/// interest_bearing_debt: 明細表とリース注記のリース額が帯の外で食い違う。明細表側を採用。
/// `needs_review` とセット（公開しない）。
public let breakdownWarningIBDLeaseSourcesDiffer = "interest_bearing_debt_lease_sources_differ"
/// interest_bearing_debt: BS にリース科目が無く、分母のリース部分をリース注記または明細表から
/// 足している。注記・明細表の行を分母に使う自己参照なので、coverage は完全な外部検算ではない。
/// `needs_review` にはしない（帯判定は別）。
public let breakdownWarningIBDLeaseDenominatorFromNotes =
    "interest_bearing_debt_lease_denominator_from_notes"

/// property_plant_equipment / goodwill_and_intangibles: 合計の科目が区分行の和と合わず行に残った。
/// `needs_review` とセット（公開しない）。
public let breakdownWarningAssetCategoryTotalUnmatched = "asset_category_total_unmatched"
/// property_plant_equipment / goodwill_and_intangibles: 小計の内訳にさらに小計がある。
/// `category_group` 1段では親を示せないので `needs_review` とセット（公開しない）。
public let breakdownWarningAssetCategoryNestedSubtotal = "asset_category_nested_subtotal"
/// property_plant_equipment / goodwill_and_intangibles: 集約科目でない行が直前の行の和に丸め差つきで一致して
/// 小計（または合計）になり、集約科目の合計行で確かめられない（偶然の近似を否定できない）。`needs_review` とセット（公開しない）。
public let breakdownWarningAssetCategorySubtotalUnverified = "asset_category_subtotal_unverified"

/// 公開 serving が needs_review の格納行を出さないときの 404 reason。
/// interest_bearing_debt 軸だけ。行は version-servable だが公開保留。未算出（reason 無し 404）とは区別する。
public let breakdownWithheldNeedsReview = "needs_review"

/// interest_bearing_debt の Jev 再試行の上限（初回取り込みの後に何回まで聞き直すか）。
/// Jev が確率 0.9 未満で答え続ける行を毎回の ingest で聞き続けないため。
public let ibdJevRetryMaxAttempts = 3

/// 再試行回数を `llm_audit.jev.sentences` に残す接頭辞（列・公開キーは増やさない）。
public let ibdJevRetryAttemptSentencePrefix = "jev_retry_attempt="

/// 格納済み行の再試行回数（記録が無ければ 0）。
public func ibdJevRetryAttempts(_ audit: LLMBreakdownAuditPayload?) -> Int {
    (audit?.jev?.sentences ?? []).compactMap { sentence -> Int? in
        guard sentence.hasPrefix(ibdJevRetryAttemptSentencePrefix) else { return nil }
        return Int(sentence.dropFirst(ibdJevRetryAttemptSentencePrefix.count))
    }.max() ?? 0
}

/// 再試行で得た監査に回数を記す。jev が無い監査はそのまま。
public func stampingIBDJevRetryAttempt(
    _ audit: LLMBreakdownAuditPayload?, attempt: Int
) -> LLMBreakdownAuditPayload? {
    guard attempt > 0, let audit, var jev = audit.jev else { return audit }
    jev.sentences.removeAll { $0.hasPrefix(ibdJevRetryAttemptSentencePrefix) }
    jev.sentences.append("\(ibdJevRetryAttemptSentencePrefix)\(attempt)")
    return audit.replacingJev(jev)
}

/// interest_bearing_debt の現行版行を再試行するか。Jev が分類または近似重複で止まったときだけ、
/// かつ再試行回数が `ibdJevRetryMaxAttempts` 未満のとき。
/// source は xbrl_facts（version-gated）なので、これ以外の needs_review（coverage 帯外など）は
/// 同じ入力では結果が変わらず、再試行しない。
public func isJevRetryableBreakdown(
    axis: String, needsReview: Bool, warnings: [String], attempts: Int = 0
) -> Bool {
    axis == breakdownAxisInterestBearingDebt
        && needsReview
        && attempts < ibdJevRetryMaxAttempts
        && warnings.contains {
            $0 == breakdownWarningIBDRowUnclassified
                || $0 == breakdownWarningIBDNearDuplicateUnresolved
        }
}

/// product_service breakdown が解決できなかった理由（issue #130、E/F判定の検知結果明示化）。
/// `BreakdownExtractor.BusinessBreakdownNotApplicableReason`（internal 型）の rawValue と揃える
/// 公開文字列定数（`breakdownSource*` と同じ「internal enum ⇔ public 文字列定数」パターン）。
/// `CompanyBreakdown.notApplicableReason` に永続化され、REST/MCP の 404 応答へ反映される（issue #132）。
/// E: 報告セグメントが地域別のみで、product_service 軸への swap（収益認識注記等）が見つからなかった。
public let breakdownNotApplicableGeographyOnly = "geography_only"
/// F: 単一セグメントのため報告セグメント開示自体が省略されていた
/// （`DescriptionOfFactThatCompanysBusinessComprisesSingleSegment` タグで確認）。
public let breakdownNotApplicableSingleSegmentDisclosed = "single_segment_disclosed"
/// 上記いずれにも該当しない・原因未特定（要調査）。ingest 側は `needsReview=true` で保存する。
/// 決定論（`not_applicable`）なので通常巡回では再計算せず、分類ロジック改善後は
/// `cache_version` バンプ（または行削除）で再分類する。
public let breakdownNotApplicableUnknown = "unknown"
/// geography 軸: 地域注記自体が無い（`BreakdownExtractor.extractGeographyInfo` の
/// `method == "not_found"`）。正当欠測として `needsReview=false` で永続化し、無駄な再 LLM を止める
/// （product_service の E/F と同型の決定的 not_applicable。REST/MCP の geography 公開は別途）。
public let breakdownNotApplicableNotFound = "not_found"
/// geography 軸: 地域ごとの情報を「本邦の外部顧客への売上高が連結売上高の90％を超えるため」省略している
/// （国内中心）。関連情報・セグメント注記の地の文から決定論で判定する（`BreakdownExtractor.classifyGeographyOmission`）。
public let breakdownNotApplicableDomesticDominant90pct = "domestic_dominant_90pct"
/// geography 軸: 本邦以外の外部顧客への売上高が無い（国内のみ）。判定は上と同じ。
public let breakdownNotApplicableNoOverseasSales = "no_overseas_sales"
/// geography 軸: 顧客の地域別に売上・収益を把握することが困難なため、地域ごとの記載をしていない
/// （銀行。8304 あおぞら銀行「顧客の地域別に把握することが困難なため、地域毎の経常収益は記載しておりません」）。
public let breakdownNotApplicableRegionNotDisclosed = "region_not_disclosed"
/// geography 軸: 売上高の一国に係る金額が連結売上高の10%を超える国がないため、国別・地域別の記載を省略している
/// （1952・3627）。国内の割合は述べないので、国内90%超にも海外売上なしにもしない。
public let breakdownNotApplicableNoCountryOver10pct = "no_country_over_10pct"

/// not_applicable 行のうち、決定的判定のため `needs_review=false` にする reason か。
/// E/F（product_service）と geography の正当欠測（`not_found` / `domestic_dominant_90pct` / `no_overseas_sales` / `region_not_disclosed` / `no_country_over_10pct`）が該当。`unknown` は
/// `needs_review=true` で残すが、決定論のため再計算は `cache_version` バンプ（または行削除）。
/// LLM 失敗の `needs_review=true` だけが通常巡回の再処理キューに載る。
public func isDeterministicBreakdownNotApplicableReason(_ reason: String) -> Bool {
    reason == breakdownNotApplicableGeographyOnly
        || reason == breakdownNotApplicableSingleSegmentDisclosed
        || reason == breakdownNotApplicableNotFound
        || reason == breakdownNotApplicableDomesticDominant90pct
        || reason == breakdownNotApplicableNoOverseasSales
        || reason == breakdownNotApplicableRegionNotDisclosed
        || reason == breakdownNotApplicableNoCountryOver10pct
}

/// breakdown read（REST/MCP）が適用する最低スキーマバージョン番号（軸別 `…-vN` の N）。
/// **明示指定**。決定論・LLM とも `isServableBreakdown` でこの床を見る（パース不能な
/// cache_version は非 servable）。不変条件: 各軸の床 ≤ その軸の現行 `…-vN` の N。
/// product_service は v2 でも床を 1 のまま据え置く。旧 v1 行は再 ingest で v2 に置き換わるまで配信を続ける
/// （床を上げると既定軸の breakdown が全銘柄で 404 になるため）。
public let productServiceBreakdownMinServableVersion = 1
/// v3 未満の flow / 旧セル行は配信しない（再 ingest まで 404）。
public let segmentBreakdownMinServableVersion = 3
public let geographyBreakdownMinServableVersion = 1
public let employeesBreakdownMinServableVersion = 1
public let researchAndDevelopmentBreakdownMinServableVersion = 1
/// v3 未満の amount 専用行は配信しない（再 ingest まで 404）。
public let goodwillBreakdownMinServableVersion = 3
public let segmentAssetsBreakdownMinServableVersion = 1
public let goodwillAmortizationBreakdownMinServableVersion = 1
public let equityMethodInvestmentsBreakdownMinServableVersion = 1
public let capitalExpendituresBreakdownMinServableVersion = 1
public let capitalExpendituresOverviewBreakdownMinServableVersion = 1
public let noncurrentAssetAdditionsBreakdownMinServableVersion = 1
public let capexBreakdownMinServableVersion = 1
public let interestBearingDebtBreakdownMinServableVersion = 1
public let propertyPlantEquipmentBreakdownMinServableVersion = 1
public let goodwillAndIntangiblesBreakdownMinServableVersion = 1
public let fixedAssetsBreakdownMinServableVersion = 1

/// 軸に対応する read 床。未知の軸は product_service 床。
public func breakdownMinServableVersion(forAxis axis: String) -> Int {
    switch axis {
    case breakdownAxisSegment: return segmentBreakdownMinServableVersion
    case breakdownAxisGeography: return geographyBreakdownMinServableVersion
    case breakdownAxisEmployees: return employeesBreakdownMinServableVersion
    case breakdownAxisResearchAndDevelopment: return researchAndDevelopmentBreakdownMinServableVersion
    case breakdownAxisGoodwill: return goodwillBreakdownMinServableVersion
    case breakdownAxisCapex: return capexBreakdownMinServableVersion
    case breakdownAxisGoodwillAmortization: return goodwillAmortizationBreakdownMinServableVersion
    case breakdownAxisEquityMethodInvestments: return equityMethodInvestmentsBreakdownMinServableVersion
    case breakdownAxisInterestBearingDebt: return interestBearingDebtBreakdownMinServableVersion
    case breakdownAxisPropertyPlantEquipment: return propertyPlantEquipmentBreakdownMinServableVersion
    case breakdownAxisGoodwillAndIntangibles: return goodwillAndIntangiblesBreakdownMinServableVersion
    case breakdownAxisFixedAssets: return fixedAssetsBreakdownMinServableVersion
    default: return productServiceBreakdownMinServableVersion
    }
}

/// `breakdown-product_service-vN` / `breakdown-geography-vN` / `breakdown-employees-vN` /
/// `breakdown-research-and-development-vN` / `breakdown-goodwill-vN` / 旧 `breakdown-vN` から世代番号 N を取り出す。
/// パース不能なら nil（非 servable 扱い）。
public func breakdownCacheVersionNumber(_ version: String) -> Int? {
    let prefixes = [
        "breakdown-product_service-v", "breakdown-business-v", "breakdown-segment-v",
        "breakdown-geography-v",
        "breakdown-employees-v",
        "breakdown-research-and-development-v", "breakdown-goodwill-v",
        "breakdown-segment-assets-v",
        "breakdown-goodwill-amortization-v",
        "breakdown-equity-method-investments-v", "breakdown-capital-expenditures-v",
        "breakdown-capital-expenditures-overview-v", "breakdown-noncurrent-asset-additions-v",
        "breakdown-capex-v",
        "breakdown-interest-bearing-debt-v",
        "breakdown-property-plant-equipment-v", "breakdown-goodwill-and-intangibles-v",
        "breakdown-fixed-assets-v",
        "breakdown-v",
    ]
    for prefix in prefixes where version.hasPrefix(prefix) {
        let suffix = version.dropFirst(prefix.count)
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber), let n = Int(suffix) else { return nil }
        return n
    }
    return nil
}

/// `cache_version` 世代で再計算・read 可否を判定すべき source か。
/// 決定論（xbrl_facts / stacked_segment_pnl / not_applicable）に加え、LLM 経由
/// （segment_info_llm / revenue_recognition_llm / geography_llm）と
/// 研究開発費の本文総額（research_and_development_prose）と設備投資本文総額
/// （capex_prose）を含める。
/// clean な LLM 行がバンプを無視すると誤った profit が再 ingest でも残るため
/// （`isServableBreakdown` / 内訳取り込み ingest の staleness 判定で共用）。
/// 本文総額は `isLLMBreakdownSource` に入れない。`needs_review` だけでは再試行しない。
public func isVersionGatedBreakdownSource(_ source: String) -> Bool {
    source == breakdownSourceXbrlFacts
        || source == breakdownSourceStackedSegmentPnL
        || source == breakdownSourceSameAs
        || source == breakdownSourceNotApplicable
        || source == breakdownSourceCapexProse
        || isLLMBreakdownSource(source)
}

/// LLM 経由の breakdown source か。version gate に加え、現行版でも `needs_review=true`
/// なら再試行する（決定論の needs_review だけでは再試行しない方針と非対称）。
public func isLLMBreakdownSource(_ source: String) -> Bool {
    source == breakdownSourceSegmentInfoLLM
        || source == breakdownSourceRevenueRecognitionLLM
        || source == breakdownSourceGeographyLLM
}

/// LLM 正規化が表の単位（百万円 / 千円）を確定できなかったときの `warnings` フラグ。
/// 千円表が 1000 倍誤って公開される実害の印。抽出側の文字列と一致させる。
public let breakdownWarningLLMUnitUnresolved = "llm_unit_unresolved"

/// 収益分解の公開面: 単一行の表、または明細合計 0 は出さない（6620 付随収入だけ / 0 円）。
public func isPubliclyInsufficientRevenueRecognition(
    segmentCount: Int, emittedSum: Double
) -> Bool {
    segmentCount <= 1 || emittedSum == 0
}

/// 公開 REST / MCP（iOS Breakdown の backing）が当該格納行を出してよいか。
/// `needs_review` または `llm_unit_unresolved` の行は出さない（千円単位の 1000 倍誤りの stopgap。
/// fail closed）。XBRL（`xbrl_facts` / `stacked_segment_pnl`）と `not_applicable`（'none'）、
/// 研究開発費の本文総額（`research_and_development_prose`）と設備投資本文総額
/// （`capex_prose`）はフラグがあってもそのまま出す。
/// `not_allocatable_to_segments` は総額行に付く警告であり、404 にしない。
/// ただし訂正 overlay 回帰（`overlay_regression`）はこれらの行も隠す。
/// interest_bearing_debt 軸は `needs_review` の行を xbrl_facts でも出さない（fail closed）。
/// その 404 は未算出ではなく公開 reason `unknown`。内部の保留理由 `breakdownWithheldNeedsReview` は公開しない。
/// `revenue_recognition_llm` は単一行または明細合計 0 も出さない（`rows` を渡したとき。
/// 既に格納された 6620 を ingest 前に隠す）。
/// ingest の `isServableBreakdown` とは独立（格納行は消さない・書き換えない。
/// `cache_version` も上げない）。
public func isPubliclyServableBreakdown(
    source: String, needsReview: Bool, warnings: [String],
    rows: [BreakdownRowPayload]? = nil, axis: String? = nil
) -> Bool {
    if hasOverlayRegressionWarning(warnings) { return false }
    // interest_bearing_debt 軸は needs_review の行を出さない（fail closed。
    // xbrl_facts 系の早期 return より先に判定する）。
    if axis == breakdownAxisInterestBearingDebt, needsReview { return false }
    if source == breakdownSourceXbrlFacts
        || source == breakdownSourceStackedSegmentPnL
        || source == breakdownSourceSameAs
        || source == breakdownSourceNotApplicable
        || source == breakdownSourceCapexProse
    {
        return true
    }
    if needsReview { return false }
    if warnings.contains(breakdownWarningLLMUnitUnresolved) { return false }
    if source == breakdownSourceRevenueRecognitionLLM, let rows {
        let segments = rows.filter { $0.rowKind == "segment" }
        let emitted = segments.reduce(0.0) { $0 + $1.amount }
        if isPubliclyInsufficientRevenueRecognition(
            segmentCount: segments.count, emittedSum: emitted)
        {
            return false
        }
    }
    return true
}

/// 格納行が read 可能か。version-gated な source は cache_version が当該軸の床以上のときのみ。
/// パース不能な cache_version は非 servable（誤った clean LLM 行を古い版のまま出し続けない）。
/// 公開面の `needs_review` /
/// `llm_unit_unresolved` 除外は `isPubliclyServableBreakdown`（この関数は ingest 床専用）。
public func isServableBreakdown(
    source: String, cacheVersion: String, axis: String
) -> Bool {
    guard isVersionGatedBreakdownSource(source) else { return true }
    guard let n = breakdownCacheVersionNumber(cacheVersion) else { return false }
    return n >= breakdownMinServableVersion(forAxis: axis)
}

/// 円金額の JSON 表現。XBRL の tagged 値（基本単位）をそのまま出す。
/// 整数目は Int にして小数点を出さない。百万→円変換時の `.rounded()` はしない。
public func breakdownJSONAmount(_ value: Double) -> Any {
    guard value.isFinite else { return value }
    if value == value.rounded(), value >= Double(Int64.min), value <= Double(Int64.max) {
        return NSNumber(value: Int64(value))
    }
    return value
}

/// XBRL `decimals` 属性。パース不能なら nil。
public func parseXBRLDecimals(_ raw: String?) -> Int? {
    guard let raw else { return nil }
    return Int(raw)
}

/// 丸め許容: `0.5 * 10^(-decimals) * 加算した行数`。decimals が無いときは 0（隠さない）。
public func segmentRoundingTolerance(decimals: Int?, summedRowCount: Int) -> Double {
    guard let decimals, summedRowCount > 0 else { return 0 }
    return 0.5 * pow(10.0, Double(-decimals)) * Double(summedRowCount)
}

/// 丸め幅に収まる差額か。収まる差額は差額行に出さない。
public func isSegmentRoundingGap(gap: Double, decimals: Int?, summedRowCount: Int) -> Bool {
    let tolerance = segmentRoundingTolerance(decimals: decimals, summedRowCount: summedRowCount)
    return tolerance > 0 && abs(gap) <= tolerance
}

/// segment-v3 の指標セル。欠測はキーごと省略（0 は明示証拠があるときだけ）。
/// `value` は tagged 円そのもの。`decimals` は XBRL の開示精度。
public struct BreakdownMetricCellPayload: Codable, Sendable, Equatable {
    public var value: Double
    public var basis: String
    public var source: String
    public var decimals: Int?

    public init(value: Double, basis: String, source: String, decimals: Int? = nil) {
        self.value = value
        self.basis = basis
        self.source = source
        self.decimals = decimals
    }

    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "value": breakdownJSONAmount(value),
            "basis": basis,
            "source": source,
        ]
        if let decimals { object["decimals"] = decimals }
        return object
    }
}

/// 設備投資等の概要のカテゴリ。`unassigned` のとき segment_key は無い。
public struct SegmentOverviewCategoryPayload: Codable, Sendable, Equatable {
    public var label: String
    public var segmentKey: String?
    public var unassigned: Bool
    public var amount: BreakdownMetricCellPayload

    public init(
        label: String, segmentKey: String?, unassigned: Bool, amount: BreakdownMetricCellPayload
    ) {
        self.label = label
        self.segmentKey = segmentKey
        self.unassigned = unassigned
        self.amount = amount
    }

    private enum CodingKeys: String, CodingKey {
        case label, unassigned, amount
        case segmentKey = "segment_key"
    }

    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "label": label,
            "unassigned": unassigned,
            "amount": amount.jsonObject(),
        ]
        if let segmentKey { object[breakdownRowSegmentKeyKey] = segmentKey }
        return object
    }
}

/// 設備投資等の概要。セグメント行とは別ブロック。
public struct SegmentOverviewPayload: Codable, Sendable, Equatable {
    public var total: BreakdownMetricCellPayload?
    public var categories: [SegmentOverviewCategoryPayload]

    public init(total: BreakdownMetricCellPayload?, categories: [SegmentOverviewCategoryPayload]) {
        self.total = total
        self.categories = categories
    }

    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "categories": categories.map { $0.jsonObject() },
        ]
        if let total { object["total"] = total.jsonObject() }
        return object
    }
}

/// capex 軸の指標別分母。開示が無いときは null。
public struct CapexMetricTotalsPayload: Codable, Sendable, Equatable {
    public var denominator: Double
    public var denominatorTag: String
    public var decimals: Int?

    public init(denominator: Double, denominatorTag: String, decimals: Int? = nil) {
        self.denominator = denominator
        self.denominatorTag = denominatorTag
        self.decimals = decimals
    }

    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "denominator": breakdownJSONAmount(denominator),
            "denominator_tag": denominatorTag,
        ]
        if let decimals { object["decimals"] = decimals }
        return object
    }

    /// goodwill 軸のセル分母。`status` で「該当事項なし」の 0 と開示された合計を分ける。
    /// 該当事項なしは格納時の `denominatorTag` が `none_disclosed`。公開形では tag を null にする。
    func goodwillJsonObject() -> [String: Any] {
        if denominatorTag == goodwillCellStatusNoneDisclosed {
            return [
                "status": goodwillCellStatusNoneDisclosed,
                "denominator": denominator,
                "denominator_tag": NSNull(),
            ]
        }
        return [
            "status": goodwillCellStatusDisclosed,
            "denominator": denominator,
            "denominator_tag": denominatorTag,
        ]
    }
}

/// BreakdownRow（内部型）の公開 Codable 写経。
public struct BreakdownRowPayload: Codable, Sendable, Equatable {
    public var labelRaw: String
    // 表示用の解決済みラベル。xbrl_facts 経路は XBRL ラベルリンクベースの日本語ラベル（無ければ
    // labelRaw にフォールバック）、html_table/LLM 経路は元々開示書類のテキストのため labelRaw と同値。
    // 収益分解は DB に label を残さず、読み出し時に category があればそれを、
    // 無ければ category_group をそのまま label にする（括弧連結はしない）。
    public var label: String
    public var amount: Double
    public var profit: Double?
    public var rowKind: String
    /// notes「設備投資等の概要」の設備内容・目的。その他の軸は nil。
    public var description: String?
    /// capex 軸の名前付きセル。他軸は nil。REST では capex だけ出す。
    public var segmentAssets: Double?
    public var flow: Double?
    public var capitalExpendituresOverview: Double?
    /// 収益分解・うち内数の親区分。無い行は nil。
    public var categoryGroup: String?
    /// 収益分解・うち内数の明細。フラット表・加算行は nil。
    public var category: String?
    /// interest_bearing_debt / goodwill 軸の名前付きセル。期首残高（円）。他軸は nil。
    public var opening: Double?
    /// interest_bearing_debt / goodwill 軸の名前付きセル。期末残高（円）。他軸は nil。
    public var closing: Double?
    /// goodwill 軸の名前付きセル。当期償却額（円）。他軸は nil。
    public var amortization: Double?
    /// goodwill 軸の名前付きセル。のれんの減損損失（円）。他軸は nil。
    public var impairment: Double?
    /// interest_bearing_debt 明細行が合計に入るか。合計行・他軸は nil。
    public var inTotal: Bool?
    /// interest_bearing_debt の in_total=false の理由（`ibdExcludedReasons`）。他は nil。
    public var excludedReason: String?
    /// interest_bearing_debt の in_total=false の行の対応行（rows の添字）。他は nil。
    public var pairedRowIndex: Int?
    /// interest_bearing_debt 行の出所（`ibdRowSource*`）。他軸は nil。
    public var debtSource: String?
    /// interest_bearing_debt 行の流動/非流動区分（`ibdMaturity*`）。他軸は nil。
    public var maturityClass: String?
    /// interest_bearing_debt 行の値の出所 XBRL 要素のローカル名（`ibdSourceTagKey`）。
    /// 合計行・コードで足した値・他軸は nil。
    public var sourceTag: String?
    /// `segment` 軸の行: `business` / `geographic`。他軸は nil。
    public var segmentBasis: String?
    /// `segment` 軸の行のセル。持分法で会計処理される投資（円）。他軸は nil。
    public var equityMethodInvestments: Double? = nil
    /// 90%省略の1行など、正確なセグメント合計ではないときの印。他は nil。
    public var disclosureBasis: String?
    /// fixed_assets 軸の行の資産区分（`breakdownAssetClass*`）。他軸は nil。
    public var assetClass: String?
    /// geography 軸の行のセル。地域ごとの有形固定資産／非流動資産（円）。他軸は nil。
    public var assets: Double? = nil
    /// segment-v3 の安定キー。他軸は nil。
    public var segmentKey: String? = nil
    /// XBRL member の接頭辞（jpcrp_cor / 提出者拡張）。txt 行は nil。
    public var prefix: String? = nil
    public var externalSales: BreakdownMetricCellPayload? = nil
    public var profitCell: BreakdownMetricCellPayload? = nil
    public var capitalExpenditures: BreakdownMetricCellPayload? = nil
    public var noncurrentAssetAdditions: BreakdownMetricCellPayload? = nil
    public var segmentAssetsCell: BreakdownMetricCellPayload? = nil
    /// segment 軸の行。この書類の前期列に載る、この書類の区分での前期の外部売上。
    /// 前期の書類が自分の区分で出した値（`externalSales`）とは別。年のつなぎの判定にだけ使う。
    public var priorYearExternalSales: BreakdownMetricCellPayload? = nil

    private enum CodingKeys: String, CodingKey {
        case labelRaw, label, amount, profit, rowKind, description
        case segmentAssets, flow, capitalExpendituresOverview
        case categoryGroup = "category_group"
        case category
        case opening, closing, amortization, impairment
        case inTotal = "in_total"
        case excludedReason = "excluded_reason"
        case pairedRowIndex = "paired_row_index"
        case debtSource = "debt_source"
        case maturityClass = "maturity_class"
        case sourceTag = "source_tag"
        case segmentBasis = "segment_basis"
        case disclosureBasis = "disclosure_basis"
        case equityMethodInvestments = "equity_method_investments"
        case assetClass = "asset_class"
        case assets
        case segmentKey = "segment_key"
        case prefix
        case externalSales = "external_sales"
        case profitCell = "profit_cell"
        case capitalExpenditures = "capital_expenditures"
        case noncurrentAssetAdditions = "noncurrent_asset_additions"
        case segmentAssetsCell = "segment_assets_cell"
        case priorYearExternalSales = "prior_year_external_sales"
    }

    public init(
        labelRaw: String, label: String, amount: Double, profit: Double?, rowKind: String,
        description: String? = nil, segmentAssets: Double? = nil, flow: Double? = nil,
        capitalExpendituresOverview: Double? = nil,
        categoryGroup: String? = nil, category: String? = nil,
        opening: Double? = nil, closing: Double? = nil,
        amortization: Double? = nil, impairment: Double? = nil,
        debtSource: String? = nil, maturityClass: String? = nil,
        inTotal: Bool? = nil, excludedReason: String? = nil, pairedRowIndex: Int? = nil,
        sourceTag: String? = nil, segmentBasis: String? = nil, disclosureBasis: String? = nil,
        assetClass: String? = nil
    ) {
        self.labelRaw = labelRaw
        self.label = label
        self.amount = amount
        self.profit = profit
        self.rowKind = rowKind
        self.description = description
        self.segmentAssets = segmentAssets
        self.flow = flow
        self.capitalExpendituresOverview = capitalExpendituresOverview
        self.categoryGroup = categoryGroup
        self.category = category
        self.opening = opening
        self.closing = closing
        self.amortization = amortization
        self.impairment = impairment
        self.inTotal = inTotal
        self.excludedReason = excludedReason
        self.pairedRowIndex = pairedRowIndex
        self.debtSource = debtSource
        self.maturityClass = maturityClass
        self.sourceTag = sourceTag
        self.segmentBasis = segmentBasis
        self.disclosureBasis = disclosureBasis
        self.assetClass = assetClass
        if let categoryGroup {
            self.label = Self.displayLabel(categoryGroup: categoryGroup, category: category)
        }
    }

    /// 手書き実装（`StatementLine.init(from:)` と同型、`StatementContract.swift` 参照）: `label` を
    /// 非 Optional のまま `decodeIfPresent` で読み、無ければ `labelRaw` にフォールバックする。
    /// `company_breakdowns.payload` は JSON カラムで Fluent が直接デコードするため、`label` 追加前に
    /// 格納された本番行（business/geography 225社分、`label` キーが無い）は合成 `Decodable` では
    /// `keyNotFound` で読み取り自体が失敗し、REST 読み出しも ingest の既存行チェックも共倒れする
    /// （cache_version バンプで再計算される前の行が対象。Opus 監査で発見、2026-08-03）。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        labelRaw = try container.decode(String.self, forKey: .labelRaw)
        categoryGroup = try container.decodeIfPresent(String.self, forKey: .categoryGroup)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        amount = try container.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        profit = try container.decodeIfPresent(Double.self, forKey: .profit)
        rowKind = try container.decode(String.self, forKey: .rowKind)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        segmentAssets = try container.decodeIfPresent(Double.self, forKey: .segmentAssets)
        flow = try container.decodeIfPresent(Double.self, forKey: .flow)
        capitalExpendituresOverview = try container.decodeIfPresent(
            Double.self, forKey: .capitalExpendituresOverview)
        opening = try container.decodeIfPresent(Double.self, forKey: .opening)
        closing = try container.decodeIfPresent(Double.self, forKey: .closing)
        amortization = try container.decodeIfPresent(Double.self, forKey: .amortization)
        impairment = try container.decodeIfPresent(Double.self, forKey: .impairment)
        inTotal = try container.decodeIfPresent(Bool.self, forKey: .inTotal)
        excludedReason = try container.decodeIfPresent(String.self, forKey: .excludedReason)
        pairedRowIndex = try container.decodeIfPresent(Int.self, forKey: .pairedRowIndex)
        debtSource = try container.decodeIfPresent(String.self, forKey: .debtSource)
        maturityClass = try container.decodeIfPresent(String.self, forKey: .maturityClass)
        sourceTag = try container.decodeIfPresent(String.self, forKey: .sourceTag)
        segmentBasis = try container.decodeIfPresent(String.self, forKey: .segmentBasis)
        disclosureBasis = try container.decodeIfPresent(String.self, forKey: .disclosureBasis)
        equityMethodInvestments = try container.decodeIfPresent(
            Double.self, forKey: .equityMethodInvestments)
        assetClass = try container.decodeIfPresent(String.self, forKey: .assetClass)
        assets = try container.decodeIfPresent(Double.self, forKey: .assets)
        segmentKey = try container.decodeIfPresent(String.self, forKey: .segmentKey)
        prefix = try container.decodeIfPresent(String.self, forKey: .prefix)
        externalSales = try container.decodeIfPresent(
            BreakdownMetricCellPayload.self, forKey: .externalSales)
        profitCell = try container.decodeIfPresent(
            BreakdownMetricCellPayload.self, forKey: .profitCell)
        capitalExpenditures = try container.decodeIfPresent(
            BreakdownMetricCellPayload.self, forKey: .capitalExpenditures)
        noncurrentAssetAdditions = try container.decodeIfPresent(
            BreakdownMetricCellPayload.self, forKey: .noncurrentAssetAdditions)
        segmentAssetsCell = try container.decodeIfPresent(
            BreakdownMetricCellPayload.self, forKey: .segmentAssetsCell)
        priorYearExternalSales = try container.decodeIfPresent(
            BreakdownMetricCellPayload.self, forKey: .priorYearExternalSales)
        if let categoryGroup {
            label = try container.decodeIfPresent(String.self, forKey: .label)
                ?? Self.displayLabel(categoryGroup: categoryGroup, category: category)
        } else {
            label = try container.decodeIfPresent(String.self, forKey: .label) ?? labelRaw
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(labelRaw, forKey: .labelRaw)
        if categoryGroup == nil {
            try container.encode(label, forKey: .label)
        }
        try container.encode(amount, forKey: .amount)
        try container.encodeIfPresent(profit, forKey: .profit)
        try container.encode(rowKind, forKey: .rowKind)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(segmentAssets, forKey: .segmentAssets)
        try container.encodeIfPresent(flow, forKey: .flow)
        try container.encodeIfPresent(
            capitalExpendituresOverview, forKey: .capitalExpendituresOverview)
        try container.encodeIfPresent(categoryGroup, forKey: .categoryGroup)
        try container.encodeIfPresent(category, forKey: .category)
        try container.encodeIfPresent(opening, forKey: .opening)
        try container.encodeIfPresent(closing, forKey: .closing)
        try container.encodeIfPresent(amortization, forKey: .amortization)
        try container.encodeIfPresent(impairment, forKey: .impairment)
        try container.encodeIfPresent(inTotal, forKey: .inTotal)
        try container.encodeIfPresent(excludedReason, forKey: .excludedReason)
        try container.encodeIfPresent(pairedRowIndex, forKey: .pairedRowIndex)
        try container.encodeIfPresent(debtSource, forKey: .debtSource)
        try container.encodeIfPresent(maturityClass, forKey: .maturityClass)
        try container.encodeIfPresent(sourceTag, forKey: .sourceTag)
        try container.encodeIfPresent(segmentBasis, forKey: .segmentBasis)
        try container.encodeIfPresent(disclosureBasis, forKey: .disclosureBasis)
        try container.encodeIfPresent(equityMethodInvestments, forKey: .equityMethodInvestments)
        try container.encodeIfPresent(assetClass, forKey: .assetClass)
        try container.encodeIfPresent(assets, forKey: .assets)
        try container.encodeIfPresent(segmentKey, forKey: .segmentKey)
        try container.encodeIfPresent(prefix, forKey: .prefix)
        try container.encodeIfPresent(externalSales, forKey: .externalSales)
        try container.encodeIfPresent(profitCell, forKey: .profitCell)
        try container.encodeIfPresent(capitalExpenditures, forKey: .capitalExpenditures)
        try container.encodeIfPresent(noncurrentAssetAdditions, forKey: .noncurrentAssetAdditions)
        try container.encodeIfPresent(segmentAssetsCell, forKey: .segmentAssetsCell)
        try container.encodeIfPresent(priorYearExternalSales, forKey: .priorYearExternalSales)
    }

    public static func displayLabel(categoryGroup: String, category: String?) -> String {
        if let category, !category.isEmpty { return category }
        return categoryGroup
    }
}

/// BreakdownSnapshot（内部型）の公開 Codable 写経。company_breakdowns.payload の中身。
public struct BreakdownSnapshotPayload: Codable, Sendable, Equatable {
    public var axis: String
    public var denominator: Double
    public var denominatorTag: String
    public var rows: [BreakdownRowPayload]
    public var sourceKind: String
    public var needsReview: Bool
    public var warnings: [String]
    /// 関連情報がセグメント情報と同一のため省略。値は `segment`。無いときは nil。
    public var sameAs: String?
    /// 90%省略の1行など。無いときは nil（通常の報告セグメント表）。
    public var disclosureBasis: String?
    /// 従業員結合ができないとき `unavailable`。通常は nil。
    public var employeesJoin: String?
    /// capex 軸だけ。書類単位のフロー指標。無いときは nil。
    public var flowMetric: String?
    public var segmentAssets: CapexMetricTotalsPayload?
    public var flow: CapexMetricTotalsPayload?
    public var capitalExpendituresOverview: CapexMetricTotalsPayload?
    /// goodwill 軸の指標別分母。開示が無いときは null。
    public var opening: CapexMetricTotalsPayload?
    public var closing: CapexMetricTotalsPayload?
    public var amortization: CapexMetricTotalsPayload?
    public var impairment: CapexMetricTotalsPayload?
    /// segment 軸のセル分母。持分法で会計処理される投資。無いときは nil。
    /// segment 軸のセル分母 segment_assets / flow は capex と同じ `segmentAssets` / `flow` を使う。
    public var equityMethodInvestments: CapexMetricTotalsPayload?
    /// fixed_assets 軸の資産区分ごとの合計。区分の開示が無いときは nil。
    public var propertyPlantEquipment: CapexMetricTotalsPayload?
    public var intangibleAssets: CapexMetricTotalsPayload?
    /// geography 軸のセル `assets` の分母（地域資産の合計）。開示が無いときは nil。
    public var assets: CapexMetricTotalsPayload?
    /// geography 軸のセル `assets` の指標（`geographyAssetsMetric*`）。
    public var assetsMetric: String?
    public var capitalExpendituresTotals: CapexMetricTotalsPayload? = nil
    public var noncurrentAssetAdditionsTotals: CapexMetricTotalsPayload? = nil
    public var overview: SegmentOverviewPayload? = nil
    public var salesBasis: String? = nil
    /// `segmentStructureSingle` / `segmentStructureMultiple`。判定できないときは nil。
    public var segmentStructure: String? = nil
    /// 丸め幅に収まった差額（指標キー → 生の差額円）。差額行には出さない。
    public var roundingGaps: [String: Double]? = nil

    public init(
        axis: String, denominator: Double, denominatorTag: String, rows: [BreakdownRowPayload],
        sourceKind: String, needsReview: Bool, warnings: [String],
        sameAs: String? = nil, disclosureBasis: String? = nil, employeesJoin: String? = nil,
        flowMetric: String? = nil, segmentAssets: CapexMetricTotalsPayload? = nil,
        flow: CapexMetricTotalsPayload? = nil,
        capitalExpendituresOverview: CapexMetricTotalsPayload? = nil,
        opening: CapexMetricTotalsPayload? = nil, closing: CapexMetricTotalsPayload? = nil,
        amortization: CapexMetricTotalsPayload? = nil, impairment: CapexMetricTotalsPayload? = nil,
        equityMethodInvestments: CapexMetricTotalsPayload? = nil,
        propertyPlantEquipment: CapexMetricTotalsPayload? = nil,
        intangibleAssets: CapexMetricTotalsPayload? = nil
    ) {
        self.axis = axis
        self.denominator = denominator
        self.denominatorTag = denominatorTag
        self.rows = rows
        self.sourceKind = sourceKind
        self.needsReview = needsReview
        self.warnings = warnings
        self.sameAs = sameAs
        self.disclosureBasis = disclosureBasis
        self.employeesJoin = employeesJoin
        self.flowMetric = flowMetric
        self.segmentAssets = segmentAssets
        self.flow = flow
        self.capitalExpendituresOverview = capitalExpendituresOverview
        self.opening = opening
        self.closing = closing
        self.amortization = amortization
        self.impairment = impairment
        self.equityMethodInvestments = equityMethodInvestments
        self.propertyPlantEquipment = propertyPlantEquipment
        self.intangibleAssets = intangibleAssets
    }
}

/// Jev に一度聞いた Choice。適用しなくても残す。
public struct SegmentNoteJevCallPayload: Codable, Sendable, Equatable {
    public var question: String
    public var options: [String]
    public var selected: String?
    public var probability: Double?
    public var sentences: [String]
    public var applied: Bool

    public init(
        question: String, options: [String], selected: String?, probability: Double?,
        sentences: [String], applied: Bool
    ) {
        self.question = question
        self.options = options
        self.selected = selected
        self.probability = probability
        self.sentences = sentences
        self.applied = applied
    }
}

/// セグメント注記の Jev 判断。`company_breakdowns.llm_audit` の任意フィールド。
/// 列の追加はしない（既存 JSON に無いキーは nil）。
public struct SegmentNoteJevAuditPayload: Codable, Sendable, Equatable {
    public var code: String
    public var docID: String
    public var axis: String
    public var model: String
    public var threshold: Double
    public var applied: Bool
    public var needsReview: Bool
    public var sentences: [String]
    public var calls: [SegmentNoteJevCallPayload]
    /// 製品90％を省略にしなかった理由。公開 reason ではない。無い行は nil。
    public var withheldReason: String?
    /// product_service を専用タグ本文で確定したとき `dedicated_single_segment_tag`。Jev 呼び出しは無い。
    /// 公開 reason ではない。無い行は nil。
    public var decisionSource: String?

    public init(
        code: String, docID: String, axis: String, model: String, threshold: Double,
        applied: Bool, needsReview: Bool, sentences: [String], calls: [SegmentNoteJevCallPayload],
        withheldReason: String? = nil, decisionSource: String? = nil
    ) {
        self.code = code
        self.docID = docID
        self.axis = axis
        self.model = model
        self.threshold = threshold
        self.applied = applied
        self.needsReview = needsReview
        self.sentences = sentences
        self.calls = calls
        self.withheldReason = withheldReason
        self.decisionSource = decisionSource
    }
}

/// LLMBreakdownAudit（内部型）の公開 Codable 写経。LLM 経由の行にのみ添える軽量な監査情報
/// （どの表・期間列・単位・利益開示有無を採用したか）。生レスポンス全文のログ化は別途未着手
/// 。`jev` はセグメント注記の判断を載せたときだけある。
public struct LLMBreakdownAuditPayload: Codable, Sendable, Equatable {
    public var sourceTableIndex: Int?
    public var periodColumn: String?
    public var unit: String
    /// 表がそもそも事業別/製品別の利益情報を含んでいたか。`profit == nil` だけでは
    /// 「未開示（確認済み）」と「見落とし」を区別できないため独立して持つ。
    public var profitDisclosed: Bool
    public var notes: String
    public var jev: SegmentNoteJevAuditPayload?
    /// 収益分解の列選択 Jev。`jev` はセグメント注記判断で上書きされるため別キー。
    public var columnJev: SegmentNoteJevAuditPayload?

    public init(
        sourceTableIndex: Int?, periodColumn: String?, unit: String, profitDisclosed: Bool, notes: String,
        jev: SegmentNoteJevAuditPayload? = nil,
        columnJev: SegmentNoteJevAuditPayload? = nil
    ) {
        self.sourceTableIndex = sourceTableIndex
        self.periodColumn = periodColumn
        self.unit = unit
        self.profitDisclosed = profitDisclosed
        self.notes = notes
        self.jev = jev
        self.columnJev = columnJev
    }

    /// 正規化監査が無いときの Jev だけの行。
    public static func segmentNoteJev(_ jev: SegmentNoteJevAuditPayload) -> LLMBreakdownAuditPayload {
        LLMBreakdownAuditPayload(
            sourceTableIndex: nil, periodColumn: nil, unit: "", profitDisclosed: false, notes: "",
            jev: jev)
    }

    public func replacingJev(_ jev: SegmentNoteJevAuditPayload) -> LLMBreakdownAuditPayload {
        var copy = self
        copy.jev = jev
        return copy
    }

    /// ingest が証券コードを知っているので、空のときだけ埋める。
    public func stamped(code: String) -> LLMBreakdownAuditPayload {
        guard !code.isEmpty else { return self }
        var copy = self
        if var jev = copy.jev, jev.code.isEmpty {
            jev.code = code
            copy.jev = jev
        }
        if var columnJev = copy.columnJev, columnJev.code.isEmpty {
            columnJev.code = code
            copy.columnJev = columnJev
        }
        return copy
    }
}

public extension BreakdownRowPayload {
    /// REST/MCP 応答用 JSON オブジェクト（snake_case キー）。欠損は NSNull（`FinancialsYear` の
    /// delta フィールドと同じ表現方針）。
    func jsonObject() -> [String: Any] {
        let resolvedLabel: String
        if let categoryGroup {
            resolvedLabel = Self.displayLabel(categoryGroup: categoryGroup, category: category)
        } else {
            resolvedLabel = label
        }
        var object: [String: Any] = [
            "label_raw": labelRaw,
            "label": resolvedLabel,
            "amount": breakdownJSONAmount(amount),
            "profit": profit.map(breakdownJSONAmount) ?? NSNull(),
            "row_kind": rowKind,
        ]
        if let segmentKey { object[breakdownRowSegmentKeyKey] = segmentKey }
        if let prefix { object[breakdownRowPrefixKey] = prefix }
        if let categoryGroup {
            object["category_group"] = categoryGroup
            object["category"] = category ?? NSNull()
        }
        // description は Capex Overview 等で値があるときだけ載せる（他軸に null を増やすのを避ける）。
        if let description {
            object["description"] = description
        }
        // 値を読んだ XBRL 要素（資産の種類別の軸）。持たない軸には出さない。
        if let sourceTag {
            object[breakdownRowSourceTagKey] = sourceTag
        }
        if let segmentBasis {
            object[breakdownRowSegmentBasisKey] = segmentBasis
        }
        if let disclosureBasis {
            object[breakdownDisclosureBasisKey] = disclosureBasis
        }
        if let assetClass {
            object[breakdownAssetClassKey] = assetClass
        }
        return object
    }

    /// interest_bearing_debt 軸の行。`amount` / `profit` は出さない（opening/closing が正）。
    /// 欠測セルは null。`source` / `maturity_class` は開示区分をそのまま載せる（計算しない）。
    /// `in_total` / `excluded_reason` / `paired_row_index` は合計に入るかとその理由。
    func interestBearingDebtJsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "label_raw": labelRaw,
            "label": label,
            "row_kind": rowKind,
            ibdCellOpening: opening ?? NSNull(),
            ibdCellClosing: closing ?? NSNull(),
            ibdRowSourceKey: debtSource ?? NSNull(),
            ibdMaturityClassKey: maturityClass ?? NSNull(),
            ibdSourceTagKey: sourceTag ?? NSNull(),
            ibdInTotalKey: inTotal ?? NSNull(),
            ibdExcludedReasonKey: excludedReason ?? NSNull(),
            ibdPairedRowIndexKey: pairedRowIndex ?? NSNull(),
        ]
        // 入れ子（親 BS 科目と内訳）があるときだけ product_service と同じキーを出す
        if let categoryGroup {
            object["category_group"] = categoryGroup
            object["category"] = category ?? NSNull()
        }
        return object
    }

    /// goodwill 軸の行。`amount` / `profit` は出さない（名前付きセルが正）。欠測セルは null。
    /// `in_total` は分母（開示合計）に足し込まれる行か。subtotal だけが false。
    func goodwillJsonObject() -> [String: Any] {
        [
            "label_raw": labelRaw,
            "label": label,
            "row_kind": rowKind,
            "in_total": rowKind != "subtotal",
            goodwillCellOpening: opening ?? NSNull(),
            goodwillCellClosing: closing ?? NSNull(),
            goodwillCellAmortization: amortization ?? NSNull(),
            goodwillCellImpairment: impairment ?? NSNull(),
        ]
    }

    /// capex 軸の行。`amount` は出さない（名前付きセルが正）。欠測セルは null。
    func capexJsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "label_raw": labelRaw,
            "label": label,
            "row_kind": rowKind,
            capexCellSegmentAssets: segmentAssets ?? NSNull(),
            capexCellFlow: flow ?? NSNull(),
            capexCellCapitalExpendituresOverview: capitalExpendituresOverview ?? NSNull(),
        ]
        if let description {
            object["description"] = description
        }
        return object
    }
}

public extension BreakdownSnapshotPayload {
    /// REST/MCP 応答用 JSON オブジェクト（snake_case キー）。
    func jsonObject() -> [String: Any] {
        if axis == breakdownAxisCapex {
            return capexJsonObject()
        }
        if axis == breakdownAxisGoodwill {
            return goodwillJsonObject()
        }
        if axis == breakdownAxisInterestBearingDebt {
            return [
                "axis": axis,
                "denominator": denominator,
                "denominator_tag": denominatorTag,
                "rows": rows.map { $0.interestBearingDebtJsonObject() },
                "source_kind": sourceKind,
                "needs_review": needsReview,
                "warnings": warnings,
            ]
        }
        var object: [String: Any] = [
            "axis": axis,
            "denominator": denominator,
            "denominator_tag": denominatorTag,
            "rows": rows.map { $0.jsonObject() },
            "source_kind": sourceKind,
            "needs_review": needsReview,
            "warnings": warnings,
        ]
        if let sameAs {
            object[breakdownSameAsKey] = sameAs
        }
        if let disclosureBasis {
            object[breakdownDisclosureBasisKey] = disclosureBasis
        }
        if let employeesJoin {
            object[breakdownEmployeesJoinKey] = employeesJoin
        }
        if axis == breakdownAxisSegment {
            addSegmentV3Cells(to: &object)
        }
        if axis == breakdownAxisGeography, let assets {
            // 地域ごとの有形固定資産／非流動資産。開示がある書類だけキーを出し、行に値が無いところは null。
            object[geographyCellAssets] = assets.jsonObject()
            object[geographyAssetsMetricKey] = assetsMetric ?? NSNull()
            if var rowObjects = object["rows"] as? [[String: Any]], rowObjects.count == rows.count {
                for index in rows.indices {
                    rowObjects[index][geographyCellAssets] = rows[index].assets ?? NSNull()
                }
                object["rows"] = rowObjects
            }
        }
        if axis == breakdownAxisFixedAssets {
            // 区分ごとの合計。分母（denominator）は開示された区分合計の和。区分の開示が無ければ null。
            object[breakdownAssetClassPropertyPlantEquipment] = propertyPlantEquipment?.jsonObject() ?? NSNull()
            object[breakdownAssetClassIntangibleAssets] = intangibleAssets?.jsonObject() ?? NSNull()
        }
        return object
    }

    /// segment-v3 の公開形。amount / profit / flow は出さず、セルは開示があるキーだけ。
    /// 欠測はキーごと省略。丸め幅の差額は `rounding_gaps` に生値だけ残し、差額行にはしない。
    private func addSegmentV3Cells(to object: inout [String: Any]) {
        object.removeValue(forKey: "denominator")
        object.removeValue(forKey: "denominator_tag")
        if let salesBasis { object[segmentSalesBasisKey] = salesBasis }
        if let segmentStructure { object[segmentStructureKey] = segmentStructure }
        if let roundingGaps, !roundingGaps.isEmpty {
            object[segmentRoundingGapsKey] = roundingGaps.mapValues(breakdownJSONAmount)
        }
        if let segmentAssets { object[capexCellSegmentAssets] = segmentAssets.jsonObject() }
        if let capitalExpendituresTotals {
            object[segmentCellCapitalExpenditures] = capitalExpendituresTotals.jsonObject()
        }
        if let noncurrentAssetAdditionsTotals {
            object[segmentCellNoncurrentAssetAdditions] = noncurrentAssetAdditionsTotals.jsonObject()
        }
        if let equityMethodInvestments {
            object[segmentCellEquityMethodInvestments] = equityMethodInvestments.jsonObject()
        }
        if let overview { object["overview"] = overview.jsonObject() }
        guard var rowObjects = jsonObjectRows(object["rows"]), rowObjects.count == rows.count
        else { return }
        for index in rows.indices {
            var row = rowObjects[index]
            row.removeValue(forKey: "amount")
            row.removeValue(forKey: "profit")
            let source = rows[index]
            if let key = source.segmentKey { row[breakdownRowSegmentKeyKey] = key }
            if let prefix = source.prefix { row[breakdownRowPrefixKey] = prefix }
            if let cell = source.externalSales { row[segmentCellExternalSales] = cell.jsonObject() }
            if let cell = source.profitCell { row[segmentWaterfallMetricProfit] = cell.jsonObject() }
            if let cell = source.segmentAssetsCell {
                row[capexCellSegmentAssets] = cell.jsonObject()
            }
            if let cell = source.capitalExpenditures {
                row[segmentCellCapitalExpenditures] = cell.jsonObject()
            }
            if let cell = source.noncurrentAssetAdditions {
                row[segmentCellNoncurrentAssetAdditions] = cell.jsonObject()
            }
            if let equity = source.equityMethodInvestments {
                row[segmentCellEquityMethodInvestments] = breakdownJSONAmount(equity)
            }
            rowObjects[index] = row
        }
        object["rows"] = rowObjects
    }

    /// `[String: Any]` に入れた `rows` は `[[String: Any]]` に戻せないことがある。
    private func jsonObjectRows(_ value: Any?) -> [[String: Any]]? {
        if let rows = value as? [[String: Any]] { return rows }
        guard let rows = value as? [Any] else { return nil }
        let mapped = rows.compactMap { $0 as? [String: Any] }
        return mapped.count == rows.count ? mapped : nil
    }

    /// goodwill 軸の公開形。単一 `amount` / 単一 `denominator` は出さない。
    /// 欠測セル・欠測分母は null。分母は開示された合計であり、セグメントの和ではない。
    func goodwillJsonObject() -> [String: Any] {
        [
            "axis": axis,
            goodwillCellOpening: opening?.goodwillJsonObject() ?? NSNull(),
            goodwillCellClosing: closing?.goodwillJsonObject() ?? NSNull(),
            goodwillCellAmortization: amortization?.goodwillJsonObject() ?? NSNull(),
            goodwillCellImpairment: impairment?.goodwillJsonObject() ?? NSNull(),
            "rows": rows.map { $0.goodwillJsonObject() },
            "source_kind": sourceKind,
            "needs_review": needsReview,
            "warnings": warnings,
        ]
    }

    /// capex 軸の公開形。単一 `amount` / 単一 `denominator` は出さない。
    func capexJsonObject() -> [String: Any] {
        [
            "axis": axis,
            "flow_metric": flowMetric ?? NSNull(),
            capexCellSegmentAssets: segmentAssets?.jsonObject() ?? NSNull(),
            capexCellFlow: flow?.jsonObject() ?? NSNull(),
            capexCellCapitalExpendituresOverview: capitalExpendituresOverview?.jsonObject()
                ?? NSNull(),
            "rows": rows.map { $0.capexJsonObject() },
            "source_kind": sourceKind,
            "needs_review": needsReview,
            "warnings": warnings,
        ]
    }
}

public extension LLMBreakdownAuditPayload {
    /// REST/MCP 応答用 JSON オブジェクト（snake_case キー）。欠損は NSNull。
    /// `notes` は「どの表・期間列・単位・転置有無を採用したか」の自由文で、`denominator_tag`が
    /// "income_statement.sales" 以外（例: "llm_table_subtotal"）のときに実際の指標名を知る手がかりになる。
    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "source_table_index": sourceTableIndex ?? NSNull(),
            "period_column": periodColumn ?? NSNull(),
            "unit": unit,
            "profit_disclosed": profitDisclosed,
            "notes": notes,
        ]
        if let jev {
            object["jev"] = jev.jsonObject()
        }
        if let columnJev {
            object["column_jev"] = columnJev.jsonObject()
        }
        return object
    }
}

extension SegmentNoteJevAuditPayload {
    func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "code": code,
            "doc_id": docID,
            "axis": axis,
            "model": model,
            "threshold": threshold,
            "applied": applied,
            "needs_review": needsReview,
            "sentences": sentences,
            "calls": calls.map { $0.jsonObject() },
        ]
        if let withheldReason {
            object["withheld_reason"] = withheldReason
        }
        if let decisionSource {
            object["decision_source"] = decisionSource
        }
        return object
    }
}

extension SegmentNoteJevCallPayload {
    func jsonObject() -> [String: Any] {
        [
            "question": question,
            "options": options,
            "selected": selected ?? NSNull(),
            "probability": probability ?? NSNull(),
            "sentences": sentences,
            "applied": applied,
        ]
    }
}
