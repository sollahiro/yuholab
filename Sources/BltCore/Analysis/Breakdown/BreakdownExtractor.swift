// 連結財務諸表注記からセグメント・地域別情報を抽出する
//
//   extractSegmentInfo()   → 事業別（報告セグメント別）
//   extractGeographyInfo() → 地域別（所在地別）
//
// 優先: XBRLのTextBlock内のHTML表をそのまま構造化
// フォールバック: XBRLのcontextのdimension付きfact

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import SwiftSoup

/// `unitCaption` の由来。公開 payload / LLM prompt には出さない（`toDictionary` 非掲載）。
enum BreakdownUnitCaptionOrigin: Equatable {
    /// 対象表自身のキャプション行・markdown・見出し、または単位スタブ表からの引き継ぎ。
    case table
    /// `detectUnitFromPreceding`（直前の `<table>` より後のノードだけ）。
    case preceding
}

/// `BreakdownTable.period` の由来。公開 payload / LLM prompt には出さない（`toDictionary` 非掲載）。
enum BreakdownPeriodBasis: String, Equatable {
    /// 専用地域・製品 TextBlock の Prior/Current `contextRef`。
    case contextRef
    /// 表の直前キャプション・見出し（同一 TextBlock 内、直前表より後）。
    case caption
    /// グリッド先頭行の期間語・日付。
    case header
    /// 同一レイアウトの隣接2表（先が前期、後が当期）。
    case pair
    /// 手がかりなしの数値表。単独表は当期（前期にはしない）。
    case fallback
}

struct BreakdownTable: Equatable {
    var heading: String
    var markdown: String
    var period: String?  // "当期" | "前期" | "比較"
    /// 注記の単位キャプション（百万円 / 千円 等）。単位専用表は period 候補から落とすが、
    /// このフィールドへ引き継いで LLM プロンプトへ載せる。content_hash には含めない。
    var unitCaption: String? = nil
    /// スケール時に sibling / preceding 借りかを分ける。辞書往復では落とす。
    var unitCaptionOrigin: BreakdownUnitCaptionOrigin? = nil
    /// 期間ラベルの根拠。辞書往復では落とす（公開 REST/MCP の形は変えない）。
    var periodBasis: BreakdownPeriodBasis? = nil
    /// 表の直前キャプション（当連結会計年度（自…至…）等）。Jev の列選択肢に載せる。
    /// content_hash / 公開 payload には含めない。
    var precedingCaption: String? = nil
}

struct BreakdownFact: Equatable {
    var tag: String
    var contextRef: String
    var dimensions: [String: String]
    var value: Double
    var label: String?
    var unitRef: String?
    var decimals: String?
    /// 主 member の XBRL 接頭辞（jpcrp_cor / 提出者拡張）。名前空間 URI は持たない。
    var memberPrefix: String? = nil
}

struct ExtractedBreakdown: Equatable {
    var method: String  // "html_table" | "xbrl_facts" | "not_found"
    var tables: [BreakdownTable]
    var facts: [BreakdownFact]
    /// セグメント注記の表の行名（tag → 行名集合。当期のセグメント member fact の行）。
    /// `BreakdownNormalizer.segmentProfitTag` が会社定義のセグメント利益の行を知るために使う。
    /// 事業セグメント（xbrl_facts）だけで埋める。辞書往復・公開 payload には含めない。
    var rowLabelsByTag: [String: Set<String>] = [:]

    /// JSONSerialization 互換の辞書に変換する（Python 出力と同じキー構造）。
    func toDictionary() -> [String: Any] {
        let tablesArr: [[String: Any]] = tables.map { t in
            var d: [String: Any] = ["heading": t.heading, "markdown": t.markdown]
            if let p = t.period { d["period"] = p }
            if let u = t.unitCaption { d["unitCaption"] = u }
            return d
        }
        let factsArr: [[String: Any]] = facts.map { f in
            var d: [String: Any] = [
                "tag": f.tag,
                "contextRef": f.contextRef,
                "dimensions": f.dimensions,
                "value": f.value,
            ]
            if let l = f.label { d["label"] = l }
            if let u = f.unitRef { d["unitRef"] = u }
            if let dec = f.decimals { d["decimals"] = dec }
            if let prefix = f.memberPrefix { d["member_prefix"] = prefix }
            return d
        }
        return ["method": method, "tables": tablesArr, "facts": factsArr]
    }
}

extension ExtractedBreakdown {
    /// toDictionary() の逆変換。
    init(dictionary: [String: Any]) {
        method = dictionary["method"] as? String ?? "not_found"
        tables = (dictionary["tables"] as? [[String: Any]] ?? []).map { t in
            BreakdownTable(
                heading: t["heading"] as? String ?? "",
                markdown: t["markdown"] as? String ?? "",
                period: t["period"] as? String,
                unitCaption: t["unitCaption"] as? String
            )
        }
        facts = (dictionary["facts"] as? [[String: Any]] ?? []).map { f in
            BreakdownFact(
                tag: f["tag"] as? String ?? "",
                contextRef: f["contextRef"] as? String ?? "",
                dimensions: f["dimensions"] as? [String: String] ?? [:],
                value: f["value"] as? Double ?? 0,
                label: f["label"] as? String,
                unitRef: f["unitRef"] as? String,
                decimals: f["decimals"] as? String
            )
        }
    }
}

/// business breakdown が解決できなかった理由（診断用、issue #130）。
/// rawValue は `breakdownNotApplicable*`（`Models/BreakdownContract.swift`、公開文字列定数）と揃える
/// （`BusinessBreakdownSource` と `breakdownSource*` の関係と同じパターン）。
enum BusinessBreakdownNotApplicableReason: String, Equatable {
    /// E: 報告セグメントが地域別のみで、product_service 軸への swap が見つからなかった（良品計画型）。
    /// マツダは地域別セグメントを持つが、単一セグメント開示省略の文言（F）も併せ持つため
    /// singleSegmentDisclosed が優先される（2026-07-26、資生堂型対応）。
    case geographyOnly = "geography_only"
    /// F: 単一セグメントのため報告セグメント開示自体が省略されていた。
    case singleSegmentDisclosed = "single_segment_disclosed"
    /// 上記いずれにも該当しない・原因未特定（要調査）。
    case unknown
}

enum BreakdownExtractor {

    /// 長い語を先に見る（「当年度」が「当連結会計年度」に誤って乗らないよう、contains は語ごとに独立）。
    private static let currentPeriodKeywords = ["当連結会計年度", "当事業年度", "当年度", "当期"]
    private static let priorPeriodKeywords = ["前連結会計年度", "前事業年度", "前年度", "前期"]
    private static let periodCaptionMaxLength = 160
    private static let currentYearEndDatePattern = try! NSRegularExpression(
        pattern: #"id\s*=\s*[\"']CurrentYearDuration[\"'][\s\S]{0,2500}?<xbrli:endDate>([0-9]{4}-[0-9]{2}-[0-9]{2})</xbrli:endDate>"#
    )
    private static let japaneseDateRangePattern = try! NSRegularExpression(
        pattern: #"自\s*([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日\s*至\s*([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日"#
    )
    private static let fiscalYearLabelOnlyPattern = try! NSRegularExpression(
        pattern: #"(?<![0-9])([0-9]{4})年度"#
    )
    /// IFRS 初度適用の「移行日(2023年４月１日)」。
    private static let ikoubiDatePattern = try! NSRegularExpression(
        pattern: #"移行日\s*[（(]?\s*([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日"#
    )
    /// 「２．地域ごとの情報」「(1)売上高」「３　主要な顧客」など期間見出し下の細目。
    private static let subsectionMarkerPattern = try! NSRegularExpression(
        pattern: #"^(?:[\(（][0-9]+[\)）]|[0-9]+[\.．、)）\s])"#
    )

    // MARK: - 公開 API

    /// 収益認識関係注記の見出し文字列。`extractRevenueRecognitionInfo` の dedicatedHeading と
    /// `specialSectionTitles` の双方、および `BusinessBreakdownResolver` の見出し判定
    /// （swap 済み segments かどうかの振り分け）が同じ文字列を参照する単一の真実源。
    static let revenueRecognitionHeading = "収益認識関係"

    /// 特殊セクションの表示タイトル。
    static let specialSectionTitles: [String: String] = [
        "segments": "セグメント情報",
        "geography": "地域別情報",
        "revenue_recognition": revenueRecognitionHeading,
    ]

    /// 特殊セクション名に対応する抽出を実行する。未対応の名前は nil。
    static func extractSpecialSection(_ section: String, xbrlDir: URL) -> ExtractedBreakdown? {
        switch section {
        case "segments": return extractSegmentInfo(xbrlDir: xbrlDir)
        case "geography": return extractGeographyInfo(xbrlDir: xbrlDir)
        case "revenue_recognition": return extractRevenueRecognitionInfo(xbrlDir: xbrlDir)
        default: return nil
        }
    }

    /// 製品・サービス別テキストブロックの表示見出し（あおぞら銀行「サービス毎の情報」等）。
    /// `SegmentInfoLLMNormalizer` に回す（収益認識見出しには揃えない）。
    static let productOrServiceHeading = "製品・サービス別情報"

    /// 前期だけの製品・サービス別表（当期は「90％超で省略」）。単一セグメントの専用タグを止めない
    /// （4167 S100OFB9）。
    static func isPriorOnlyProductOrServiceTable(_ table: BreakdownTable) -> Bool {
        table.heading == productOrServiceHeading && table.period == "前期"
            && !htmlTableHasCurrentPeriodRow(table)
    }

    /// 連結財務諸表注記から事業別（報告セグメント別）情報を抽出する。
    ///
    /// 報告セグメント（xbrl_facts 経路）のメンバーが全て地域名の場合（オークマ型:
    /// docs/breakdown.md 学び10）、その内容は「事業別」ではなく
    /// 「地域別」であるため、収益認識関係注記（`extractRevenueRecognitionInfo`）に本当の
    /// 事業別（製品別）データがあればそちらを優先する。見つからない場合は元の地域別
    /// xbrl_facts をそのまま返す（未検証企業での誤判定時に表示が消える regression を避けるため）。
    ///
    /// 単一セグメントで報告セグメント開示が省略される場合（東京エレクトロン型）も
    /// `not_found` のままでは製品別が取れないため、収益認識関係注記に製品・サービス別の
    /// 分解表があればそちらへフォールバックする。
    ///
    /// 三菱商事型: セグメント注記は売上総利益・資産のみで、事業別の「顧客との契約から認識した収益」
    /// が IFRS Revenue2 注記側にある → 売上相当行が無いセグメント表なら収益認識へ swap。
    /// あおぞら銀行型: `InformationForEachProductOrServiceTextBlock`（サービス毎の経常収益）を
    /// セグメント表の前に結合し、後段 LLM が選べるようにする。
    static func extractSegmentInfo(xbrlDir: URL) -> ExtractedBreakdown {
        var tables = extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: Xbrl.businessSegmentTextBlockTags,
            mixedTags: Xbrl.businessSegmentMixedTextBlockTags,
            dedicatedHeading: "セグメント情報",
            mixedKeywords: Xbrl.businessSegmentHeadingKeywords,
            mixedHeadingExclusionKeywords: Xbrl.businessSegmentHeadingExclusionKeywords,
            // US-GAAP 巨大注記内のクロスリファレンス文・基準書名引用（「…」内）や句点付き
            // 散文を見出しと誤認しない（富士フイルム S100W3XJ）。「〜は以下のとおりです。」等の
            // 表導入文は残す（オリックス S100YG5L）。geography は散文見出しに依存するため
            // opt-in は business のみ。
            mixedHeadingLikeOnly: true
        )
        // US-GAAP 注記23 型（野村）:「23　セグメントおよび地域別情報：」の下に
        // 「［事業別セグメント］」「［地域別情報］」が並び、既定キーワード（セグメント情報 等）に
        // 当たる見出しが無い。既定で1表も取れないときだけ、US-GAAP 注記ブロックに限り
        // 注記23 型の見出しを順に試す（他社の既存抽出・golden を変えない）。
        if tables.isEmpty {
            for keyword in Xbrl.usgaapNote23BusinessSegmentHeadingKeywords {
                let fallback = extractFromTextBlocks(
                    xbrlDir: xbrlDir,
                    dedicatedTags: [],
                    mixedTags: Xbrl.businessSegmentMixedTextBlockTags,
                    dedicatedHeading: "セグメント情報",
                    mixedKeywords: [keyword],
                    mixedHeadingLikeOnly: true
                )
                if !fallback.isEmpty {
                    tables = fallback
                    break
                }
            }
        }
        let productOrServiceTables = extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: Xbrl.productOrServiceTextBlockTags,
            mixedTags: [],
            dedicatedHeading: productOrServiceHeading,
            mixedKeywords: []
        )
        // サービス毎・製品別を先頭に置き、報告セグメントの粗利/利益表より優先して LLM に見せる
        if !productOrServiceTables.isEmpty {
            tables = productOrServiceTables + tables
        }
        // 三井住友トラスト型: 通常のセグメント専用タグでは表が取れず、Etc 注記に実質業務粗利益がある
        if !tablesContainSalesEquivalent(tables) {
            let etcTables = extractFromTextBlocks(
                xbrlDir: xbrlDir,
                dedicatedTags: Xbrl.businessSegmentEtcTextBlockTags,
                mixedTags: [],
                dedicatedHeading: "セグメント情報",
                mixedKeywords: []
            )
            if !etcTables.isEmpty {
                tables = tables + etcTables
            }
        }
        var result = buildResult(xbrlDir: xbrlDir, tables: tables, dimensionKeywords: Xbrl.businessSegmentDimensionKeywords)
        if result.method == "xbrl_facts" {
            result.rowLabelsByTag = StatementNotesResolver.segmentNoteRowLabels(xbrlDir: xbrlDir)
        }

        if shouldPreferRevenueRecognition(over: result)
            || (detectSingleSegmentDisclosure(xbrlDir: xbrlDir) != nil && result.method != "xbrl_facts")
        {
            let revenueRecognition = extractRevenueRecognitionInfo(xbrlDir: xbrlDir)
            if revenueRecognition.method == "html_table",
                !isRevenueTypeOnlyDecomposition(revenueRecognition.tables)
            {
                // メルカリ型: セグメント注記に Marketplace/Fintech の売上マトリクスがある一方、
                // IFRS 売上収益注記は「分解はセグメント情報に記載」のポインタ＋契約負債表のみ。
                // 無条件 swap すると製品表を失う（実データ検証: S100WQDW、2026-07-25）。
                // セグメント側に売上相当があり、かつ RR 側に実質的な売上分解が無いときだけ
                // swap を抑止する。売上マーカー語の有無だけでは、デンソー型（事業名＋合計のみ
                // で実分解あり）をメルカリ型スタブと誤判定する（issue #157、S100Y9T1）。
                //
                // 電通型（issue #163）: 製品・サービス別表の売上語がキャプション側（「外部顧客からの収益」）
                // にあり markdown セルに出ないため `tablesContainSalesEquivalent` だけでは守れない。
                // さらに RR の契約債権残高が売上と同規模だと scale 判定が実質分解と誤認する
                // （S100XS0O: 受取手形及び売掛金 ≈ 1.8兆 vs 製品別合計 ≈ 1.4兆）。
                // 製品・サービス別見出しがあり RR が契約残高スタブならセグメント側を残す。
                // オークマは RR に売上マーカー付き製品分解があり、従来どおり RR へ swap する。
                let rrSubstantive = tablesContainSubstantiveRevenueBreakdown(
                    revenueRecognition.tables, relativeTo: result.tables)
                let rrContractStub = tablesLookLikeContractBalanceStub(revenueRecognition.tables)
                let hasProductTables = result.tables.contains {
                    $0.heading == productOrServiceHeading
                }
                let keepSegmentSide =
                    (tablesContainSalesEquivalent(result.tables) && !rrSubstantive)
                    || (hasProductTables && (rrContractStub || !rrSubstantive))
                if !keepSegmentSide {
                    // オークマ型（行が NC旋盤 等の別次元）は facts を捨て html_table のまま。
                    // 行が報告セグメントと同じ内訳なら facts を残し、リゾルバが利益・調整行を載せる。
                    var swapped = revenueRecognition
                    if ReportableSegmentRevenueRecognition.shouldCarryFactsOnRevenueRecognitionSwap(
                        segmentResult: result, rrTables: revenueRecognition.tables,
                        labelsByTag: XBRLUtils.loadLabelsByTag(in: xbrlDir))
                    {
                        swapped.facts = result.facts
                        swapped.rowLabelsByTag = result.rowLabelsByTag
                    }
                    return swapped
                }
            }
        }

        return result
    }

    /// 報告セグメント軸用。製品表 prepend と収益認識 swap をしない。
    /// 出典はセグメント情報の報告セグメント表と ReportableSegment / OperatingSegments facts。
    static func extractReportableSegmentInfo(xbrlDir: URL) -> ExtractedBreakdown {
        var tables = extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: Xbrl.businessSegmentTextBlockTags,
            mixedTags: Xbrl.businessSegmentMixedTextBlockTags,
            dedicatedHeading: "セグメント情報",
            mixedKeywords: Xbrl.businessSegmentHeadingKeywords,
            mixedHeadingExclusionKeywords: Xbrl.businessSegmentHeadingExclusionKeywords,
            mixedHeadingLikeOnly: true
        )
        if tables.isEmpty {
            for keyword in Xbrl.usgaapNote23BusinessSegmentHeadingKeywords {
                let fallback = extractFromTextBlocks(
                    xbrlDir: xbrlDir,
                    dedicatedTags: [],
                    mixedTags: Xbrl.businessSegmentMixedTextBlockTags,
                    dedicatedHeading: "セグメント情報",
                    mixedKeywords: [keyword],
                    mixedHeadingLikeOnly: true
                )
                if !fallback.isEmpty {
                    tables = fallback
                    break
                }
            }
        }
        if !tablesContainSalesEquivalent(tables) {
            let etcTables = extractFromTextBlocks(
                xbrlDir: xbrlDir,
                dedicatedTags: Xbrl.businessSegmentEtcTextBlockTags,
                mixedTags: [],
                dedicatedHeading: "セグメント情報",
                mixedKeywords: []
            )
            if !etcTables.isEmpty {
                tables = tables + etcTables
            }
        }
        tables = tables.filter {
            !isProductServiceTable($0) && !isMajorCustomerTable($0) && !isGoodwillBalanceTable($0)
        }
        let relatedMarkdown = Set(
            (relatedInfoTablesEmbeddedInSegmentNote(xbrlDir: xbrlDir)
                + relatedInfoTablesInDedicatedBlocks(xbrlDir: xbrlDir)).map(\.markdown))
        if !relatedMarkdown.isEmpty {
            tables = tables.filter { table in
                // 積み上げセグメント損益（富士フイルム）は関連情報キーワードに巻き込まれても残す。
                if table.markdown.contains("営業利益") || table.markdown.contains("セグメント利益") {
                    return true
                }
                return !relatedMarkdown.contains(table.markdown)
            }
        }
        var result = buildResult(
            xbrlDir: xbrlDir, tables: tables,
            dimensionKeywords: Xbrl.businessSegmentDimensionKeywords)
        if result.method == "xbrl_facts" {
            result.rowLabelsByTag = StatementNotesResolver.segmentNoteRowLabels(xbrlDir: xbrlDir)
        }
        return result
    }

    static let productOrServiceRelatedInfoHeadingKeywords: [String] = [
        "製品及びサービスごとの情報",
        "製品・サービス別情報",
        "製品及びサービス別",
        "収益の分解",
    ]

    /// セグメント注記に同居する関連情報・収益分解・地域表。報告セグメント表からは除く。
    static let relatedInfoHeadingKeywordsEmbeddedInSegmentNote: [String] = [
        "収益の分解",
        "製品及びサービスごとの情報",
        "製品・サービス別情報",
        "製品及びサービス別",
        "地域ごとの情報",
        "地域別の情報",
        "地域ごとの収益",
    ]

    static func isProductServiceTable(_ table: BreakdownTable) -> Bool {
        if table.heading == productOrServiceHeading
            || table.heading == revenueRecognitionHeading
        {
            return true
        }
        return productOrServiceRelatedInfoHeadingKeywords.contains { table.heading.contains($0) }
    }

    /// 関連情報「主要な顧客ごとの情報」の表（見出し行が「顧客の名称又は氏名」「相手先」）。
    /// 顧客名の行は報告セグメントではない（6526 / 6920 / 4568）。
    static func isMajorCustomerTable(_ table: BreakdownTable) -> Bool {
        let header = markdownToGrid(table.markdown).prefix(3).flatMap { $0 }
        return header.contains { cell in
            let compact = cell.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "\u{3000}", with: "")
            return compact.contains("顧客の名称") || compact.hasPrefix("相手先")
                || compact.hasPrefix("販売先")
        }
    }

    /// 関連情報「のれんの償却額及び未償却残高」の表（行が「当期償却額」「当期末残高」）。
    /// セグメント列を持たない単一セグメント会社では金額行が事業区分に見える（4579）。
    static func isGoodwillBalanceTable(_ table: BreakdownTable) -> Bool {
        let labels = markdownToGrid(table.markdown).compactMap(\.first).map {
            $0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "")
        }
        return labels.contains { $0.contains("当期償却額") }
            && labels.contains { $0.contains("当期末残高") || $0.contains("未償却残高") }
    }

    /// 関連情報の専用タグ（製品・サービス、地域）に載った表。単一セグメントの会社は
    /// セグメント情報のブロックに同じ表を見出しなしで載せる（6526 / 3673 / 7198）。
    /// 同じ markdown の表は報告セグメント表ではない。
    static func relatedInfoTablesInDedicatedBlocks(xbrlDir: URL) -> [BreakdownTable] {
        extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: Xbrl.productOrServiceTextBlockTags
                .union(Xbrl.geographyTextBlockTags),
            mixedTags: [],
            dedicatedHeading: productOrServiceHeading,
            mixedKeywords: []
        )
    }

    static func relatedInfoTablesEmbeddedInSegmentNote(xbrlDir: URL) -> [BreakdownTable] {
        extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: [],
            mixedTags: Xbrl.businessSegmentTextBlockTags.union(Xbrl.businessSegmentMixedTextBlockTags),
            dedicatedHeading: "セグメント情報",
            mixedKeywords: relatedInfoHeadingKeywordsEmbeddedInSegmentNote,
            mixedHeadingLikeOnly: true
        )
    }

    /// パターン分類に渡す本文。専用タグと「記載を省略」文。数値は含めない。
    static func segmentNotePatternProse(xbrlDir: URL) -> [String] {
        var seen = Set<String>()
        var prose: [String] = []
        let dedicated = dedicatedSingleSegmentDisclosureTexts(xbrlDir: xbrlDir)
        for text in [dedicated.currentYear, dedicated.any].compactMap({ $0 }) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                prose.append(trimmed)
            }
        }
        for sentence in segmentNoteOmissionSentences(xbrlDir: xbrlDir)
        where seen.insert(sentence).inserted {
            prose.append(sentence)
        }
        return prose
    }

    /// RR 表が契約債権・契約資産・契約負債の残高推移だけで、売上分解を含まないか
    /// （電通 NotesRevenue2 / メルカリ IFRS 売上収益スタブ）。
    static func tablesLookLikeContractBalanceStub(_ tables: [BreakdownTable]) -> Bool {
        guard !tables.isEmpty else { return false }
        let joined = tables.map(\.markdown).joined(separator: "\n")
        let contractMarkers = ["契約資産", "契約負債", "顧客との契約から生じた債権"]
        guard contractMarkers.contains(where: joined.contains) else { return false }
        if tablesContainSalesEquivalent(tables) { return false }
        if revenueBreakdownBusinessHints.contains(where: { joined.contains($0) }) { return false }
        return true
    }

    /// 収益認識/IFRS売上（Revenue2 含む）へ axis-aware に寄せるべきか。
    static func shouldPreferRevenueRecognition(over result: ExtractedBreakdown) -> Bool {
        // オークマ / ブリヂストン・デンソー型: 報告セグメントが地域別
        if result.method == "xbrl_facts", isGeographyAxis(result.facts) { return true }
        // 東京エレクトロン型: セグメント開示なし
        if result.method == "not_found" { return true }
        // 東京エレクトロン / ディスコ実データ: 単一セグメント省略の文言はあるが、
        // セグメント注記に地域別・主要顧客の売上表が残るため method は html_table。
        // 製品別は収益認識注記側。xbrl_facts で事業 member が取れている会社
        // （S100XUDW 等）は単一セグメント検出があっても swap しない。
        // 三菱商事型: セグメント表に売上相当行が無く、利益・資産だけ
        // （製品・サービス別表が既にあればそちらを残すので swap しない。
        // 　facts に既に売上相当タグ（buildResult と同じ判定、`factsContainRecognizedAmountTag`）が
        // 　あれば、表側の文言一致に失敗していても swap しない。実データ検証: 三菱UFJ「粗利益」ラベルが
        // 　tablesContainSalesEquivalent のマーカーに一致せず誤って swap していた、2026-07-24）
        if !result.tables.isEmpty,
            !tablesContainSalesEquivalent(result.tables),
            !factsContainRecognizedAmountTag(result.facts),
            !result.tables.contains(where: { $0.heading == productOrServiceHeading })
        {
            return true
        }
        return false
    }

    /// 表群に外部売上・経常収益・実質業務粗利益など「売上相当」の行があるか。
    /// 売上総利益・純利益・資産だけのセグメント表は false（三菱商事のセグメント注記）。
    static func tablesContainSalesEquivalent(_ tables: [BreakdownTable]) -> Bool {
        guard !tables.isEmpty else { return false }
        let joined = tables.map(\.markdown).joined(separator: "\n")
        let markers = [
            "顧客との契約から認識した収益",
            "顧客との契約から生じる収益",
            "外部顧客に対する経常収益",
            "外部顧客への売上",
            "外部顧客からの収益",  // 電通等 IFRS（issue #163）。「への売上」だけでは一致しない
            "外部収益",
            "売上収益",
            "売上高",
            "経常収益",
            "実質業務粗利益",
            "連結粗利益",
            "業務粗利益",
        ]
        return markers.contains(where: { joined.contains($0) })
    }

    /// RR 表群が「実質的な売上分解」を持つか（メルカリ型スタブとの区別、issue #157）。
    ///
    /// `tablesContainSalesEquivalent` だけでは区別できない:
    /// - メルカリ: RR は契約債権・契約負債の残高表のみ（売上分解はセグメント注記へポインタ）
    /// - デンソー: RR にサーマル等の事業別内訳があるが、行ラベルが「自動車分野計」「合計」のみで
    ///   売上マーカー語を含まない
    ///
    /// 判定順:
    /// 1. 売上マーカー語（ブリヂストン等）
    /// 2. 事業・製品ヒント（デンソー: サーマル…。`isRevenueTypeOnlyDecomposition` と同じリスト）
    /// 3. RR 最大絶対値 / セグメント最大絶対値 ≥ `substantiveRevenueScaleRatio`
    ///    （売上オーダー vs 契約残高オーダー。実データ: デンソー≈0.82 / メルカリ≈0.04）
    static func tablesContainSubstantiveRevenueBreakdown(
        _ rrTables: [BreakdownTable], relativeTo segmentTables: [BreakdownTable]
    ) -> Bool {
        guard !rrTables.isEmpty else { return false }
        if tablesContainSalesEquivalent(rrTables) { return true }
        let joined = rrTables.map(\.markdown).joined(separator: "\n")
        if revenueBreakdownBusinessHints.contains(where: { joined.contains($0) }) { return true }
        let rrMax = maxAbsoluteNumericValue(in: rrTables)
        let segmentMax = maxAbsoluteNumericValue(in: segmentTables)
        guard rrMax > 0, segmentMax > 0 else { return false }
        return rrMax / segmentMax >= substantiveRevenueScaleRatio
    }

    /// RR 最大値 / セグメント最大値がこの比率以上なら売上オーダーの分解とみなす。
    /// メルカリ型契約残高（≈0.04）を切り、デンソー型売上合計（≈0.82）を通す（実データ 2026-07-30）。
    static let substantiveRevenueScaleRatio: Double = 0.2

    /// markdown 表セルから絶対値の最大を取る（抽出層に consolidatedSales が無いための代理指標）。
    static func maxAbsoluteNumericValue(in tables: [BreakdownTable]) -> Double {
        var maxValue = 0.0
        for table in tables {
            for line in table.markdown.split(separator: "\n", omittingEmptySubsequences: false) {
                for part in line.split(separator: "|", omittingEmptySubsequences: false) {
                    let cell = part.trimmingCharacters(in: .whitespaces)
                    guard let value = XBRLUtils.parseHtmlNumber(cell) else { continue }
                    maxValue = max(maxValue, abs(value))
                }
            }
        }
        return maxValue
    }

    /// 事業・製品の粒度ヒント。種類分解判定の除外と、RR 実質分解判定の両方で使う。
    /// 売上マーカーが無い事業別表（デンソー）を種類分解／スタブと誤判定しないため。
    static let revenueBreakdownBusinessHints = [
        "タイヤ", "サーマル", "パワトレイン", "モビリティ", "エレクトリ", "ソリューション",
        "化工品", "多角化", "スペシャリティ",
    ]

    /// EDINET/JPCRP タクソノミの専用タグ。単一セグメント企業がセグメント情報の記載を省略する旨を
    /// 開示する箇所（実データ確認: 千葉銀行「当行グループは、銀行業の単一セグメントであるため、
    /// 記載を省略しております。」、ユーザー確認2026-07-21）。IFRS版はサフィックスが異なる
    /// （実データ確認: ベイカレント6532・日本取引所グループ8697、issue #137調査2026-07-26）。
    static let singleSegmentDisclosureTags: Set<String> = [
        "DescriptionOfFactThatCompanysBusinessComprisesSingleSegment",
        "DescriptionOfFactThatCompanysBusinessComprisesSingleSegmentIFRS",
    ]

    /// 専用タグを使わず、IFRS方式のセグメント注記「(4) 製品及びサービスに関する情報」
    /// （`Xbrl.productOrServiceTextBlockTags`）内の説明文だけで記載省略を述べるケースがある
    /// （実データ確認: 資生堂4911「化粧品事業の外部顧客への売上高が連結損益計算書上の「売上高」の
    /// ほとんどを占めているため、記載を省略します。」、issue調査2026-07-26）。
    ///
    /// 「記載を省略」単独では、報告セグメントと内容が重複するため省略する**多セグメント企業**の
    /// 定型文まで拾ってしまう（実データ検証2026-07-26、EDINETキャッシュ157社: パナソニックHD
    /// 「セグメント情報に同様の情報を開示しているため、記載を省略しています。」、富士通「製品及び
    /// サービスの類型は各報告セグメントと同一となるため、記載を省略しております。」等、194ブロック中
    /// 145件・59社中51社が誤検出）。したがって単一セグメント・集中度を示す語との併記を必須にし
    /// （`singleSegmentConcentrationMarkers`）、「報告セグメントと同一」型の定型句は明示的に除外する
    /// （`singleSegmentDisclosureExclusionMarkers`）。この2条件で実データ59社中8社（資生堂含む）を
    /// 誤検出ゼロで検出できることを確認済み。
    static let singleSegmentDisclosureMarker = "記載を省略"
    static let singleSegmentConcentrationMarkers = [
        "単一の", "ほとんどを占め", "90％を超える", "90%を超える", "区分することが困難",
    ]
    static let singleSegmentDisclosureExclusionMarkers = ["報告セグメントと同一", "同様の情報を開示"]

    /// セグメント注記の省略文を切る対象。収益認識・研究開発費・設備投資・減損は含めない。
    static let segmentNoteOmissionTextBlockTags: Set<String> =
        singleSegmentDisclosureTags
        .union(Xbrl.businessSegmentTextBlockTags)
        .union(Xbrl.businessSegmentEtcTextBlockTags)
        .union(Xbrl.productOrServiceTextBlockTags)
        .union(Xbrl.geographyTextBlockTags)
        // 単独決算（連結なし）の「セグメント情報等」注記（6225: 地域の省略文がここにだけある）。
        .union(["NotesSegmentInformationEtcFinancialStatementsTextBlock"])

    /// セグメント注記が「単一セグメントのため記載を省略」である旨を明示しているかを診断する。
    /// `classifyNotApplicableReason`（company_breakdowns への永続化に使う本番判定）から呼ばれる
    /// ほか、診断表示にも使う。専用タグは即採用、非専用（製品・サービス別情報）タグは
    /// 表を持たず・マーカー＋集中度語を含み・同一セグメント定型句を含まない場合のみ採用する。
    static func detectSingleSegmentDisclosure(xbrlDir: URL) -> String? {
        let targetTags = singleSegmentDisclosureTags.union(Xbrl.productOrServiceTextBlockTags)
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let collector = TextBlockSAXCollector(targetTags: targetTags)
            let parser = XMLParser(data: data)
            parser.delegate = collector
            parser.parse()
            for block in collector.blocks {
                let isDedicatedTag = singleSegmentDisclosureTags.contains(block.tag)
                if !isDedicatedTag, block.content.contains("<table") { continue }
                let text = (try? SwiftSoup.parse(block.content))
                    .map { bs4Text($0, strip: true) } ?? block.content
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if isDedicatedTag {
                    return trimmed
                }
                guard trimmed.contains(singleSegmentDisclosureMarker),
                    !singleSegmentDisclosureExclusionMarkers.contains(where: trimmed.contains),
                    singleSegmentConcentrationMarkers.contains(where: trimmed.contains)
                else { continue }
                return trimmed
            }
            }
        }
        return nil
    }

    /// セグメント注記の TextBlock から「記載を省略」を含む文を切る。表が無い当期ブロックも残す
    /// （太平電業 `S100TU63` の当期は省略文だけで、表は前期ブロックにしか無い）。
    /// Jev にはこの文を渡し、文の切り出し自体はコードが行う。
    static func segmentNoteOmissionSentences(xbrlDir: URL) -> [String] {
        var seen = Set<String>()
        var sentences: [String] = []
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: segmentNoteOmissionTextBlockTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    for source in omissionSentenceSources(in: block.content) {
                        for sentence in omissionSentences(in: source) where seen.insert(sentence).inserted {
                            sentences.append(sentence)
                        }
                    }
                }
            }
        }
        return sentences
    }

    /// geography 軸で地域ごとの情報の表が無いときの省略理由（`breakdownNotApplicable*` の公開 reason）。
    /// 関連情報・セグメント注記の地の文から、国内売上 90% 超による省略と海外売上なしを決定論で拾う。
    /// どちらでもなければ `not_found`。表があるかどうかは呼び出し側が決める（ここは文だけを見る）。
    static func geographyNotFoundReason(xbrlDir: URL) -> String {
        classifyGeographyOmissionForCurrentPeriod(
            blocks: segmentNoteSentenceBlocks(xbrlDir: xbrlDir),
            allSentences: segmentNoteSentences(xbrlDir: xbrlDir))
            ?? breakdownNotApplicableNotFound
    }

    /// 当期の注記に、地域ごとの売上が開示されている形跡があるか。省略理由がどれにも当たらず表も作れなかった書類で、
    /// 「開示なし」（`not_found`）と「開示があるのに読めていない」（`unknown`）を分けるために使う。
    static func geographySalesDisclosureRemains(xbrlDir: URL) -> Bool {
        if reportableSegmentsAreGeographic(xbrlDir: xbrlDir) { return true }
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                // 持株会社移行の年は、子会社の財務諸表を載せる「その他」の注記に地域別の表がある（543A）。
                let collector = TextBlockSAXCollector(
                    targetTags: segmentNoteOmissionTextBlockTags.union(["OtherInformationFinancialStatementsEtcTextBlock"]))
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks where !(block.contextRef?.contains("Prior") ?? false) {
                    let text = (try? SwiftSoup.parse(block.content))
                        .map { bs4Text($0, strip: false) } ?? block.content
                    if textShowsGeographySales(text) { return true }
                }
            }
        }
        return false
    }

    private static let perSegmentGeographyCaptionPattern = try! NSRegularExpression(
        pattern: "事業における(営業収益|売上高|経常収益)(?![のはがをに、。])")

    /// 地域ごとの情報が、全社の表ではなく「〇〇事業における営業収益」のようなセグメントごとの表に
    /// 分かれているか（7162）。そのうち1つの表は全社の地域別ではない。
    static func geographyTablesArePerSegment(xbrlDir: URL) -> Bool {
        perSegmentGeographySection(xbrlDir: xbrlDir) != nil
    }

    /// セグメントごとの表に分かれる書類の、当期の地域ごとの情報の本文（最後の「地域ごとの情報」から
    /// 有形固定資産の手前まで）。分かれていなければ nil。
    static func perSegmentGeographySection(xbrlDir: URL) -> String? {
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: segmentNoteOmissionTextBlockTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks where !(block.contextRef?.contains("Prior") ?? false) {
                    let text = (try? SwiftSoup.parse(block.content))
                        .map { bs4Text($0, strip: false) } ?? block.content
                    guard textShowsPerSegmentGeographyTables(text),
                          let start = text.range(of: "地域ごとの情報", options: .backwards)
                    else { continue }
                    let tail = text[start.lowerBound...]
                    let end = tail.range(of: "有形固定資産")?.lowerBound ?? tail.endIndex
                    return String(tail[..<end])
                }
            }
        }
        return nil
    }

    /// 地域ごとの情報の後ろに、事業を名指しした見出しが2つ以上ある（純関数）。
    static func textShowsPerSegmentGeographyTables(_ text: String) -> Bool {
        guard let start = text.range(of: "地域ごとの情報") else { return false }
        let section = String(text[start.upperBound...])
        return perSegmentGeographyCaptionPattern.numberOfMatches(
            in: section, range: NSRange(section.startIndex..., in: section)) >= 2
    }

    private static let geographyRegionNamePattern = try! NSRegularExpression(pattern: "日本|本邦|国内")
    private static let groupedAmountPattern = try! NSRegularExpression(pattern: "[0-9０-９]{1,3}([,，][0-9０-９]{3})+")
    private static let geographySalesSectionPattern = try! NSRegularExpression(
        pattern: "地域(ごと|毎|別)の?情報(.{0,1500}?)(?=有形固定資産|非流動資産|主要な顧客|主要顧客|減損|$)")
    private static let geographyNoteReferencePattern = try! NSRegularExpression(
        pattern: "「[^」]{0,30}(売上|収益)[^」]{0,30}」[^。]{0,20}(記載|参照)")

    /// 1 つの TextBlock の本文（表のセルを含む）に地域ごとの売上があるか（純関数）。
    /// 次のどれか: 地域ごとの情報の売上の欄に地域名と金額がある（2388 の 1 文、543A の表）、同じ欄が収益の注記を
    /// 参照している（5411）、顧客の所在地で分類した地域名と金額がある（4519 の見出しなしの表）、
    /// 報告セグメントが地域別だと述べている（6481）。
    static func textShowsGeographySales(_ text: String) -> Bool {
        let s = text.filter { !$0.isWhitespace }
        func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
            regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        }
        func hasRegionAmounts(_ value: String) -> Bool {
            matches(geographyRegionNamePattern, value) && matches(groupedAmountPattern, value)
        }
        for match in geographySalesSectionPattern.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let range = Range(match.range(at: 2), in: s) else { continue }
            let section = String(s[range])
            if hasRegionAmounts(section) || matches(geographyNoteReferencePattern, section) { return true }
        }
        // 報告セグメントが地域区分だと文で述べる書類（6481。member 名の誤字で区分からは判定できない）。
        if s.contains("地域別のセグメント") { return true }
        return (s.contains("顧客の所在地を基礎") || s.contains("顧客の所在地に基づ")) && hasRegionAmounts(s)
    }

    /// 注記の TextBlock ごとの文を文書順で返す。重複排除しない（当期の文が前期と同じでも当期側に残す）。
    /// `isPriorContext` は TextBlock の contextRef が前期（Prior*）のもの。前期の見出しが本文に無くても前期の文として扱える。
    static func segmentNoteSentenceBlocks(xbrlDir: URL) -> [(sentences: [String], isPriorContext: Bool)] {
        var result: [(sentences: [String], isPriorContext: Bool)] = []
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: segmentNoteOmissionTextBlockTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    var sentences: [String] = []
                    for source in omissionSentenceSources(in: block.content) {
                        sentences.append(contentsOf: splitSentences(source))
                    }
                    result.append((sentences, block.contextRef?.contains("Prior") ?? false))
                }
            }
        }
        return result
    }

    private static let priorPeriodMarkerPattern = try! NSRegularExpression(
        pattern: "^(前連結会計年度|前事業年度|前会計期間|前連結会計期間|前期)")
    private static let currentPeriodMarkerPattern = try! NSRegularExpression(
        pattern: "^(当連結会計年度|当事業年度|当会計期間|当連結会計期間|当期)")

    /// 省略理由の辞書で決まらないときに意思決定モデルへ渡す当期の文。「省略」を含み、地域の話をしている文だけ。
    static func geographyOmissionCandidateSentences(xbrlDir: URL) -> [String] {
        geographyOmissionCandidates(blocks: segmentNoteSentenceBlocks(xbrlDir: xbrlDir))
    }

    static func geographyOmissionCandidates(
        blocks: [(sentences: [String], isPriorContext: Bool)]
    ) -> [String] {
        let markers = ["本邦", "日本", "国内", "海外", "国外", "地域", "所在地"]
        var seen = Set<String>()
        var result: [String] = []
        for block in blocks where !block.isPriorContext {
            for sentence in splitCurrentAndPriorPeriodSentences(block.sentences).current {
                guard sentence.contains("省略"), markers.contains(where: sentence.contains),
                      !["有形固定資産", "非流動資産", "のれん", "減損"].contains(where: sentence.contains),
                      seen.insert(sentence).inserted
                else { continue }
                result.append(sentence)
            }
        }
        return Array(result.prefix(8))
    }

    /// 1 つの TextBlock の文を、当期の文と前期の文に分ける。「前連結会計年度（自…至…）」「当連結会計年度（自…至…）」のような
    /// 短い見出し行で切り替わる。前期の見出しが無いブロックは全部当期。
    static func splitCurrentAndPriorPeriodSentences(_ sentences: [String]) -> (current: [String], prior: [String]) {
        func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        var current: [String] = []
        var prior: [String] = []
        var inPrior = false
        for sentence in sentences {
            let s = sentence.filter { !" 　\u{00A0}".contains($0) }
            if s.count <= 60 && !s.contains("。") {
                if matches(priorPeriodMarkerPattern, s) { inPrior = true; continue }
                if matches(currentPeriodMarkerPattern, s) { inPrior = false; continue }
            }
            if inPrior { prior.append(sentence) } else { current.append(sentence) }
        }
        return (current, prior)
    }

    /// 省略理由を当期の文で決める。前期の文だけが理由に当たり、当期には別の地域の記述（一国10%超の国はない等）があるときは
    /// 前期の文を使わない（1952: 当期の注記に前期の「本邦90％超」の文が並ぶ）。当期に地域の記述が無ければ従来どおり全文で判定する。
    static func classifyGeographyOmissionForCurrentPeriod(
        blocks: [(sentences: [String], isPriorContext: Bool)], allSentences: [String]
    ) -> String? {
        var current: [String] = []
        var hasPrior = false
        for block in blocks {
            // 前期の context の TextBlock（1952: 当期の本文と別タグで前期の「本邦90％超」が入る）は丸ごと前期。
            if block.isPriorContext {
                if !block.sentences.isEmpty { hasPrior = true }
                continue
            }
            let split = splitCurrentAndPriorPeriodSentences(block.sentences)
            current.append(contentsOf: split.current)
            if !split.prior.isEmpty { hasPrior = true }
        }
        guard hasPrior else { return classifyGeographyOmission(sentences: allSentences) }
        if let reason = classifyGeographyOmission(sentences: current) { return reason }
        if current.contains(where: { isGeographyDisclosureSentence($0) || $0.contains("一国") }) {
            return nil
        }
        return classifyGeographyOmission(sentences: allSentences)
    }

    /// 報告セグメント以外の事業を「重要性が乏しい」として省略している文
    /// （4694「報告セグメントである「検査事業」以外の事業に関しては、重要性が乏しいと考えられるため、
    /// 記載を省略しております。」）。のれん・減損の注記の省略文は含めない。
    static func otherSegmentsOmittedStatement(in sentences: [String]) -> String? {
        sentences.first { sentence in
            let s = sentence.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
            guard s.contains("重要性が乏しい"), s.contains("省略") else { return false }
            // 他の事業があると言っている文だけ。「〜のみの単一セグメントであり重要性が乏しいため省略」
            // （2764 / 343A）や「報告セグメントは「建設工事」のみ」（1914）は他の事業の省略ではない。
            guard s.contains("以外の事業") || s.contains("その他の事業")
                || s.contains("他の事業セグメント")
            else { return false }
            return !s.contains("単一セグメント") && !s.contains("のれん") && !s.contains("減損")
        }
    }

    /// 省略文から、開示されている報告セグメントの名前を取る。取れなければ nil（名前は作らない）。
    static func reportableSegmentName(inOmittedStatement sentence: String) -> String? {
        let s = sentence.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
        for pattern in [
            "「([^」]{1,40})」以外の事業",
            "([^。、「」のはがをにとで]{2,30})以外の事業",
        ] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = s as NSString
            if let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
                match.numberOfRanges > 1
            {
                let name = ns.substring(with: match.range(at: 1))
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    /// セグメント注記の地の文が「単一セグメント」と言っている文。否定（単一セグメントではない）は除く。
    /// 専用タグが無くても、報告セグメントの member が 1 つも無い書類ではこの文で単一と決める
    /// （2764 S100YL5S「レストラン事業のみの単一セグメントであり…記載を省略」）。
    static func singleSegmentStatement(in sentences: [String]) -> String? {
        sentences.first { sentence in
            let s = sentence.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
            let states = s.contains("単一セグメント") || s.contains("単一の報告セグメント")
                || s.contains("単一の事業セグメント") || s.contains("報告セグメントは単一")
                || s.contains("事業セグメントは単一")
            guard states else { return false }
            return !s.contains("単一セグメントではな") && !s.contains("単一ではな")
                && !s.contains("単一セグメントから") && !s.contains("単一セグメントでした")
        }
    }

    /// セグメント注記・関連情報の TextBlock の地の文を「。」で切った全文（表のセルは混ぜない）。
    /// `segmentNoteOmissionSentences` と違い「記載を省略」を含まない文（「該当事項はありません」）も残す。
    static func segmentNoteSentences(xbrlDir: URL) -> [String] {
        var seen = Set<String>()
        var sentences: [String] = []
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: segmentNoteOmissionTextBlockTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    for source in omissionSentenceSources(in: block.content) {
                        for sentence in splitSentences(source) where seen.insert(sentence).inserted {
                            sentences.append(sentence)
                        }
                    }
                }
            }
        }
        return sentences
    }

    /// 関連情報の見出しの下にある文か。見出しは「製品及びサービスごとの情報」「地域ごとの情報」など。
    enum RelatedInfoHeading: Equatable {
        case none
        case product
        case geographySales
        case geographyAssets
        case customers
        case other
    }

    /// 見出しと文の組。`sentence` が見出しそのものの文は含めない。
    struct HeadedSentence: Equatable {
        var heading: RelatedInfoHeading
        var sentence: String
    }

    private static let relatedInfoNumberPrefix = "[0-9０-９一二三四五六七八九〇.．、()（）]*"
    private static let productHeadingPattern = try! NSRegularExpression(
        pattern: "^" + relatedInfoNumberPrefix + "製品(及び|および|・)サービス(ごと|別)?(の|に関する)?情報")
    private static let geographyHeadingPattern = try! NSRegularExpression(
        pattern: "^" + relatedInfoNumberPrefix + "地域(ごと|毎|別|に関する)(の|に関する)?情報")
    private static let customersHeadingPattern = try! NSRegularExpression(
        pattern: "^" + relatedInfoNumberPrefix + "主要な顧客(ごと|別)?(の|に関する)?情報")
    private static let geographyAssetsSubheadingPattern = try! NSRegularExpression(
        pattern: "^[（(][0-9０-９]+[)）](有形固定資産|非流動資産)")
    private static let geographySalesSubheadingPattern = try! NSRegularExpression(
        pattern: "^[（(][0-9０-９]+[)）](外部顧客への)?(売上高|売上収益|営業収益)")

    /// 順に並んだ文へ、直近の見出しを付ける（純関数）。見出しは句点の無い短い文だけ。
    /// 地域の見出しの直後は売上、「(2) 有形固定資産」以降は資産。
    static func headedSentences(from sentences: [String]) -> [HeadedSentence] {
        func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        var current = RelatedInfoHeading.none
        var result: [HeadedSentence] = []
        for sentence in sentences {
            let s = sentence.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "　", with: "")
            let isHeadingLike = s.count <= 40 && !s.contains("。")
            if isHeadingLike {
                if matches(productHeadingPattern, s) {
                    current = .product
                    continue
                }
                if matches(geographyHeadingPattern, s) {
                    current = .geographySales
                    continue
                }
                if matches(customersHeadingPattern, s) {
                    current = .customers
                    continue
                }
                if current == .geographySales || current == .geographyAssets {
                    if matches(geographyAssetsSubheadingPattern, s) {
                        current = .geographyAssets
                        continue
                    }
                    if matches(geographySalesSubheadingPattern, s) {
                        current = .geographySales
                        continue
                    }
                }
                if s.contains("のれん") || s.contains("減損") {
                    current = .other
                    continue
                }
            }
            result.append(HeadedSentence(heading: current, sentence: sentence))
        }
        return result
    }

    /// `segmentNoteSentences` と同じ文を、見出し付きで文書順に返す。重複排除しない
    /// （「同様の情報を開示」が製品の下にも地域の下にも現れうるため）。TextBlock ごとに見出しを引き継がない。
    static func segmentNoteHeadedSentences(xbrlDir: URL) -> [HeadedSentence] {
        var result: [HeadedSentence] = []
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: segmentNoteOmissionTextBlockTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    var sentences: [String] = []
                    for source in omissionSentenceSources(in: block.content) {
                        sentences.append(contentsOf: splitSentences(source))
                    }
                    result.append(contentsOf: headedSentences(from: sentences))
                }
            }
        }
        return result
    }

    /// 地域に関係しない見出し（製品及びサービス・主要な顧客）の下だけにある文。地域の見出しの下にも
    /// 同じ文があるときは含めない。Jev に渡す前に落とす（クラフティア 1959: 製品の下の「同様の情報を開示」）。
    static func sentencesOnlyUnderNonGeographyHeadings(_ headed: [HeadedSentence]) -> Set<String> {
        var nonGeography = Set<String>()
        var geography = Set<String>()
        for item in headed {
            switch item.heading {
            case .product, .customers: nonGeography.insert(item.sentence)
            case .geographySales, .geographyAssets: geography.insert(item.sentence)
            case .none, .other: break
            }
        }
        return nonGeography.subtracting(geography)
    }

    /// 「。」で切る。句点の無い末尾も1文。改行は落とす。800 字を超える文は捨てる（表の崩れ）。
    static func splitSentences(_ text: String) -> [String] {
        let flattened = text.replacingOccurrences(of: "\n", with: "")
        var sentences: [String] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.count <= 800 { sentences.append(trimmed) }
            current = ""
        }
        for character in flattened {
            current.append(character)
            if character == "。" { flush() }
        }
        flush()
        return sentences
    }

    /// 国内売上 90% 超の省略文。「本邦以外」「国内外」は国内側に数えない。
    /// 売上の語を必須にし、有形固定資産だけの 90% 文（「本邦に所在している有形固定資産の金額が…」）は拾わない。
    private static let geographyDomesticDominantPattern = try! NSRegularExpression(
        pattern: "(本邦(?!以外)|日本(?!以外)|国内(?!外))[^。]{0,40}(売上|収益|収入)[^。]{0,80}(90|９０)\\s*(％|%|パーセント)[^。]{0,20}(超|越|占め)")
    /// 語順が逆の90%超（「売上高に占める本邦の割合が90％を超えているため」7490・7595・9857）。
    private static let geographyDomesticShareNinetyPattern = try! NSRegularExpression(
        pattern: "(売上|収益|収入)[^。]{0,60}に占める[^。]{0,10}(本邦(?!以外)|日本(?!以外)|国内(?!外))の割合が[^。]{0,6}(90|９０)\\s*(％|%|パーセント)[^。]{0,6}(超|越)[^。]{0,40}省略")
    /// 国内売上が「大部分を占める」ための省略（90% の数字を書かない言い回し。アイティメディア 2148）。
    /// 省略の語を必須にし、事業の説明（「国内売上が大部分を占めている」）だけの文は拾わない。
    private static let geographyDomesticMajorityPattern = try! NSRegularExpression(
        pattern: "(本邦(?!以外)|日本(?!以外)|国内(?!外))[^。]{0,40}(売上|収益|収入)[^。]{0,60}(大部分|大半|ほとんど|ほぼすべて|ほぼ全て)を占め[^。]{0,40}省略")
    /// 「本邦以外の外部顧客への売上高のうち、…10％以上を占める相手がいない」（431A）。日本が 90％超と読む
    /// （2026-12-29 そらひろ決定）。「一国で10％を超える国はない」は下の別パターン。
    private static let geographyOverseasNoCounterpartyPattern = try! NSRegularExpression(
        pattern: "本邦以外の外部顧客への(売上高|売上収益)のうち[^。]{0,40}(10|１０)\\s*(％|%|パーセント)以上を占める(相手|相手先)が(ない|いない|存在しない)[^。]{0,20}省略")
    /// 顧客の地域別に売上・収益を把握できないため地域ごとの記載をしない（銀行。8304）。
    /// 売上・収益の語と「記載しない」を必須にし、有形固定資産だけの省略文は拾わない。
    private static let geographyNotTrackableByRegionPattern = try! NSRegularExpression(
        pattern: "地域(別|毎|ごと)に把握[^。]{0,12}困難[^。]{0,60}(売上|収益|収入)[^。]{0,30}記載(しておりません|していません|しない|を省略|は省略)")
    /// 一国で売上の10%を超える国がないため国別の記載を省略（1952・3627）。国内の割合は述べていないので、
    /// 国内90%超ではなく専用の理由（`no_country_over_10pct`）にする。有形固定資産だけの同型文は売上の語が無いので拾わない。
    private static let geographySingleCountryUnderTenPercentPattern = try! NSRegularExpression(
        pattern: "(売上|収益|収入)[^。]{0,30}一国に係る金額[^。]{0,60}(10|１０)\\s*(％|%|パーセント)を超える国は(ない|なく|ありません)[^。]{0,20}省略")
    /// 個別の販売先（役務の提供を受ける者）を把握できないため記載しない（3668・3903・4176・5575・7048）。
    private static let geographyCustomerNotTrackablePattern = try! NSRegularExpression(
        pattern: "(販売先|役務(の)?提供を受ける者|取引先)の把握が困難[^。]{0,30}記載を省略")
    /// 海外の売上が少ないための省略（国内中心）。「海外売上高の割合が10％未満」「本邦以外の外部顧客への売上高が僅少」。
    /// 省略の語を必須にし、事業の説明だけの文は拾わない。
    private static let geographyOverseasSmallPatterns: [NSRegularExpression] = [
        "(本邦以外|日本以外|海外|国外)[^。]{0,40}(売上|収益|収入)[^。]{0,40}(10|１０)\\s*(％|%|パーセント)\\s*(未満|以下|に満たない|に満たず)[^。]{0,30}省略",
        "(本邦以外|日本以外|海外|国外)[^。]{0,40}(売上|収益|収入)[^。]{0,30}(僅少|わずか|軽微|重要性が(乏しい|低い|小さい))[^。]{0,30}省略",
    ].map { try! NSRegularExpression(pattern: $0) }
    /// 本邦以外の顧客・所在資産がない（PKSHA 25/09期「本邦以外の顧客、所在資産がないため、記載を省略」）。
    /// 売上の語が無い言い回しなので別に持つ。海外売上なしと同じ扱い。
    private static let geographyNoOverseasCustomersAndAssetsPattern = try! NSRegularExpression(
        pattern: "(本邦以外|日本以外|海外|国外)(の|に)?(外部)?顧客[^。]{0,10}(所在)?資産[^。]{0,6}(が|は)(ない|無い|なく|ありません|存在しない|存在しません)[^。]{0,30}省略")
    /// 国内の顧客への売上収益だけのため地域毎の売上収益を省略（7354「日本国内の顧客への売上収益によるものであることから」）。
    private static let geographyDomesticCustomersOnlyPattern = try! NSRegularExpression(
        pattern: "(本邦|日本|国内)[^。]{0,6}の顧客への(売上|収益|収入)[^。]{0,20}によるものである[^。]{0,40}省略")
    /// 本邦以外の顧客・所在資産に重要性が乏しいための省略（PKSHA 26/09期）。割合が無いので専用の理由にする。
    private static let geographyOverseasImmaterialPattern = try! NSRegularExpression(
        pattern: "(本邦以外|日本以外|海外|国外)(の|に)?(外部)?顧客[^。]{0,10}(所在)?資産[^。]{0,6}(に)?重要性が(乏しい|低い|小さい)[^。]{0,30}省略")
    /// 国内が売上のすべてを占めるための省略（海外売上なしと同じ扱い）。
    private static let geographyDomesticAllPattern = try! NSRegularExpression(
        pattern: "(本邦(?!以外)|日本(?!以外)|国内(?!外))[^。]{0,40}(売上|収益|収入)[^。]{0,60}(?<!ほぼ)(?<!ほとんど)(全て|すべて|全額)を占め[^。]{0,40}省略")
    /// 海外売上なし（「本邦以外の外部顧客への売上高がないため」「外部顧客への売上高は全て本邦」等）。
    private static let geographyNoOverseasSalesPatterns: [NSRegularExpression] = [
        "(本邦以外|日本以外|海外|国外)[^。]{0,40}(売上|収益|収入)[^。]{0,20}(が|は)(ない|無い|なく|ありません|存在しない|存在しません|ございません)",
        // 本邦以外に連結子会社・支店がない（地域別の売上を分ける対象が無い）。有形固定資産だけの文は拾わない。
        // ユーザー判断: 海外売上なしとして扱う（2479・3486・6078・6197・8715）。
        "(本邦以外|日本以外|海外|国外)[^。]{0,30}(連結子会社|子会社|支店)[^。]{0,20}(が|は)(ない|無い|なく|ありません|存在しない|存在しません|ございません)",
        // 売上の金額がすべて本邦のもの（9034「営業収入の金額が、本邦における営業収入であるため」）。
        "(売上|収益|収入)[^。]{0,20}(が|は)[^。]{0,6}本邦における[^。]{0,6}(売上|収益|収入)であるため",
        // 報告セグメントが「日本」だけ（2340）。地域別を分ける対象が無い。
        "報告セグメントは[「『]?(日本|本邦|国内)[」』]?のみ",
        "(本邦|日本|国内)(?!以外)[^。]{0,30}顧客[^。]{0,30}(売上|営業収益|収益)[^。]{0,20}(のみ|しかない|100\\s*(％|%))",
        "(売上|営業収益|収益)[^。]{0,20}(全て|すべて|全額)[^。]{0,10}(本邦|日本|国内)(?!以外)",
    ].map { try! NSRegularExpression(pattern: $0) }

    /// geography の same_as 判定に使う文。のれん・減損注記の「セグメント情報に同様」は
    /// 地域ごとの情報ではないので落とす。本邦90%・海外なし・地域別の省略文だけ残す。
    static func geographyDisclosureSentences(from sentences: [String]) -> [String] {
        sentences.filter(isGeographyDisclosureSentence)
    }

    /// 地域ごとの情報の省略・非開示の文か。のれん償却の「同様の情報」は含めない。
    static func isGeographyDisclosureSentence(_ sentence: String) -> Bool {
        let s = sentence.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "　", with: "")
        if s.contains("のれん") || s.contains("減損") {
            return s.contains("地域")
        }
        let markers = ["地域ごとの", "地域別", "所在地別", "本邦", "日本以外", "海外売上", "国外"]
        return markers.contains(where: s.contains)
    }

    private static let geographyInfoHeaderPattern = try! NSRegularExpression(
        pattern: "地域(ごと|毎|別|に関する)(の|に関する)?情報")
    private static let geographySameAsReferencePattern = try! NSRegularExpression(
        pattern: "(セグメント情報|報告セグメント|セグメント表)[^。]{0,80}?(同様|同一|同じ|記載|開示|参照)")

    /// 関連情報「地域ごとの情報（1）売上高」が、売上の数字を持たずセグメント情報への参照だけで済ませている文。
    /// 「セグメント情報に同様の情報を開示しているため、記載を省略している」（旭化学・積水化学）、
    /// 「報告セグメントを地域別のセグメントとしているため、セグメント情報を参照」（白銅）、
    /// 「報告セグメントごとの売上高…に記載の通り」（イトーキ）。Jev に頼らず same_as: segment と決める。
    /// 見出し「地域ごとの情報」と参照句の間に売上の語があり、有形固定資産・主要顧客・製品の語が無い文だけを拾う
    /// （「(2) 有形固定資産」だけがセグメント情報と同様、という文や、のれん注記の同様文は拾わない）。
    static func geographySameAsSegmentStatement(in sentences: [String]) -> String? {
        geographySameAsSegmentStatement(
            headed: sentences.map { HeadedSentence(heading: .none, sentence: $0) })
    }

    /// 見出し付き版。地域の売上の見出しの下にある、セグメント情報への参照だけの文は、見出しの語が文に無くても拾う
    /// （旭化学: 見出し「地域ごとの情報」と本文が別の文、白銅: 「地域ごとの売上高については…ご参照」）。
    /// 製品及びサービス・主要な顧客の見出しの下の参照文は、地域の見出しが文に無ければ使わない。
    /// 1文の中に「地域ごとの情報」と参照が両方ある文は、従来どおり直前の見出しに関わらず使う。
    static func geographySameAsSegmentStatement(headed: [HeadedSentence]) -> String? {
        for item in headed where item.heading == .geographySales {
            let s = item.sentence.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
            if s.contains("のれん") || s.contains("減損") || s.contains("有形固定資産")
                || s.contains("非流動資産")
            {
                continue
            }
            let range = NSRange(s.startIndex..., in: s)
            if geographySameAsReferencePattern.firstMatch(in: s, range: range) != nil {
                return item.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // 文に「地域ごとの情報」の見出しが自分で入っている文は、直前の見出しに関わらず使う（2813: 見出しと本文が1文）。
        for item in headed {
            if let statement = geographySameAsSelfContainedStatement(in: [item.sentence]) {
                return statement
            }
        }
        return nil
    }

    private static func geographySameAsSelfContainedStatement(in sentences: [String]) -> String? {
        for sentence in sentences {
            let s = sentence.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "　", with: "")
            if s.contains("のれん") || s.contains("減損") { continue }
            let range = NSRange(s.startIndex..., in: s)
            guard let header = geographyInfoHeaderPattern.firstMatch(in: s, range: range),
                let headerEnd = Range(header.range, in: s)?.upperBound
            else { continue }
            let tail = String(s[headerEnd...])
            let tailRange = NSRange(tail.startIndex..., in: tail)
            guard let reference = geographySameAsReferencePattern.firstMatch(in: tail, range: tailRange),
                let referenceStart = Range(reference.range, in: tail)?.lowerBound
            else { continue }
            let between = tail[..<referenceStart]
            // 見出しの直後に参照が続く文（「地域ごとの情報は、セグメント情報に同様の…」）は売上の語が無くても拾う。
            guard between.contains("売上") || between.count <= 12 else { continue }
            if ["有形固定資産", "非流動資産", "顧客", "製品"].contains(where: { between.contains($0) }) {
                continue
            }
            return sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// 本邦90%超・海外売上なしの決定論省略は、Jev の same_as より先に採用する
    /// （6577: のれん注記の「セグメント情報に同様」を地域省略と誤認しない）。
    static func geographyOmissionTakesPriority(overSameAs reason: String) -> Bool {
        reason == breakdownNotApplicableDomesticDominant90pct
            || reason == breakdownNotApplicableNoOverseasSales
            || reason == breakdownNotApplicableRegionNotDisclosed
            || reason == breakdownNotApplicableDomesticImmaterialOverseas
    }

    /// 省略理由を文だけから分類する（テスト可能な純関数）。海外売上なしを 90% 超より優先する。
    /// 当てはまらなければ nil。
    static func classifyGeographyOmission(sentences: [String]) -> String? {
        func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        var normalized = sentences.map { $0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "　", with: "") }
        // 句点が無いまま段落が分かれた文（7508 S100YI5T:「…に占める割合」／「がいずれも90％超であるため…」）は、
        // 隣の文とつなげた形でも照合する。
        for index in normalized.indices.dropLast() where !normalized[index].hasSuffix("。") {
            normalized.append(normalized[index] + normalized[index + 1])
        }
        if normalized.contains(where: { s in
            geographyNoOverseasSalesPatterns.contains { matches($0, s) } || matches(geographyDomesticAllPattern, s)
                || matches(geographyNoOverseasCustomersAndAssetsPattern, s)
                || matches(geographyDomesticCustomersOnlyPattern, s)
        }) {
            return breakdownNotApplicableNoOverseasSales
        }
        if normalized.contains(where: { s in
            matches(geographyDomesticDominantPattern, s) || matches(geographyDomesticMajorityPattern, s)
                || matches(geographyDomesticShareNinetyPattern, s)
                || matches(geographyOverseasNoCounterpartyPattern, s)
                || geographyOverseasSmallPatterns.contains { matches($0, s) }
        }) {
            return breakdownNotApplicableDomesticDominant90pct
        }
        if normalized.contains(where: { matches(geographyOverseasImmaterialPattern, $0) }) {
            return breakdownNotApplicableDomesticImmaterialOverseas
        }
        if normalized.contains(where: { matches(geographyNotTrackableByRegionPattern, $0) || matches(geographyCustomerNotTrackablePattern, $0) }) {
            return breakdownNotApplicableRegionNotDisclosed
        }
        if normalized.contains(where: { matches(geographySingleCountryUnderTenPercentPattern, $0) }) {
            return breakdownNotApplicableNoCountryOver10pct
        }
        return nil
    }

    /// 表のセルを地の文に混ぜない。段落が無い TextBlock は本文全体を1つにする。
    static func omissionSentenceSources(in html: String) -> [String] {
        guard let doc = try? SwiftSoup.parse(html) else { return [html] }
        // 省略文を 1 セルだけの表（レイアウト用）で包む有報がある（7963 興研）。空の余白行・列があっても
        // 中身のあるセルが 1 つだけなら、そのセルは地の文なので残す（6549 は先頭に空セルの行がある）。
        for table in (try? doc.select("table"))?.array() ?? [] {
            let cells = (try? table.select("td, th"))?.array() ?? []
            let filled = cells.filter {
                !((try? $0.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if filled.count == 1 { _ = try? table.unwrap() }
        }
        _ = try? doc.select("table").remove()
        // 省略文を見出し要素（h1〜h6）に入れている有報がある（9235 S100UL5C: <h5> 内）。段落と同じ順で拾う。
        let paragraphs = (try? doc.select("p, h1, h2, h3, h4, h5, h6"))?.array() ?? []
        if paragraphs.isEmpty {
            let text = bs4Text(doc, strip: true)
            return text.isEmpty ? [] : [text]
        }
        return paragraphs.map { bs4Text($0, strip: true) }.filter { !$0.isEmpty }
    }

    /// 「。」で切り、「記載を省略」を含む文だけを残す。句点が無い短文も1件として残す。
    static func omissionSentences(in text: String) -> [String] {
        let flattened = text.replacingOccurrences(of: "\n", with: "")
        var sentences: [String] = []
        var current = ""
        for character in flattened {
            current.append(character)
            if character == "。" {
                appendOmissionSentence(current, to: &sentences)
                current = ""
            }
        }
        appendOmissionSentence(current, to: &sentences)
        return sentences
    }

    private static func appendOmissionSentence(_ raw: String, to sentences: inout [String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains(singleSegmentDisclosureMarker) else { return }
        guard trimmed.count <= 800 else { return }
        sentences.append(trimmed)
    }

    /// segment 軸の解決で snapshot が得られなかった（snapshot == nil）ときの
    /// 理由を推定する（診断用、issue #130）。単一セグメント開示（F）は表が無いときだけ確定する
    /// （製品別 html_table がある東京エレクトロン型を F にすると再試行されない）。表が無い資生堂型は
    /// 地域軸 facts（E）より F を優先する。専用タグ本文がある business の省略は
    /// `SegmentNoteDecision` が先に確定し、この関数は変えない。
    /// `detectSingleSegmentDisclosure` の散文・集中度は、その省略の公開 reason には使わない。
    /// `llmHint` は html_table 経由（`SegmentInfoLLMNormalizer`）で
    /// LLM が `applicable=false` と判定したときの `LLMBreakdownAudit.notApplicableReason`
    /// （issue #135）。xbrl_facts 経路の判定は method=="xbrl_facts" のときしか効かないため、
    /// LLM 自身が「地域別のみ」と申告したケースを拾う目的で追加した。
    static func classifyNotApplicableReason(
        segments: ExtractedBreakdown, consolidatedSales: Double?, xbrlDir: URL, llmHint: String? = nil
    ) -> BusinessBreakdownNotApplicableReason {
        // 単一セグメント開示（F）は、製品別・収益認識の表が無いときだけ確定する。
        // 表がある東京エレクトロン型を F にすると needs_review=false の not_applicable になり
        // 再試行されない（新規上場の同型が欠測のまま残る）。
        // 当期の報告セグメント売上 member が 2 以上あるときは専用タグを F に使わない。
        if currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: xbrlDir) < 2,
            detectSingleSegmentDisclosure(xbrlDir: xbrlDir) != nil, segments.tables.isEmpty
        {
            return .singleSegmentDisclosed
        }
        if reportedSegmentsAreGeographic(segments: segments, consolidatedSales: consolidatedSales) {
            return .geographyOnly
        }
        if llmHint == BusinessBreakdownNotApplicableReason.geographyOnly.rawValue {
            return .geographyOnly
        }
        return .unknown
    }

    /// 決定論 E と同じ条件。method が xbrl_facts で、正規化軸が geography のときだけ。
    static func reportedSegmentsAreGeographic(
        segments: ExtractedBreakdown, consolidatedSales: Double?
    ) -> Bool {
        segments.method == "xbrl_facts"
            && BreakdownNormalizer.normalize(segments, consolidatedSales: consolidatedSales)?.axis == "geography"
    }

    /// 報告セグメントの売上 member が全て地域か。収益認識へ swap した後の抽出結果ではなく、
    /// `isGeographyAxis`（E の軸判定と同じ `allMembersAreGeography`）を書類の facts にかける。
    static func reportedOperatingSegmentsAreGeographic(xbrlDir: URL) -> Bool {
        let contextMap = loadDimensionContextMap(xbrlDir: xbrlDir)
        let facts = extractFactsByDimension(
            xbrlDir: xbrlDir, dimensionKeywords: Xbrl.businessSegmentDimensionKeywords, contextMap: contextMap)
        return isGeographyAxis(facts)
    }

    /// `CurrentYearDuration` / `CurrentYearInstant` と、それに連結・非連結 member が付いた
    /// コンテキスト。`Prior*` は当期ではない。FilingDate / Interim / YTD は使わない。
    static func isCurrentYearContext(_ contextRef: String) -> Bool {
        if contextRef.contains("Prior") { return false }
        return contextRef.contains("CurrentYearDuration") || contextRef.contains("CurrentYearInstant")
    }

    /// 単一セグメント専用タグの本文。空・空白だけは nil。製品90％の散文や集中度マーカーは見ない。
    /// 当期コンテキストの本文だけを返す。`Prior*` は無視する（7063 の前年定型文）。
    static func dedicatedSingleSegmentDisclosureText(xbrlDir: URL) -> String? {
        dedicatedSingleSegmentDisclosureTexts(xbrlDir: xbrlDir).currentYear
    }

    /// 当期コンテキストの専用タグ本文と、期間を問わない最初の本文。
    /// 報告セグメント売上が当期 2 以上のときは Prior 本文を省略判定に使わない。
    static func dedicatedSingleSegmentDisclosureTexts(xbrlDir: URL) -> (
        currentYear: String?, any: String?
    ) {
        var currentYear: String?
        var any: String?
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: singleSegmentDisclosureTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    let text = (try? SwiftSoup.parse(block.content)).map { bs4Text($0, strip: true) } ?? block.content
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if any == nil { any = trimmed }
                    if let contextRef = block.contextRef, isCurrentYearContext(contextRef),
                        currentYear == nil
                    {
                        currentYear = trimmed
                    }
                    if currentYear != nil, any != nil { return (currentYear, any) }
                }
            }
        }
        return (currentYear, any)
    }

    /// 省略に使ってよい専用タグ本文。当期の報告セグメント売上 member が 2 以上なら nil。
    /// 1 以下なら当期本文、無ければ Prior を含む最初の本文（9853）。
    static func dedicatedSingleSegmentTagTrustedForOmission(xbrlDir: URL) -> String? {
        if currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: xbrlDir) >= 2 {
            return nil
        }
        let texts = dedicatedSingleSegmentDisclosureTexts(xbrlDir: xbrlDir)
        return texts.currentYear ?? texts.any
    }

    /// 単一セグメント専用タグに本文があるか。製品90％の文だけでは単一セグメントにしない。
    static func hasDedicatedSingleSegmentDisclosureTag(xbrlDir: URL) -> Bool {
        dedicatedSingleSegmentDisclosureText(xbrlDir: xbrlDir) != nil
    }

    /// 当期の報告セグメント（OperatingSegments 系）で売上/収益 fact を持つ member。
    /// 小計・調整・全社・報告対象外の「その他」は除く。
    static func currentYearReportableOperatingSegmentSalesMembers(xbrlDir: URL) -> Set<String> {
        let contextMap = loadDimensionContextMap(xbrlDir: xbrlDir)
        let facts = extractFactsByDimension(
            xbrlDir: xbrlDir, dimensionKeywords: Xbrl.businessSegmentDimensionKeywords,
            contextMap: contextMap)
        var members: Set<String> = []
        for fact in facts {
            guard isCurrentYearContext(fact.contextRef) else { continue }
            guard factsContainRecognizedAmountTag([fact]) else { continue }
            guard let member = XBRLUtils.primaryBreakdownMember(fact.dimensions) else { continue }
            guard !Xbrl.segmentSubtotalMemberNames.contains(member),
                !BreakdownMemberRoles.isReconciling(member),
                !Xbrl.segmentOtherBusinessMemberNames.contains(member)
            else { continue }
            members.insert(member)
        }
        return members
    }

    static func currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: URL) -> Int {
        currentYearReportableOperatingSegmentSalesMembers(xbrlDir: xbrlDir).count
    }

    /// 当期コンテキストの専用タグがあり、かつ当期の報告セグメント売上 member が 2 以上。
    static func dedicatedTagDisagreesWithCurrentYearReportableSegments(xbrlDir: URL) -> Bool {
        dedicatedSingleSegmentDisclosureTexts(xbrlDir: xbrlDir).currentYear != nil
            && currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: xbrlDir) >= 2
    }

    static func applyingDedicatedTagDisagreementWarning(
        to snapshot: BreakdownSnapshot
    ) -> BreakdownSnapshot {
        var copy = snapshot
        copy.needsReview = true
        let warning = breakdownWarningSingleSegmentTagDisagreesWithCurrentYearReportableSegments
        if !copy.warnings.contains(warning) {
            copy.warnings.append(warning)
        }
        return copy
    }

    /// 連結財務諸表注記から地域別（所在地別）の**外部売上**情報を抽出する。
    ///
    /// IFRS「地域別の情報」で外部顧客売上を省略し非流動資産だけを載せる会社（日本精工型）では、
    /// 資産表を候補から外し、注記「売上高」の収益の分解（地域×事業マトリクス）へフォールバックする。
    ///
    /// 関連情報「地域ごとの情報」と GeographicArea facts だけ。報告セグメント（OperatingSegments）
    /// の地域名行はコピーしない（省略は same_as: segment）。
    static func extractGeographyInfo(xbrlDir: URL) -> ExtractedBreakdown {
        let dedicated = Xbrl.geographyTextBlockTags.subtracting(Xbrl.geographyMixedTextBlockTags)
        // US-GAAP 注記23 型（野村）: 小見出し「［地域別情報］」があればその下の表だけを使う。
        // 既定キーワード「地域別」は散文（耐用年数・トレーディング資産・国内/海外税引前利益）にも
        // 当たり、無関係な表が候補の先頭に並ぶ。見出し型（句点なし）の一致に限る。
        let note23Tables = extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: [],
            mixedTags: [Xbrl.notesToConsolidatedFinancialStatementsUSGAAPTextBlock],
            dedicatedHeading: "地域ごとの情報",
            mixedKeywords: Xbrl.usgaapNote23GeographyHeadingKeywords,
            skipGeographyAssetMetricTables: true,
            mixedHeadingLikeOnly: true,
            dropOfWhichRegionColumns: true
        )
        if !note23Tables.isEmpty {
            return buildResult(
                xbrlDir: xbrlDir, tables: note23Tables,
                dimensionKeywords: Xbrl.geographyDimensionKeywords)
        }
        var tables = extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: dedicated,
            mixedTags: Xbrl.geographyMixedTextBlockTags,
            dedicatedHeading: "地域ごとの情報",
            mixedKeywords: Xbrl.geographyHeadingKeywords,
            skipGeographyAssetMetricTables: true,
            dropOfWhichRegionColumns: true
        )
        // 地域注記側に売上表が残らない（売上省略＋資産表除外）ときだけ、
        // 収益の分解（NotesNetSales）から地域行のある表を拾う。
        // 単に tables.isEmpty だけでは不十分（地域専用 TextBlock 無しの誤発火を防ぐ）。
        if tables.isEmpty,
            hasDedicatedGeographyTextBlock(xbrlDir: xbrlDir)
                || hasGeographyRevenueOmissionMarker(xbrlDir: xbrlDir)
                || segmentNoteHasGeographyHeading(xbrlDir: xbrlDir)
        {
            let revenueDecomp = extractFromTextBlocks(
                xbrlDir: xbrlDir,
                dedicatedTags: Xbrl.geographyRevenueDecompositionTextBlockTags,
                mixedTags: [],
                dedicatedHeading: Xbrl.geographyRevenueDecompositionHeading,
                mixedKeywords: [],
                skipGeographyAssetMetricTables: true,
                dropOfWhichRegionColumns: true
            ).map { table in
                var copy = table
                copy.markdown = trimAfterRegionSection(narrowingToRegionMarketSection(table.markdown))
                return copy
            }.filter(tableHasGeographyRegionLabels)
            // 報告セグメントが地域区分で、収益分解の地域の行がセグメントより細かくないときは、セグメントがそのまま
            // 地域別（same_as: segment）。表で地域別を作らない（2813: 日本・米国のセグメントと日本・米国の2行）。
            // 電通のように地域がセグメント（国内・海外）より細かい（日本・EMEA・米州・APAC）ときは表を使う。
            if !revenueDecomp.isEmpty,
                !decompositionIsNoFinerThanGeographicSegments(revenueDecomp, xbrlDir: xbrlDir)
            {
                tables = revenueDecomp
            }
        }
        // 前期 TextBlock だけが残るとき（2146 S100YKK1 / 1968 S100TU63）は当期の地域表が無い。
        // Prior コンテキストの比較表に当期行がある場合（1887 / 4568）は html を残す。
        // 報告セグメント facts へのフォールバックはしない（軸を混ぜない）。
        let result = buildResult(
            xbrlDir: xbrlDir, tables: tables, dimensionKeywords: Xbrl.geographyDimensionKeywords)
        // IFRS で地域別の専用 TextBlock が無く、セグメント注記の小見出し
        // 「(2）営業収益の地域別内訳」の下に地域表だけがある型（8698 S100YM8I）。
        // 地域注記・報告セグメントのどちらからも取れないときだけ、IFRS セグメント注記を
        // 見出し型一致で走査する（資産表は見出しの除外語と直近の指標キャプションで落とし、
        // 地域ラベル行のある表に限る。テクマトリックス S100YL8T は売上省略＋非流動資産表のみ）。
        if result.method == "not_found" || geographyTablesAreAllPriorPeriod(result) {
            let segmentNoteTables = extractFromTextBlocks(
                xbrlDir: xbrlDir,
                dedicatedTags: [],
                mixedTags: Xbrl.ifrsSegmentNoteGeographyFallbackTextBlockTags,
                dedicatedHeading: "地域ごとの情報",
                mixedKeywords: Xbrl.geographyHeadingKeywords,
                skipGeographyAssetMetricTables: true,
                mixedHeadingLikeOnly: true,
                dropOfWhichRegionColumns: true,
                mixedSkipNearestAssetCaptionTables: true
            ).filter(tableHasGeographyRegionLabels)
            if !segmentNoteTables.isEmpty {
                return buildResult(
                    xbrlDir: xbrlDir, tables: segmentNoteTables,
                    dimensionKeywords: Xbrl.geographyDimensionKeywords)
            }
            // J-GAAP で地域専用の注記が「セグメント情報に同様」と省略し、地域別の売上がセグメント注記の
            // 収益の分解（行=地域・列=事業）にある型（ダイキン 6367 S100OG1V〜S100YFQL）。
            let jgaapTables = jgaapSegmentNoteGeographyTables(xbrlDir: xbrlDir)
            if !jgaapTables.isEmpty {
                let jgaapResult = buildResult(
                    xbrlDir: xbrlDir, tables: jgaapTables,
                    dimensionKeywords: Xbrl.geographyDimensionKeywords)
                // 前期の表しか拾えないときは採用しない（従来の same_as 経路に戻す）。
                if !geographyTablesAreAllPriorPeriod(jgaapResult) { return jgaapResult }
            }
            // 地域専用タグが無く、セグメント注記に「地域ごとの情報（1）売上高」の表（列=地域）だけがある型
            // （2776 S100VL2N / 3556 S100UZQY。見出し「２．地域ごとの情報」の直後）。
            let columnTables = jgaapSegmentNoteRegionColumnTables(xbrlDir: xbrlDir)
            if !columnTables.isEmpty {
                let columnResult = buildResult(
                    xbrlDir: xbrlDir, tables: columnTables,
                    dimensionKeywords: Xbrl.geographyDimensionKeywords)
                if !geographyTablesAreAllPriorPeriod(columnResult) { return columnResult }
            }
        }
        return result
    }

    /// 列が地域の売上表（見出し行に 日本/国内/本邦 の列があり、データ列が3つ以上）か。
    /// 有形固定資産の同形の表は、見出しと直前キャプションの除外で落とす（`mixedSkipNearestAssetCaptionTables`）。
    static func tableHasRegionColumnHeaders(_ table: BreakdownTable) -> Bool {
        // 減損損失・のれん・償却の表は地域列でも売上ではない（5632 の近傍表）。
        let nonSalesWords = ["減損", "のれん", "償却", "固定資産", "資産", "顧客", "相手先", "セグメント名", "氏名", "名称"]
        let head = table.markdown.split(separator: "\n").prefix(8).joined()
        if nonSalesWords.contains(where: head.contains) { return false }
        for line in table.markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("|"), !trimmed.contains("---") else { continue }
            let cells = trimmed.split(separator: "|", omittingEmptySubsequences: true)
                .map { String($0).filter { !$0.isWhitespace } }
                .filter { !$0.isEmpty }
            // 数値の行まで来たら見出しは終わり。
            let numeric = cells.filter {
                !$0.isEmpty && $0.allSatisfy { "0123456789,.△▲-−()".contains($0) }
            }
            if numeric.count >= 2 { return false }
            guard cells.count >= 3 else { continue }
            // 見出しのセル全体が地域名（国内(日本) など短い表記まで）。表の値の列に日本が出るだけの表は除く。
            if cells.contains(where: { cell in
                cell.count <= 8 && ["日本", "国内", "本邦"].contains(where: cell.contains)
            }) {
                return true
            }
        }
        return false
    }

    /// J-GAAP セグメント注記の「地域ごとの情報」見出しの下にある、列が地域の売上表。
    /// 報告セグメントが地域区分の会社はセグメントがそのまま地域別（same_as: segment）なので使わない。
    static func jgaapSegmentNoteRegionColumnTables(xbrlDir: URL) -> [BreakdownTable] {
        if reportableSegmentsAreGeographic(xbrlDir: xbrlDir) { return [] }
        return extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: [],
            mixedTags: Xbrl.jgaapSegmentNoteGeographyFallbackTextBlockTags,
            dedicatedHeading: "地域ごとの情報",
            mixedKeywords: ["地域ごとの情報"],
            skipGeographyAssetMetricTables: true,
            mixedHeadingLikeOnly: true,
            dropOfWhichRegionColumns: true,
            mixedSkipNearestAssetCaptionTables: true
        ).filter(tableHasRegionColumnHeaders)
    }

    /// 地域の表が前期のものだけで、当期の表が無い（ダイキン S100OG1V: 前期の比較表だけが残る）。
    static func geographyTablesAreAllPriorPeriod(_ result: ExtractedBreakdown) -> Bool {
        !result.tables.isEmpty
            && result.tables.allSatisfy { $0.period == "前期" && !htmlTableHasCurrentPeriodRow($0) }
    }

    /// 当期の報告セグメントがすべて地域区分（日本・米国、国内事業・海外事業など）か。
    static func reportableSegmentsAreGeographic(xbrlDir: URL) -> Bool {
        let members = SegmentBreakdownResolver.currentSegmentMembers(
            in: extractReportableSegmentInfo(xbrlDir: xbrlDir).facts)
        return segmentMembersAreGeographic(members)
    }

    /// member 名がすべて地域区分か。`Usa` は member 名の略記（2813 の UsaMember）。「Usage」などは地域にしない。
    static func segmentMembersAreGeographic(_ members: [String]) -> Bool {
        guard !members.isEmpty else { return false }
        if BreakdownNormalizer.allMembersAreGeography(members) { return true }
        return members.allSatisfy { member in
            Xbrl.segmentGeographyMemberKeywords.contains(where: member.contains)
                || (member.contains("Usa") && !member.contains("Usage"))
        }
    }

    /// 収益分解の表のデータ行数。地域の語の一致は使わない（EMEA・APAC などの略称は語に無い）。
    /// 見出しの行は数えず、最初の小計・合計の行、または収益認識の時期の行（一時点・一定期間。2813）で数えるのを止める。
    static func decompositionDataRowCount(_ markdown: String) -> Int {
        let headerWords = ["地域", "区分", "売上", "収益", "内訳", "セグメント"]
        let stopWords = ["計", "外部顧客", "時期", "一時点", "一定期間"]
        var count = 0
        for raw in rowLabelsFromMarkdown(markdown) {
            let label = raw.filter { !$0.isWhitespace }
            if label.isEmpty { continue }
            if stopWords.contains(where: label.contains) { break }
            if headerWords.contains(where: label.contains) { continue }
            count += 1
        }
        return count
    }

    /// 収益分解の地域表の地域の行数が、地域区分の報告セグメントの数以下か（セグメントと同じ粒度）。
    static func decompositionIsNoFinerThanGeographicSegments(
        _ tables: [BreakdownTable], xbrlDir: URL
    ) -> Bool {
        let members = SegmentBreakdownResolver.currentSegmentMembers(
            in: extractReportableSegmentInfo(xbrlDir: xbrlDir).facts)
        guard segmentMembersAreGeographic(members) else { return false }
        return tables.allSatisfy { table in
            decompositionDataRowCount(table.markdown) <= members.count
        }
    }

    /// 地域専用の注記が省略されているとき、J-GAAP セグメント注記の収益の分解表（行が地域名）を候補にする。
    /// 地域専用の注記がある書類に限る。報告セグメントが地域別の会社は、その表がセグメントそのもの
    /// （same_as: segment）なので使わない。
    static func jgaapSegmentNoteGeographyTables(xbrlDir: URL) -> [BreakdownTable] {
        guard hasDedicatedGeographyTextBlock(xbrlDir: xbrlDir) else { return [] }
        if reportableSegmentsAreGeographic(xbrlDir: xbrlDir) { return [] }
        return extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: [],
            mixedTags: Xbrl.jgaapSegmentNoteGeographyFallbackTextBlockTags,
            dedicatedHeading: "地域ごとの情報",
            mixedKeywords: Xbrl.jgaapSegmentNoteGeographyFallbackHeadingKeywords,
            skipGeographyAssetMetricTables: true,
            mixedHeadingLikeOnly: true,
            dropOfWhichRegionColumns: true,
            mixedSkipNearestAssetCaptionTables: true
        ).filter(tableHasGeographyRegionLabels).map { table in
            var copy = table
            copy.markdown = keepingConsolidatedColumn(trimToSegmentSalesSection(table.markdown))
            return copy
        }
    }

    /// 列見出しに「連結財務諸表計上額」（連結計上額）がある表は、行ラベルの列とその列だけにする。
    /// 無い表は、見出しが「計」「合計」の列が2つ以上あるとき、最も右の列だけにする。
    /// 事業別の列（計・その他・合計・調整額）を残すと、列選択が「その他」事業を含まない「計」を選び、
    /// 警告なしで地域別の数字が少なく保存されるため（ダイキン S100W3XO: 「計」を選ぶと合計が97.8%）。
    /// 該当する列が無い、または見出し行が複数の列に当たる表は、そのまま返す。
    static func keepingConsolidatedColumn(_ markdown: String) -> String {
        let grid = markdownToGrid(markdown)
        var columnIndex: Int?
        for row in grid.prefix(3) {
            let hits = row.indices.dropFirst().filter { index in
                let compact = row[index].filter { !$0.isWhitespace }
                return compact.contains("連結") && compact.contains("計上額")
            }
            if hits.count == 1 {
                columnIndex = hits[0]
                break
            }
            if hits.count > 1 { return markdown }
        }
        if columnIndex == nil {
            // 連結計上額の列が無い表（積水化学 S100YBAY: 「計」が報告セグメント小計と総合計の2列）は、
            // 見出しが「計」「合計」の列のうち最も右の列（総合計）だけにする。
            for row in grid.prefix(3) {
                let totals = row.indices.dropFirst().filter { index in
                    let compact = row[index].filter { !$0.isWhitespace }
                    return compact == "計" || compact == "合計"
                }
                if totals.count >= 2, let last = totals.last {
                    columnIndex = last
                    break
                }
            }
        }
        guard let columnIndex else { return markdown }
        let narrowed = grid.map { row in
            columnIndex < row.count ? [row[0], row[columnIndex]] : [row[0]]
        }
        return gridToMarkdown(narrowed)
    }

    /// 収益分解の表が「サービス別」などの節と「地域市場別内訳」の節を縦に積み、列が事業・小計・調整・合計の形
    /// （4324 S100QHOJ）。見出し行・地域の節の行・「小計」列だけにする。事業の列（国内事業 / 海外事業）を残すと
    /// 列が地域の表と読まれて事業が地域の行になり、節の前の合計行が小計として重複するため。
    /// 形が揃わない表（節の見出しが無い、前に別の節の合計が無い、小計の列が無い）はそのまま返す。
    static func narrowingToRegionMarketSection(_ markdown: String) -> String {
        let grid = markdownToGrid(markdown)
        func label(_ row: [String]) -> String {
            (row.first ?? "").filter { !$0.isWhitespace }
        }
        guard
            let section = grid.indices.first(where: {
                Xbrl.geographyMarketSectionLabels.contains(label(grid[$0]))
            }),
            grid[..<section].contains(where: { label($0) == "合計" }),
            let headerEnd = grid[..<section].lastIndex(where: { row in
                row.dropFirst().contains { $0.filter { !$0.isWhitespace } == "小計" }
            }),
            let column = grid[headerEnd].indices.dropFirst().first(where: {
                grid[headerEnd][$0].filter { !$0.isWhitespace } == "小計"
            }),
            let end = grid.indices.first(where: { $0 > section && label(grid[$0]) == "合計" })
        else { return markdown }
        let body = grid[(section + 1)...end]
        guard body.allSatisfy({ column < $0.count && XBRLUtils.parseHtmlNumber($0[column]) != nil })
        else { return markdown }
        let narrowed = (Array(grid[...headerEnd]) + Array(body)).map { row in
            column < row.count ? [row[0], row[column]] : [row[0]]
        }
        return gridToMarkdown(narrowed)
    }

    /// 収益分解の表で、行ラベル「地域別」の節（日本・海外…）のあとに続く別の節（「財又はサービスの移転時期」の一時点・
    /// 一定の期間、顧客との契約から生じる収益の合計など）を落とす。地域の行に時期の行が混ざり、地域の和が合わなくなるため
    /// （7438 S100YEX8: 日本・海外の後に一時点・一定の期間）。「地域別」の行が無い表、節の後に区切りが無い表はそのまま返す。
    static func trimAfterRegionSection(_ markdown: String) -> String {
        let grid = markdownToGrid(markdown)
        func label(_ row: [String]) -> String {
            (row.first ?? "").filter { !$0.isWhitespace }
        }
        guard let section = grid.indices.first(where: { label(grid[$0]) == "地域別" }),
            let stop = grid.indices.first(where: { index in
                guard index > section else { return false }
                let name = label(grid[index])
                return ["財又は", "財または", "収益認識の時期", "顧客との契約から生じる収益", "その他の収益", "外部顧客への売上"]
                    .contains { name.hasPrefix($0) }
            })
        else { return markdown }
        return gridToMarkdown(Array(grid[..<stop]))
    }

    /// セグメント注記の表の、売上の節の後に続く「セグメント利益」「セグメント資産」「その他の項目（減価償却費…）」の
    /// 節を落とす。地域列の正規化が、その節の資産系の行で後続の行を捨てて地域行を失うため（ダイキン S100W3XO）。
    /// 先頭行（列見出し）は残し、該当する行が無ければ表をそのまま返す。
    static func trimToSegmentSalesSection(_ markdown: String) -> String {
        let grid = markdownToGrid(markdown)
        let stopPrefixes = [
            "セグメント利益", "セグメント損失", "セグメント損益", "セグメント資産", "セグメント負債",
            "その他の項目",
        ]
        guard let stop = grid.indices.dropFirst().first(where: { index in
            guard let label = grid[index].first(where: {
                !$0.trimmingCharacters(in: .whitespaces).isEmpty
            }) else { return false }
            let compact = label.filter { !$0.isWhitespace }
            return stopPrefixes.contains { compact.hasPrefix($0) }
        }) else { return markdown }
        return gridToMarkdown(Array(grid[..<stop]))
    }

    /// markdown 表のデータ行先頭セル（行ラベル）に地域名キーワードが十分あるか。
    /// 列が地域・行が事業の表（収益分解の転置形）は落とす。
    static func tableHasGeographyRegionLabels(_ table: BreakdownTable) -> Bool {
        // 均等割りの全角空白（「日　　　本」「米　　　国」）は詰めてから照合する（8698 S100YM8I）。
        let labels = rowLabelsFromMarkdown(table.markdown).map {
            $0.filter { !$0.isWhitespace }
        }
        func isRegionName(_ label: String) -> Bool {
            Xbrl.segmentSpecificGeographyLabelKeywordsJa.contains(where: label.contains)
                || Xbrl.geographyRegionTableExtraRowLabelKeywordsJa.contains(where: label.contains)
        }
        let hits = labels.filter(isRegionName)
        if hits.count >= 2 { return true }
        // 日本と海外の2行だけの地域分解（7438: 事業の列に日本・海外の行）。「海外」は単独では地域名にしない。
        if hits.count == 1, hits.contains(where: { $0.contains("日本") || $0.contains("本邦") }),
            labels.contains(where: { $0.contains("海外") })
        {
            return true
        }
        // 地域が列に並ぶ横並びの1行表（3388: 日本・北米・その他、3553: 日本・中国・アメリカ・その他）。
        // 行が事業の転置形は従来どおり落とす（行ラベルが売上・収益の合計行だけの表に限る）。
        let onlyTotalRow = labels.isEmpty
            || (labels.count == 1 && ["収益", "売上", "外部顧客"].contains(where: labels[0].contains))
        if onlyTotalRow, let header = markdownToGrid(table.markdown).first {
            let headerHits = header.dropFirst().filter { cell in
                isRegionName(cell.filter { !$0.isWhitespace })
            }
            return headerHits.count >= 2
        }
        return false
    }

    /// Prior コンテキストの比較表に「当連結会計年度」行があるか（1887 / 4568）。
    static func htmlTableHasCurrentPeriodRow(_ table: BreakdownTable) -> Bool {
        table.markdown.contains("当連結会計年度") || table.markdown.contains("当事業年度")
            || table.heading.contains("当連結会計年度")
    }

    private static let dedicatedGeographyTextBlockTags: Set<String> =
        Xbrl.geographyTextBlockTags.subtracting(Xbrl.geographyMixedTextBlockTags)

    private static func hasDedicatedGeographyTextBlock(xbrlDir: URL) -> Bool {
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let collector = TextBlockSAXCollector(targetTags: dedicatedGeographyTextBlockTags)
            let parser = XMLParser(data: data)
            parser.delegate = collector
            parser.parse()
            if !collector.blocks.isEmpty { return true }
            }
        }
        return false
    }

    /// J-GAAP のセグメント注記に「地域ごとの情報」の見出しがあるか（3388・7438: 地域専用の TextBlock は無く、
    /// 関連情報の「地域ごとの情報」は収益認識関係への参照・該当なしで、地域別売上は収益分解の表にある）。
    /// 見出しだけの判定。表は後段の `tableHasGeographyRegionLabels` が地域名の行・列で絞る。
    private static func segmentNoteHasGeographyHeading(xbrlDir: URL) -> Bool {
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(
                    targetTags: Xbrl.jgaapSegmentNoteGeographyFallbackTextBlockTags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    for source in omissionSentenceSources(in: block.content) {
                        for sentence in splitSentences(source) {
                            let s = sentence.filter { !$0.isWhitespace }
                            if s.count <= 40, !s.contains("。"),
                                geographyHeadingPattern.firstMatch(
                                    in: s, range: NSRange(s.startIndex..., in: s)) != nil
                            {
                                return true
                            }
                        }
                    }
                }
            }
        }
        return false
    }

    /// 地域専用 TextBlock 本文に売上省略マーカー（日本精工型）があるか。
    private static func hasGeographyRevenueOmissionMarker(xbrlDir: URL) -> Bool {
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let collector = TextBlockSAXCollector(targetTags: dedicatedGeographyTextBlockTags)
            let parser = XMLParser(data: data)
            parser.delegate = collector
            parser.parse()
            for block in collector.blocks where geographyRevenueOmissionMarker(in: block.content) {
                return true
            }
            }
        }
        return false
    }

    private static func geographyRevenueOmissionMarker(in html: String) -> Bool {
        let text = (try? SwiftSoup.parse(html)).map { bs4Text($0, strip: true) } ?? html
        let hasOmission = text.contains("記載を省略")
            || (text.contains("注記") && (text.contains("売上") || text.contains("収益")))
        guard hasOmission else { return false }
        return text.contains("売上") || text.contains("収益")
    }

    /// Markdown 表のデータ行（ヘッダー区切り線の後）から先頭セル＝行ラベルを取り出す。
    private static func rowLabelsFromMarkdown(_ markdown: String) -> [String] {
        var labels: [String] = []
        var pastSeparator = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("|") else { continue }
            if trimmed.contains("---") {
                pastSeparator = true
                continue
            }
            if !pastSeparator { continue }
            let parts = trimmed.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            let label = parts[1].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, XBRLUtils.parseHtmlNumber(label) == nil else { continue }
            labels.append(label)
        }
        return labels
    }

    /// 連結財務諸表注記（収益認識関係 / IFRS 売上収益）から「顧客との契約から生じる収益を
    /// 分解した情報」を抽出する。オークマ型（J-GAAP 収益認識関係）とブリヂストン・デンソー型
    /// （IFRS 売上収益注記）の両方を `revenueRecognitionTextBlockTags` で拾い、見出しは
    /// `revenueRecognitionHeading` に揃えて後段の LLM 振り分けを共通化する。
    static func extractRevenueRecognitionInfo(xbrlDir: URL) -> ExtractedBreakdown {
        let tables = extractFromTextBlocks(
            xbrlDir: xbrlDir,
            dedicatedTags: Xbrl.revenueRecognitionTextBlockTags,
            mixedTags: [],
            dedicatedHeading: revenueRecognitionHeading,
            mixedKeywords: []
        )
        return buildResult(xbrlDir: xbrlDir, tables: tables, dimensionKeywords: [])
    }

    /// 収益の「種類」（製商品の販売 / 知的財産権収入 等）だけに分解した表か。
    /// 住友ファーマの IFRS 売上収益注記はこの形で、製品別（ラツーダ等）はセグメント注記の
    /// 「製品及びサービスごとの情報」側にある。種類分解へ swap すると製品別を取り逃す。
    /// 契約負債残高など無関係な表が混ざっていても、連結 markdown に収益種類マーカーがあれば
    /// 種類分解とみなし、事業・製品の粒度ヒントが併存すれば種類分解ではないとみなす。
    static func isRevenueTypeOnlyDecomposition(_ tables: [BreakdownTable]) -> Bool {
        guard !tables.isEmpty else { return false }
        let joined = tables.map(\.markdown).joined(separator: "\n")
        let revenueTypeMarkers = [
            "製商品の販売", "物品の販売", "知的財産権収入", "知的財産収益", "ライセンス収入",
            // エーザイ等: 列が「医薬品販売による収益」「ライセンス供与による収益」。脚注の
            // 「ライセンス収入」だけに頼ると表本文だけの抽出時に種類分解と判定できず、
            // 製品別表（ニューロロジー/オンコロジー）を失う（実データ検証: S100YB05、2026-07-25）。
            "医薬品販売による収益", "ライセンス供与による収益",
            "医薬品の販売", "プロフィットシェア収入", "プロフィットシェア",
        ]
        guard revenueTypeMarkers.contains(where: { joined.contains($0) }) else { return false }
        // 事業・製品の具体名が併記されていれば種類分解ではない（ブリヂストン: タイヤ、デンソー: サーマル…）
        if revenueBreakdownBusinessHints.contains(where: { joined.contains($0) }) { return false }
        return true
    }

    /// segment 行（小計・調整行を除く）の member ラベルが全て地域名キーワードに一致するか。
    /// `BreakdownNormalizer.classifyAxis` と同じ「全一致 → geography」判定だが、数値による
    /// 小計判定（consolidatedSales が要る2次判定）は使わず、標準タクソノミの小計・調整
    /// member 名（1次判定）のみで segment 行を絞る。raw 抽出層では sales を持たないため。
    ///
    /// 軸判定に使う facts は売上/銀行粗利/保険収益の認識タグに限定する。`NumberOfEmployees` 等の
    /// 非金額ファクトに付く `OtherOperatingSegmentsAxisMember` が混ざると、報告セグメント自体は
    /// 地域別なのに geography 判定が壊れ、IFRS 売上収益注記への swap が起きなくなる
    /// （ブリヂストン S100XRPR 実データ検証 2026-07-24）。
    private static func isGeographyAxis(_ facts: [BreakdownFact]) -> Bool {
        let segmentMembers = facts.compactMap { fact -> String? in
            guard factsContainRecognizedAmountTag([fact]),
                  let member = XBRLUtils.primaryBreakdownMember(fact.dimensions),
                  !Xbrl.segmentSubtotalMemberNames.contains(member),
                  !BreakdownMemberRoles.isReconciling(member),
                  !Xbrl.segmentOtherBusinessMemberNames.contains(member)
            else { return nil }
            return member
        }
        // `BreakdownNormalizer.classifyAxis` と同じ基準を使う（重複ロジック回避。以前は本関数だけ
        // 独立した簡易版チェックを持っており、キッコーマン型「国内食品製造販売」等の事業区分×
        // 国内海外クロス集計を誤って地域軸と判定し、classifyAxis 側の修正が反映されなかった）。
        return BreakdownNormalizer.allMembersAreGeography(Array(Set(segmentMembers)))
    }

    // MARK: - HTML 表の構造化

    /// rowspan / colspan を展開してセル文字列の二次元グリッドにする。
    /// 同一 `td`/`th` にカテゴリが `<p>` で縦積みされているとき（7413 / 5237 / 272A）は
    /// 段落ごとに行へ展開する。見出しセルだけが積み `<p>` の表（geography 期間＋単位、
    /// エーザイ「医薬品販売／による収益」）は従来の `bs4Text` 結合のまま。
    static func expandTable(_ table: Element) -> [[String]] {
        var grid: [Int: [Int: String]] = [:]
        var rowIdx = 0
        guard let trs = try? table.select("tr") else { return [] }
        for tr in trs {
            let cells = (try? tr.select("td, th"))?.array() ?? []
            let stacks = cells.map(stackedParagraphs(in:))
            let slices = stackedExplodeCount(stacks)
            for slice in 0..<slices {
                var colIdx = 0
                for (cell, stack) in zip(cells, stacks) {
                    while grid[rowIdx]?[colIdx] != nil { colIdx += 1 }
                    let text: String
                    if slices > 1, let stack {
                        text = slice < stack.count ? stack[slice] : ""
                    } else {
                        text = bs4Text(cell, strip: true)
                    }
                    let rowspan = slices > 1 ? 1 : XBRLUtils.parseHtmlIntAttribute(cell, "rowspan")
                    let colspan = XBRLUtils.parseHtmlIntAttribute(cell, "colspan")
                    for r in 0..<max(rowspan, 0) {
                        for c in 0..<max(colspan, 0) {
                            grid[rowIdx + r, default: [:]][colIdx + c] = text
                        }
                    }
                    colIdx += colspan
                }
                rowIdx += 1
            }
        }
        guard !grid.isEmpty else { return [] }
        let maxRow = grid.keys.max()! + 1
        let maxCol = grid.values.compactMap { $0.keys.max() }.max()! + 1
        return (0..<maxRow).map { r in (0..<maxCol).map { c in grid[r]?[c] ?? "" } }
    }

    /// セル内の `<p>` が2つ以上なら、そのテキスト列（空段落も位置合わせのため残す）。
    /// 6482 は見出し「製品及びサービス別」の金額側が空 `<p>`。落とすと爆発せず、
    /// 残すと見出し行とロボット行がずれる（旧 7413 型）。
    static func stackedParagraphs(in cell: Element) -> [String]? {
        guard let paragraphs = try? cell.select("p") else { return nil }
        let texts = paragraphs.array().map { bs4Text($0, strip: true) }
        guard texts.count >= 2 else { return nil }
        let nonempty = texts.filter { !$0.isEmpty }
        return nonempty.isEmpty ? nil : texts
    }

    /// ラベル列と金額列が同じ段落数で縦積みされている行だけ爆発する。
    static func stackedExplodeCount(_ stacks: [[String]?]) -> Int {
        let stacked = stacks.compactMap { $0 }
        guard let amounts = stacked.first(where: isStackedAmountParagraphs),
              let labels = stacked.first(where: isStackedLabelParagraphs),
              amounts.count == labels.count, amounts.count >= 2
        else { return 1 }
        return amounts.count
    }

    private static let stackedAmountDashes: Set<String> = [
        "―", "－", "-", "−", "—", "─", "‐",
    ]

    private static func isStackedAmountPlaceholder(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return compact.isEmpty
    }

    /// 空段落は見出し行の位置合わせ。実金額／ダッシュが2つ以上あれば金額スタック。
    private static func isStackedAmountParagraphs(_ texts: [String]) -> Bool {
        guard texts.count >= 2 else { return false }
        var amountCount = 0
        for text in texts {
            if XBRLUtils.parseHtmlNumber(text) != nil || stackedAmountDashes.contains(text) {
                amountCount += 1
                continue
            }
            if isStackedAmountPlaceholder(text) { continue }
            return false
        }
        return amountCount >= 2
    }

    private static func isStackedLabelParagraphs(_ texts: [String]) -> Bool {
        texts.contains {
            !$0.isEmpty && XBRLUtils.parseHtmlNumber($0) == nil && !stackedAmountDashes.contains($0)
        }
    }

    /// グリッドを列幅揃えの Markdown テーブル文字列にする。
    static func gridToMarkdown(_ grid: [[String]]) -> String {
        guard !grid.isEmpty else { return "" }
        let colCount = grid.map(\.count).max()!
        let colWidths = (0..<colCount).map { c in
            grid.map { row in c < row.count ? row[c].unicodeScalars.count : 0 }.max()!
        }
        var lines: [String] = []
        for (i, row) in grid.enumerated() {
            let cells = (0..<colCount).map { c -> String in
                let text = c < row.count ? row[c] : ""
                return text + String(repeating: " ", count: max(0, colWidths[c] - text.unicodeScalars.count))
            }
            lines.append("| " + cells.joined(separator: " | ") + " |")
            if i == 0 {
                lines.append("|" + colWidths.map { String(repeating: "-", count: $0 + 2) }.joined(separator: "|") + "|")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Markdown 表をセルグリッドへ戻す（`gridToMarkdown` の逆）。
    static func markdownToGrid(_ markdown: String) -> [[String]] {
        var grid: [[String]] = []
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("|") else { continue }
            let body = trimmed.dropFirst().dropLast()
            let cells = body.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if cells.allSatisfy({ $0.allSatisfy({ $0 == "-" || $0 == ":" || $0 == " " }) }) {
                continue
            }
            grid.append(cells)
        }
        return grid
    }

    /// 数値セルが1つも無い表か。
    static func gridHasNumericValue(_ grid: [[String]]) -> Bool {
        grid.contains { row in row.contains { XBRLUtils.parseHtmlNumber($0) != nil } }
    }

    /// 単位キャプションだけ／空の装飾表か。セグメント↔製品の対応表など、数値の無い定性開示は false。
    /// dedicated 地域売上 TextBlock が Prior/Current に分かれるとき、単位表が1枚目だと
    /// `applyPeriodOrdering` がデータ表を当期と誤ラベルする（実データ: 6490 / S100YD79）。
    static func isUnitCaptionOrDecorativeStub(_ grid: [[String]]) -> Bool {
        guard !gridHasNumericValue(grid) else { return false }
        let cells = grid.flatMap { $0 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if cells.isEmpty { return true }
        return cells.allSatisfy(isUnitCaptionOrDecorativeCell)
    }

    private static let decorativeStubCells: Set<String> = ["－", "─", "-", "—", "―", "・"]

    /// 「単位：百万円」等のキャプション検出。定数パターンのため静的に保持する。
    private static let unitCaptionPattern = try! NSRegularExpression(pattern: #"単位[：:﹕︰]([^）)\]】]{1,40})"#)

    private static func isUnitCaptionOrDecorativeCell(_ cell: String) -> Bool {
        if decorativeStubCells.contains(cell) { return true }
        guard cell.unicodeScalars.count <= 40 else { return false }
        return parseUnitCaption(cell) != nil
    }

    static func markdownHasNumericValue(_ markdown: String) -> Bool {
        markdown.split(separator: "\n", omittingEmptySubsequences: false).contains { line in
            line.split(separator: "|", omittingEmptySubsequences: false).contains {
                XBRLUtils.parseHtmlNumber(String($0).trimmingCharacters(in: .whitespaces)) != nil
            }
        }
    }

    /// グリッドの見出し／キャプション行から単位を拾う。無ければ数値セルの「6,553,546千円」
    /// のような接尾辞、および数値行に混ざった「（単位：千円）」セルも見る
    /// （実データ: 2139 S100YHNL）。
    static func unitCaption(from grid: [[String]]) -> String? {
        let captionRows = grid.filter { row in
            !row.contains { XBRLUtils.parseHtmlNumber($0) != nil }
        }
        if let token = parseUnitCaption(captionRows.flatMap { $0 }.joined(separator: " ")) {
            return token
        }
        for cell in grid.flatMap({ $0 }) {
            if let token = parseUnitCaption(cell) { return token }
        }
        return parseUnitCaption(grid.flatMap { $0 }.joined(separator: " "))
    }

    /// 「（単位：百万円）」「(Thousands of yen)」等から単位語を取り出す。
    /// 単位専用表を period 候補から落とすとき、この文字列を後続データ表へ引き継ぐ。
    static func parseUnitCaption(_ text: String) -> String? {
        let compact = text
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        guard !compact.isEmpty else { return nil }

        let ns = compact as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let match = unitCaptionPattern.firstMatch(in: compact, options: [], range: range),
            match.numberOfRanges > 1
        {
            let captured = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet(charactersIn: "：: 　"))
            if !captured.isEmpty { return captured }
        }

        for token in AmountUnit.prefixedCaptionTokens where compact.contains(token) {
            return token
        }

        let lower = compact.lowercased()
        if lower.contains("million") && (lower.contains("yen") || lower.contains("jpy")) {
            return "百万円"
        }
        if (lower.contains("thousand") || lower.contains("thousands"))
            && (lower.contains("yen") || lower.contains("jpy"))
        {
            return "千円"
        }
        // 「（単位：円）」のみ。百万円等は token が先に当たる。部分一致の「円」は使わない。
        if compact.contains("単位"), compact == "（単位：円）" || compact == "(単位：円)"
            || compact == "単位：円" || compact == "単位:円"
        {
            return "円"
        }
        return nil
    }

    /// LLM user prompt の表区切り行。単位専用表は markdown に残さないので unit= で渡す。
    static func llmUserPromptTableHeader(index: Int, table: BreakdownTable) -> String {
        var line =
            "--- table_index=\(index) heading=\(table.heading) period=\(table.period ?? "不明")"
        if let unit = table.unitCaption, !unit.isEmpty {
            line += " unit=\(unit)"
        }
        line += " ---"
        return line
    }

    /// geography / business LLM 正規化器が共有する user prompt 本体。
    static func llmUserPrompt(tables: [BreakdownTable], consolidatedSales: Double) -> String {
        var lines: [String] = []
        lines.append("連結外部売上高（円、比較の分母）: \(Int(consolidatedSales))")
        lines.append("")
        lines.append("候補テーブル:")
        for (index, table) in tables.enumerated() {
            lines.append(llmUserPromptTableHeader(index: index, table: table))
            if let unit = table.unitCaption, !unit.isEmpty {
                lines.append("単位: \(unit)")
            }
            lines.append(table.markdown)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// 収益認識表の「顧客との契約から認識した収益」行の連結金額（円）。
    /// 当期表を優先。債権・契約資産行は対象外。合計列（事業グループ小計）ではなく
    /// 連結金額列があるマトリクスだけを対象にする（パンパシHD型の行小計は拾わない）。
    static func customerContractConsolidatedYen(tables: [BreakdownTable]) -> Double? {
        let current = tables.filter { $0.period == "当期" }
        let ordered = current + tables.filter { $0.period != "当期" }
        for table in ordered {
            if let yen = customerContractConsolidatedYen(in: table) { return yen }
        }
        return nil
    }

    private static func customerContractConsolidatedYen(in table: BreakdownTable) -> Double? {
        let grid = markdownToGrid(table.markdown)
        guard grid.count >= 2 else { return nil }
        guard let consolidatedCol = consolidatedAmountColumnIndex(in: grid) else { return nil }

        let contractMarkers = ["顧客との契約から認識した収益", "顧客との契約から生じる収益"]
        let exclude = ["債権", "契約資産", "契約負債"]
        for row in grid.dropFirst() {
            let label = row.first ?? ""
            guard contractMarkers.contains(where: { label.contains($0) }) else { continue }
            if exclude.contains(where: { label.contains($0) }) { continue }
            guard consolidatedCol < row.count,
                  let raw = XBRLUtils.parseHtmlNumber(row[consolidatedCol]), raw != 0
            else { continue }
            return raw * yenMultiplier(for: table)
        }
        return nil
    }

    /// 数値の無い先頭行を見出しとみなす。改ページ結合後の2段見出し
    /// （期間行の下に「連結金額」）も拾う。
    private static func headerRows(in grid: [[String]]) -> [[String]] {
        var rows: [[String]] = []
        for row in grid {
            if row.contains(where: { XBRLUtils.parseHtmlNumber($0) != nil }) { break }
            rows.append(row)
        }
        return rows
    }

    private static func compactHeaderCell(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }

    /// 見出し行全体から連結金額列を探す。前期/当期が並ぶ比較表では当期列を優先する。
    private static func consolidatedAmountColumnIndex(in grid: [[String]]) -> Int? {
        let headers = headerRows(in: grid)
        guard !headers.isEmpty else { return nil }
        let preferences = ["連結金額", "連結合計", "連結計"]
        var matches: [(col: Int, pref: Int)] = []
        for row in headers {
            let compact = row.map(compactHeaderCell)
            for (prefIndex, pref) in preferences.enumerated() {
                for (col, cell) in compact.enumerated() where cell == pref {
                    matches.append((col, prefIndex))
                }
            }
        }
        guard !matches.isEmpty else { return nil }
        let bestPref = matches.map(\.pref).min()!
        let preferred = matches.filter { $0.pref == bestPref }
        let current = preferred.filter { columnLooksLikeCurrentPeriod(headers, column: $0.col) }
        if let last = current.last { return last.col }
        return preferred.last?.col
    }

    private static func columnLooksLikeCurrentPeriod(_ headers: [[String]], column: Int) -> Bool {
        for row in headers {
            let cell = column < row.count ? row[column] : ""
            if textHasStandalonePeriodKeyword(cell, keywords: priorPeriodKeywords) { return false }
            if textHasStandalonePeriodKeyword(cell, keywords: currentPeriodKeywords) { return true }
        }
        return false
    }

    /// スキャン用: `detectUnitFromPreceding` 由来の caption を外し、スタブ／表内単位だけ残す。
    static func strippingPrecedingUnitCaptions(_ tables: [BreakdownTable]) -> [BreakdownTable] {
        tables.map { table in
            guard table.unitCaptionOrigin == .preceding else { return table }
            var copy = table
            copy.unitCaption = nil
            copy.unitCaptionOrigin = nil
            return copy
        }
    }

    /// `unitCaption`（`parseUnitCaption` の語）を優先し、無ければ表内の単位表記。
    /// `十億円` / `億円` を百万円扱いにしない（部分一致順にも依存させない）。
    /// 単位語が無いときの既定は百万円（顧客契約連結の決定論経路。LLM 経路は
    /// `BreakdownLLMAmountScale` が fail closed する）。
    private static func yenMultiplier(for table: BreakdownTable) -> Double {
        guard let token = BreakdownLLMAmountScale.headerUnitToken(from: table),
            let scale = BreakdownLLMAmountScale.yenScale(forHeaderToken: token)
        else { return Financial.millionYen }
        return scale
    }

    /// 地域の内数子列だけ落とす。geography 抽出経路からのみ呼ぶ。
    /// 2段見出し（アジア｜うち中国）も1段見出し（日本｜海外｜うち豪州）も、
    /// 地域の親／兄弟があるときだけ落とす。短い `うち…` だけでは落とさない
    /// （うち輸出高、売上高のうち外部顧客への売上高）。
    /// 行ラベル列（先頭）は残す（「うち豪州」が行として並ぶ表は LLM 後処理へ）。
    static func dropOfWhichHeaderColumns(_ grid: [[String]]) -> [[String]] {
        guard !grid.isEmpty else { return grid }
        let colCount = grid.map(\.count).max() ?? 0
        guard colCount > 1 else { return grid }
        var drop = Set<Int>()
        var regionParentByColumn = Array(repeating: false, count: colCount)
        for row in grid {
            let hasNumeric = row.contains { XBRLUtils.parseHtmlNumber($0) != nil }
            if hasNumeric { break }
            var rowHasRegion = false
            for col in 0..<colCount {
                let cell = col < row.count ? row[col] : ""
                if isGeographicRegionHeader(cell) {
                    regionParentByColumn[col] = true
                    rowHasRegion = true
                }
            }
            for col in 1..<colCount {
                let cell = col < row.count ? row[col] : ""
                if isOfWhichRegionChildHeader(
                    cell, parentIsRegion: regionParentByColumn[col] || rowHasRegion)
                {
                    drop.insert(col)
                }
            }
        }
        guard !drop.isEmpty else { return grid }
        return grid.map { row in
            row.enumerated().compactMap { drop.contains($0.offset) ? nil : $0.element }
        }
    }

    /// 指標名・勘定科目に見える「うち」（売上高のうち外部顧客への売上高 等）。
    private static let ofWhichMetricHeaderHints: [String] = [
        "売上", "収益", "利益", "顧客", "外部", "資産", "負債", "費用", "損失",
        "減価", "のれん", "設備", "投資", "償却", "従業員", "キャッシュ",
        "調整", "消去", "全社", "営業", "製造", "販管", "契約", "輸出",
    ]

    /// 地域区分の見出しセルか（うち内数ラベルは除く）。
    /// 親地域に（うち米国）が重なったセルは親として残す（3382 / 4005）。
    static func isGeographicRegionHeader(_ cell: String) -> Bool {
        let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if RevenueTableCandidates.geographyParentBeforeOfWhichAnnotation(trimmed) != nil {
            return true
        }
        guard !trimmed.contains("うち") else { return false }
        return Xbrl.segmentGeographyLabelKeywordsJa.contains(where: trimmed.contains)
    }

    /// 内数の地域子見出しか。短い `うち…` だけでは true にしない（うち輸出高）。
    /// うち中国（直後が地域名）か、地域親／兄弟があるうち豪州だけ true。
    static func isOfWhichRegionChildHeader(
        _ cell: String, parentIsRegion: Bool = false
    ) -> Bool {
        let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        if RevenueTableCandidates.geographyParentBeforeOfWhichAnnotation(trimmed) != nil {
            return false
        }
        guard trimmed.contains("うち") || trimmed.contains("内、") || trimmed.hasPrefix("内,")
        else { return false }
        if ofWhichMetricHeaderHints.contains(where: trimmed.contains) { return false }
        let compact = trimmed
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .replacingOccurrences(of: "（", with: "")
            .replacingOccurrences(of: "）", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
        guard compact.unicodeScalars.count <= 24 else { return false }
        guard let uchi = compact.range(of: "うち") ?? compact.range(of: "内、")
            ?? compact.range(of: "内,")
        else { return false }
        let after = String(compact[uchi.upperBound...])
        let afterIsRegion = Xbrl.segmentGeographyLabelKeywordsJa.contains(where: after.contains)
        if afterIsRegion { return true }
        return parentIsRegion && compact.hasPrefix("うち")
    }

    // MARK: - 当期/前期判定

    /// グリッド先頭3行のテキストから当期/前期を判定する。
    /// 期間語（前/当連結会計年度・事業年度・年度・期）に加え、`fiscalYearEnd` があれば
    /// （自…至…）と「YYYY年度」も照合する。
    static func detectPeriodFromGrid(_ grid: [[String]], fiscalYearEnd: String? = nil) -> String? {
        for row in grid.prefix(3) {
            if let period = parsePeriodCue(
                row.joined(), fiscalYearEnd: fiscalYearEnd, allowBareComparison: true)
            {
                return period
            }
        }
        return nil
    }

    /// キャプション・見出し・ヘッダー行から 当期/前期/比較 を取る。LLM は使わない。
    /// `allowBareComparison`: グリッド列見出しのように「前…当…」だけが並ぶときは比較。
    /// 導入文（「前連結会計年度及び当連結会計年度は以下のとおり」）は期間にしない。
    /// 当期純利益・前期比などの複合語は期間にしない。裸の 前期末/当期末 は期間として残す。
    static func parsePeriodCue(
        _ text: String, fiscalYearEnd: String? = nil, allowBareComparison: Bool = false
    ) -> String? {
        let compact = asciiDigits(text)
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: "\u{3000}", with: " ")
        guard !compact.isEmpty else { return nil }
        let hasCurrent = textHasStandalonePeriodKeyword(compact, keywords: currentPeriodKeywords)
        let hasPrior = textHasStandalonePeriodKeyword(compact, keywords: priorPeriodKeywords)
        if hasCurrent && hasPrior {
            if allowBareComparison || isBareComparisonPeriodLabel(compact) { return "比較" }
            return nil
        }
        if hasCurrent { return "当期" }
        if hasPrior { return "前期" }
        if let ikou = periodFromIkoubiDate(compact, fiscalYearEnd: fiscalYearEnd) {
            return ikou
        }
        if let fromDates = periodFromJapaneseDateRanges(compact, fiscalYearEnd: fiscalYearEnd) {
            return fromDates
        }
        return periodFromFiscalYearLabels(compact, fiscalYearEnd: fiscalYearEnd)
    }

    /// 期間語が複合語の一部なら無視する（当期純利益、前期比、前期末比、前年同期比 等）。
    /// 直後が「末」だけの 前期末/当期末 は残高日付キャプションとして残す。
    private static func textHasStandalonePeriodKeyword(_ text: String, keywords: [String]) -> Bool {
        for keyword in keywords {
            var searchStart = text.startIndex
            while let range = text.range(of: keyword, range: searchStart..<text.endIndex) {
                if !isNonPeriodCompoundContinuation(text[range.upperBound...]) {
                    return true
                }
                searchStart = range.upperBound
            }
        }
        return false
    }

    private static func isNonPeriodCompoundContinuation(_ after: Substring) -> Bool {
        if after.hasPrefix("比") || after.hasPrefix("末比") { return true }
        if after.hasPrefix("純利益") || after.hasPrefix("純損失") { return true }
        if after.hasPrefix("利益") || after.hasPrefix("損失") { return true }
        return false
    }

    /// XBRL TextBlock の contextRef から当期/前期を判定する。
    /// 専用地域売上・製品サービス別 TextBlock が Prior1YearDuration / CurrentYearDuration
    /// の2要素に分かれる会社（地域: ニチレイ・三菱UFJ・三井住友・オークマ、
    /// 製品: ファナック・任天堂・太陽誘電）では HTML 内に期間見出しが無く、
    /// ブロック単位の `applyPeriodOrdering` だと両方「前期」になるため、contextRef を正とする。
    static func periodLabel(fromContextRef contextRef: String?) -> String? {
        guard let contextRef, !contextRef.isEmpty else { return nil }
        if Xbrl.priorDurationContextPatterns.contains(where: contextRef.contains)
            || Xbrl.priorInstantContextPatterns.contains(where: contextRef.contains)
        {
            return "前期"
        }
        if Xbrl.durationContextPatterns.contains(where: contextRef.contains)
            || Xbrl.instantContextPatterns.contains(where: contextRef.contains)
        {
            return "当期"
        }
        return nil
    }

    /// 同一 TextBlock 内で、表から直前へ遡って期間キャプションを取る。
    /// 直前の短い兄弟だけだと、単位行やラッパー div で期間見出しを取りこぼす
    /// （FY2026 有報の収益認識・セグメントで 前/当連結会計年度（自…至…）が表の一段上にある型）。
    /// 直前表の専有キャプションは次表へ引き継がない（隣接対は pair に委ねる）。
    /// 「２．地域」「３．主要な顧客」など細目が挟まる期間見出しは、次の期間見出しまで共有する。
    /// `【…】` の別注記見出しは見ない。祖先側はキャプション形だけ採用し、導入文は見ない。
    private static func detectPeriodFromPreceding(
        _ table: Element, fiscalYearEnd: String?
    ) -> String? {
        var current: Element? = table
        var isAncestorLevel = false
        while let node = current {
            guard let parent = node.parent() else { break }
            var textsAfterLastTable: [String] = []
            var sectionPeriodText: String?
            var sectionOwnedByPrecedingTable = false
            var sawSubsectionAfterSectionCue = false
            var sawMajorSection = false
            for child in parent.getChildNodes() {
                guard child.siblingIndex < node.siblingIndex else { break }
                if let el = child as? Element, elementIsOrContainsTable(el) {
                    if sectionPeriodText != nil, !sawSubsectionAfterSectionCue {
                        sectionOwnedByPrecedingTable = true
                    }
                    textsAfterLastTable = []
                    continue
                }
                let text = precedingNodeText(child)
                if text.isEmpty { continue }
                if isMajorNoteSectionHeading(text) {
                    sawMajorSection = true
                    textsAfterLastTable = []
                    continue
                }
                if text.unicodeScalars.count > periodCaptionMaxLength { continue }
                if isUsablePeriodSectionCue(text, fiscalYearEnd: fiscalYearEnd) {
                    sectionPeriodText = text
                    sectionOwnedByPrecedingTable = false
                    sawSubsectionAfterSectionCue = false
                    textsAfterLastTable.append(text)
                    continue
                }
                if isSubsectionMarker(text) {
                    if sectionPeriodText != nil, !sectionOwnedByPrecedingTable {
                        sawSubsectionAfterSectionCue = true
                    }
                    textsAfterLastTable.append(text)
                    continue
                }
                textsAfterLastTable.append(text)
            }
            for text in textsAfterLastTable.reversed() {
                if isAncestorLevel, !isCaptionLikePeriodText(text) { continue }
                if let period = parsePeriodCue(text, fiscalYearEnd: fiscalYearEnd) {
                    return period
                }
            }
            if let cue = sectionPeriodText, !sectionOwnedByPrecedingTable,
               let period = parsePeriodCue(cue, fiscalYearEnd: fiscalYearEnd)
            {
                return period
            }
            if sawMajorSection { return nil }
            isAncestorLevel = true
            current = parent
            if parent.tagName() == "body" || parent.tagName() == "html" { break }
        }
        return nil
    }

    private static func isUsablePeriodSectionCue(_ text: String, fiscalYearEnd: String?) -> Bool {
        let compact = asciiDigits(text)
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: "\u{3000}", with: " ")
        if isPeriodCueProse(compact) { return false }
        return isCaptionLikePeriodText(text)
            || parsePeriodCue(text, fiscalYearEnd: fiscalYearEnd) != nil
    }

    /// 祖先から拾う期間テキストは、期間語で始まる短い見出しか（自…至…）だけ。
    /// 「当連結会計年度において…」のような導入文は期間にしない。
    static func isCaptionLikePeriodText(_ text: String) -> Bool {
        let compact = asciiDigits(text)
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty else { return false }
        if isPeriodCueProse(compact) { return false }
        if compact.contains("移行日") { return true }
        if textContainsJapaneseDateRange(compact) { return true }
        if compact.range(of: #"^第[0-9]+期$"#, options: .regularExpression) != nil {
            return true
        }
        if compact.contains("終了した事業年度") || compact.contains("終了した連結会計年度") {
            return true
        }
        return leadingStandalonePeriodKeyword(compact) != nil
    }

    /// 「２．地域ごとの情報」「(2)有形固定資産」「３　主要な顧客」など。
    static func isSubsectionMarker(_ text: String) -> Bool {
        let compact = asciiDigits(text)
            .replacingOccurrences(of: "\u{00a0}", with: "")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty else { return false }
        let ns = compact as NSString
        let range = NSRange(location: 0, length: ns.length)
        return subsectionMarkerPattern.firstMatch(in: compact, options: [], range: range) != nil
    }

    private static func isPeriodCueProse(_ text: String) -> Bool {
        if text.contains("。") { return true }
        if text.contains("において") { return true }
        if text.contains("以下のとおり") || text.contains("次のとおり")
            || text.contains("下記のとおり")
        {
            return true
        }
        return text.contains("であります")
    }

    private static func textContainsJapaneseDateRange(_ text: String) -> Bool {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return japaneseDateRangePattern.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func leadingStandalonePeriodKeyword(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = t.first, "（(「『【".contains(first) {
            t.removeFirst()
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let keywords = (currentPeriodKeywords + priorPeriodKeywords)
            .sorted { $0.count > $1.count }
        for keyword in keywords where t.hasPrefix(keyword) {
            let after = t.dropFirst(keyword.count)
            if !isNonPeriodCompoundContinuation(after) { return keyword }
        }
        return nil
    }

    private static func precedingNodeText(_ node: Node) -> String {
        if let el = node as? Element {
            return bs4Text(el, strip: true)
        }
        if let tn = node as? TextNode {
            return tn.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// `【セグメント情報】` のような別注記の開始。期間語だけの見出しは対象外。
    private static func isMajorNoteSectionHeading(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("【"), trimmed.contains("】") else { return false }
        return parsePeriodCue(trimmed) == nil
    }

    static func detectPeriod(
        table: Element, grid: [[String]], fiscalYearEnd: String?
    ) -> (String, BreakdownPeriodBasis)? {
        if let period = detectPeriodFromPreceding(table, fiscalYearEnd: fiscalYearEnd) {
            return (period, .caption)
        }
        if let period = detectPeriodFromGrid(grid, fiscalYearEnd: fiscalYearEnd) {
            return (period, .header)
        }
        return nil
    }

    /// 表の直前にある期間キャプション原文。Jev の列選択肢用。期間語の有無で判定し、
    /// 「自」接頭辞だけでは期間とみなさない（自社メディア広告は実カテゴリ）。
    static func nearestPeriodCaption(before table: Element) -> String? {
        for text in precedingShortCaptions(before: table).reversed() {
            if isPeriodCueProse(text) { continue }
            if parsePeriodCue(text) != nil || isCaptionLikePeriodText(text) {
                return text
            }
        }
        return nil
    }

    /// 「前事業年度 当事業年度」のように期間語以外が残らないラベルは比較表の見出し。
    private static func isBareComparisonPeriodLabel(_ text: String) -> Bool {
        var remainder = text
        for word in (currentPeriodKeywords + priorPeriodKeywords).sorted(by: { $0.count > $1.count }) {
            remainder = remainder.replacingOccurrences(of: word, with: "")
        }
        let stripped = remainder.filter { !$0.isWhitespace && !$0.isPunctuation && $0 != "・" }
        return stripped.isEmpty
    }

    private static func asciiDigits(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar in
            if (0xFF10...0xFF19).contains(scalar.value) {
                return Character(UnicodeScalar(scalar.value - 0xFF10 + 48)!)
            }
            return Character(scalar)
        })
    }

    /// （自 YYYY年M月D日 至 YYYY年M月D日）を書類の FY 期末と照合する。
    private static func periodFromJapaneseDateRanges(_ text: String, fiscalYearEnd: String?) -> String? {
        guard let fiscalYearEnd, let fyDate = parseDateString(fiscalYearEnd) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = japaneseDateRangePattern.matches(in: text, options: [], range: range)
        guard !matches.isEmpty else { return nil }
        var sawCurrent = false
        var sawPrior = false
        for match in matches {
            guard match.numberOfRanges >= 7,
                  let end = isoDate(
                    year: ns.substring(with: match.range(at: 4)),
                    month: ns.substring(with: match.range(at: 5)),
                    day: ns.substring(with: match.range(at: 6)))
            else { continue }
            if end == fyDate {
                sawCurrent = true
            } else if isPriorFiscalYearEnd(end, currentEnd: fyDate) {
                sawPrior = true
            }
        }
        if sawCurrent && sawPrior { return "比較" }
        if sawCurrent { return "当期" }
        if sawPrior { return "前期" }
        return nil
    }

    /// 「移行日(2023年４月１日)」は当期期首より前なら前期（IFRS 比較開始残高）。
    private static func periodFromIkoubiDate(_ text: String, fiscalYearEnd: String?) -> String? {
        guard text.contains("移行日") else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = ikoubiDatePattern.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 4,
              let date = isoDate(
                year: ns.substring(with: match.range(at: 1)),
                month: ns.substring(with: match.range(at: 2)),
                day: ns.substring(with: match.range(at: 3)))
        else { return "前期" }
        guard let fyEnd = fiscalYearEnd.flatMap(parseDateString) else { return "前期" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let fyStart = cal.date(byAdding: .year, value: -1, to: fyEnd).flatMap({
            cal.date(byAdding: .day, value: 1, to: $0)
        }) else { return "前期" }
        return date >= fyStart ? "当期" : "前期"
    }

    /// 「2024年度」「2025年度」を `calculateFiscalYear(fyEnd)` と照合する。
    private static func periodFromFiscalYearLabels(_ text: String, fiscalYearEnd: String?) -> String? {
        guard let fy = calculateFiscalYear(fyEnd: fiscalYearEnd) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let years = fiscalYearLabelOnlyPattern.matches(in: text, options: [], range: range)
            .compactMap { match -> Int? in
                guard match.numberOfRanges > 1 else { return nil }
                return Int(ns.substring(with: match.range(at: 1)))
            }
        guard !years.isEmpty else { return nil }
        let sawCurrent = years.contains(fy)
        let sawPrior = years.contains(fy - 1)
        if sawCurrent && sawPrior { return "比較" }
        if sawCurrent { return "当期" }
        if sawPrior { return "前期" }
        return nil
    }

    private static func isoDate(year: String, month: String, day: String) -> Date? {
        let mm = month.count == 1 ? "0\(month)" : month
        let dd = day.count == 1 ? "0\(day)" : day
        return parseDateString("\(year)-\(mm)-\(dd)")
    }

    /// 前期末: 当期期末の約1年前（うるう年は 2/28↔2/29 を許容）。
    private static func isPriorFiscalYearEnd(_ candidate: Date, currentEnd: Date) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let shifted = cal.date(byAdding: .year, value: -1, to: currentEnd) else { return false }
        if candidate == shifted { return true }
        let c = cal.dateComponents([.year, .month, .day], from: candidate)
        let s = cal.dateComponents([.year, .month, .day], from: shifted)
        return c.year == s.year && c.month == s.month
            && abs((c.day ?? 0) - (s.day ?? 0)) <= 1
    }

    /// 提出 XBRL の連結 `CurrentYearDuration` 期末。キャプション日付照合用。
    static func currentFiscalYearEnd(fromXbrlDir xbrlDir: URL) -> String? {
        for file in XBRLUtils.findXbrlFiles(in: xbrlDir) {
            guard let xml = try? String(contentsOf: file, encoding: .utf8) else { continue }
            if let end = currentFiscalYearEnd(in: xml) { return end }
        }
        return nil
    }

    static func currentFiscalYearEnd(in xml: String) -> String? {
        let ns = xml as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = currentYearEndDatePattern.firstMatch(in: xml, options: [], range: range),
              match.numberOfRanges > 1
        else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// 表の直前にある「（単位：千円）」等を拾う。
    /// 親を遡った先行兄弟も含める（実データ: 7114 S100YJIB / 7416 S100YLJD は
    /// `<p>（単位：千円）</p><div><table>…` で、表の直接の親 div には単位が無い）。
    /// 直前の `<table>`（または table を含む要素）より前のノードは見ない。
    /// その窓の中の単位は対象表自身として扱い、兄弟表からの借りとはしない。
    private static func detectUnitFromPreceding(_ table: Element) -> String? {
        var current: Element? = table
        while let node = current {
            guard let parent = node.parent() else { break }
            var tokenAfterPreviousTable: String?
            var sawPrecedingTable = false
            for child in parent.getChildNodes() {
                guard child.siblingIndex < node.siblingIndex else { break }
                if let el = child as? Element, elementIsOrContainsTable(el) {
                    sawPrecedingTable = true
                    tokenAfterPreviousTable = nil
                    continue
                }
                let text: String
                if let el = child as? Element {
                    text = bs4Text(el, strip: true)
                } else if let tn = child as? TextNode {
                    text = tn.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    continue
                }
                if text.isEmpty || text.unicodeScalars.count > Xbrl.noteShortCaptionMaxLength {
                    continue
                }
                if let token = parseUnitCaption(text) {
                    tokenAfterPreviousTable = token
                }
            }
            if let tokenAfterPreviousTable {
                return tokenAfterPreviousTable
            }
            if sawPrecedingTable { return nil }
            current = parent
            if parent.tagName() == "body" || parent.tagName() == "html" { break }
        }
        return nil
    }

    private static func elementIsOrContainsTable(_ el: Element) -> Bool {
        if el.tagName() == "table" { return true }
        return (try? el.select("table").first()) != nil
    }

    /// グリッド自身 → 単位スタブの引き継ぎ → 直前表より後の preceding。由来を残す。
    /// 発行済株式注記の表単位（キャプションが表外のとき）からも使う。
    static func resolvedUnitCaption(
        grid: [[String]], pending: String?, table: Element?
    ) -> (String?, BreakdownUnitCaptionOrigin?) {
        if let own = unitCaption(from: grid) {
            return (own, .table)
        }
        if let pending, !pending.isEmpty {
            return (pending, .table)
        }
        if let table, let preceding = detectUnitFromPreceding(table) {
            return (preceding, .preceding)
        }
        return (nil, nil)
    }

    /// 見出し行に埋め込まれた西暦年度ラベル（例:「2024年度」「2025年度」）を除去した正規化文字列。
    /// 年度が変わるたびに個別のタグ・表現を追加する Whac-A-Mole を避けるための一般化ルール。
    private static let fiscalYearLabelPattern = "[0-9０-９]{4}年度?"

    private static func stripFiscalYearLabel(_ text: String) -> String {
        text.replacingOccurrences(of: fiscalYearLabelPattern, with: "", options: .regularExpression)
    }

    /// 2つの見出し行が「同一開示（前期・当期を並べた表）の続き」とみなせるか。
    /// 完全一致に加え、西暦年度ラベルのみが異なる場合も同一とみなす（学び参照、実データ検証:
    /// 小松製作所の US-GAAP セグメント注記）。どちらも空/nil の場合は判定材料が無いため false。
    private static func headerRowsMatch(_ a: [String]?, _ b: [String]?) -> Bool {
        guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return a.map(stripFiscalYearLabel) == b.map(stripFiscalYearLabel)
    }

    /// grid の1行目（見出し/期間行）を除く各行から、行ラベル（先頭セルが非数値かつ同じ行に
    /// 数値セルが1つ以上ある場合の先頭セル文字列）の集合を作る。カテゴリ名だけが並ぶ見出し行
    /// （例:「建設機械・車両｜リテールファイナンス」のような列見出し行）は、その行に数値セルが
    /// 無いため行ラベルとみなさない。
    ///
    /// 地域名（日本・米州・欧州等）は行ラベルの候補から除外する。地域名は同一注記内で
    /// 「売上高の地域別内訳」「有形固定資産の地域別内訳」のように**別々の指標の開示**で
    /// 使い回されるため、一致しても「同じ開示の続き」の根拠にならない（実データ検証:
    /// 富士フイルム S100W3XJ。売上高地域別表と有形固定資産地域別表が同一の地域名
    /// 「日本・米州・欧州・アジア及びその他」を行ラベルに持ち、Jaccard 1.0 で誤ってチェーン
    /// されていた。golden parity 回帰、CI 発覚 2026-07-25）。
    private static func rowLabelSet(_ grid: [[String]]) -> Set<String> {
        var labels: Set<String> = []
        for row in grid.dropFirst() {
            guard let first = row.first, !first.isEmpty, XBRLUtils.parseHtmlNumber(first) == nil else { continue }
            guard !Xbrl.segmentGeographyLabelKeywordsJa.contains(where: first.contains) else { continue }
            let hasNumericSibling = row.dropFirst().contains { XBRLUtils.parseHtmlNumber($0) != nil }
            if hasNumericSibling { labels.insert(first) }
        }
        return labels
    }

    /// 2つの表が「同じ財務項目行を異なる列構成（事業別／地域別など）または期間で開示した続き」
    /// とみなせるか。列見出しの完全一致を要求する `headerRowsMatch` では、同一注記内で
    /// 事業別 view → 地域別 view のように列構成が変わる開示（オリックス型 US-GAAP 巨大注記、
    /// issue #103）を取りこぼす。行ラベル集合の Jaccard 類似度が閾値以上なら「同じ開示の続き」
    /// とみなす（`headerRowsMatch` の代替条件。実データ検証: S100YG5L、事業別/地域別いずれも
    /// 22項目中22項目一致=Jaccard 1.0、資産注記との境界では一致0件=Jaccard 0.0）。
    /// カテゴリ名だけが並ぶ見出し行（行ラベルを持たない表）はどちらも空集合になるため、
    /// 空集合同士は非該当として扱う（誤って一致とみなさない）。
    private static func rowLabelSetsOverlapEnough(_ a: [[String]], _ b: [[String]]) -> Bool {
        let labelsA = rowLabelSet(a)
        let labelsB = rowLabelSet(b)
        guard !labelsA.isEmpty, !labelsB.isEmpty else { return false }
        let intersection = labelsA.intersection(labelsB)
        guard intersection.count >= Xbrl.noteRowLabelMinOverlapCount else { return false }
        let union = labelsA.union(labelsB)
        return Double(intersection.count) / Double(union.count) >= Xbrl.noteRowLabelJaccardThreshold
    }

    /// 改ページで割れた同一表の行ラベル。製品名が第2列に来る表（武田: 空セル｜ENTYVIO｜金額）
    /// では `rowLabelSet` が空になるため、先頭の非空・非数値セルを使う。
    /// チェーン判定（小松・オリックス・富士フイルム）の Jaccard は `rowLabelSet` のまま変えない。
    private static func continuationRowLabelSet(_ grid: [[String]]) -> Set<String> {
        var labels: Set<String> = []
        for row in grid.dropFirst() {
            guard let label = row.first(where: { !$0.isEmpty && XBRLUtils.parseHtmlNumber($0) == nil }) else {
                continue
            }
            guard !Xbrl.segmentGeographyLabelKeywordsJa.contains(where: label.contains) else { continue }
            let hasNumeric = row.contains { XBRLUtils.parseHtmlNumber($0) != nil }
            if hasNumeric { labels.insert(label) }
        }
        return labels
    }

    /// 列見出しとして使う期間行（「前年度／当年度」「前連結会計年度」等）。単位行だけの
    /// 1行目一致では別開示まで結合してしまうため、期間行があればそちらを優先する。
    private static func periodHeaderRow(_ grid: [[String]]) -> [String]? {
        let markers = [
            "前年度", "当年度", "前連結会計年度", "当連結会計年度",
            "前事業年度", "当事業年度", "前期", "当期",
        ]
        return grid.prefix(4).first { row in
            let joined = row.joined()
            return markers.contains(where: joined.contains)
        }
    }

    /// 隣接する2表が縦または横の続きなら結合後の grid を返す。
    /// 縦（武田: 同じ列・行が続く）を先に試し、該当しなければ横（三菱商事: 同じ行・列が続く）。
    private static func mergedContinuationGrid(
        leading: [[String]],
        trailing: [[String]],
        leadingPeriod: String?,
        trailingPeriod: String?
    ) -> [[String]]? {
        if isVerticalTableContinuation(
            leading: leading, trailing: trailing,
            leadingPeriod: leadingPeriod, trailingPeriod: trailingPeriod)
        {
            return mergeContinuationGrids(leading, trailing)
        }
        if isHorizontalTableContinuation(leading: leading, trailing: trailing) {
            return mergeHorizontalGrids(leading, trailing)
        }
        return nil
    }

    /// 同一表が紙面の改ページで `<table>` 分割された続きか。
    /// 列構成が一致し、行ラベルがほぼ互いに素で、期間が同じ（または両方未判定）ときだけ true。
    /// 小松（年度ラベル違いの前期/当期）・オリックス（列は違うが行ラベル高一致）・
    /// キヤノン（見出し一致だが前期→当期、または地域名のみ）は false。
    private static func isVerticalTableContinuation(
        leading: [[String]],
        trailing: [[String]],
        leadingPeriod: String?,
        trailingPeriod: String?
    ) -> Bool {
        guard leading.count >= 2, trailing.count >= 2 else { return false }
        guard leading[0].count == trailing[0].count, leading[0].count >= 2 else { return false }
        // 単位行（「（単位：百万円）」）だけの一致では別開示まで結合する。期間列（前年度/当年度）
        // が両方の表に同じ文言で載っていることだけを列構成の根拠にする。
        guard let pa = periodHeaderRow(leading), let pb = periodHeaderRow(trailing), pa == pb else {
            return false
        }
        switch (leadingPeriod, trailingPeriod) {
        case ("前期", "当期"), ("当期", "前期"):
            return false
        default:
            break
        }
        let labelsA = continuationRowLabelSet(leading)
        let labelsB = continuationRowLabelSet(trailing)
        guard !labelsA.isEmpty, !labelsB.isEmpty else { return false }
        let union = labelsA.union(labelsB)
        guard !union.isEmpty else { return false }
        let jaccard = Double(labelsA.intersection(labelsB).count) / Double(union.count)
        return jaccard < Xbrl.noteVerticalContinuationJaccardMax
    }

    /// 続き表の単位行・期間見出しを落として行方向に結合する。
    private static func mergeContinuationGrids(_ leading: [[String]], _ trailing: [[String]]) -> [[String]] {
        var skip = 0
        while skip < trailing.count, skip < leading.count, leading[skip] == trailing[skip] {
            skip += 1
        }
        if skip == 0 {
            while skip < trailing.count, isRepeatedContinuationHeaderRow(trailing[skip]) {
                skip += 1
            }
        }
        return leading + Array(trailing.dropFirst(skip))
    }

    private static func isRepeatedContinuationHeaderRow(_ row: [String]) -> Bool {
        let joined = row.joined()
        if joined.contains("単位") { return true }
        let periodMarkers = [
            "前年度", "当年度", "前連結会計年度", "当連結会計年度",
            "前事業年度", "当事業年度",
        ]
        if periodMarkers.contains(where: joined.contains) { return true }
        return row.allSatisfy(\.isEmpty)
    }

    /// 同一表が改ページで列方向に割れた続きか（三菱商事の事業グループ別収益）。
    /// 行ラベル（先頭列）が一致し、列見出しは互いに素、右表だけが合計/連結金額列を持ち、
    /// 左の数値合計＋右の事業列が右の合計列に一致するときだけ true。
    /// オリックス（事業 view と地域 view、合計列が無いか数値が一致しない）や
    /// 小松（列見出しが同じ前期/当期）は false。期間ラベルは使わない（HTML に期間が無く
    /// applyPeriodOrdering が左右を前期/当期と誤ることがあるため）。
    private static func isHorizontalTableContinuation(leading: [[String]], trailing: [[String]]) -> Bool {
        guard leading.count >= 2, trailing.count >= 2, leading.count == trailing.count else {
            return false
        }
        guard leading[0].count >= 2, trailing[0].count >= 3 else { return false }
        for (leftRow, rightRow) in zip(leading, trailing) {
            let leftStub = leftRow.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rightStub = rightRow.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard leftStub == rightStub else { return false }
        }
        let leftHeaders = horizontalHeaderLabels(leading[0])
        let rightHeaders = horizontalHeaderLabels(trailing[0])
        guard !leftHeaders.isEmpty, !rightHeaders.isEmpty else { return false }
        guard leftHeaders.isDisjoint(with: rightHeaders) else { return false }
        let leftTotals = leftHeaders.filter(isHorizontalTotalColumnHeader)
        let rightTotals = rightHeaders.filter(isHorizontalTotalColumnHeader)
        let rightSegments = rightHeaders.subtracting(rightTotals)
        guard leftTotals.isEmpty, !rightTotals.isEmpty, !rightSegments.isEmpty else { return false }
        return horizontalNumericRowsAlign(leading: leading, trailing: trailing)
    }

    /// 右表の合計列を落として、左表の各行に右表の列を足す。
    private static func mergeHorizontalGrids(_ leading: [[String]], _ trailing: [[String]]) -> [[String]] {
        zip(leading, trailing).map { left, right in
            left + Array(right.dropFirst())
        }
    }

    private static func horizontalHeaderLabels(_ headerRow: [String]) -> Set<String> {
        Set(
            headerRow.dropFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    private static func isHorizontalTotalColumnHeader(_ text: String) -> Bool {
        Xbrl.noteHorizontalTotalColumnHeaders.contains(
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// データ行について、左の数値合計＋右の非合計列 ≈ 右のいずれかの合計列、が
    /// 1行以上成立し、合計列の値が読める行ではすべて成立すること。
    private static func horizontalNumericRowsAlign(leading: [[String]], trailing: [[String]]) -> Bool {
        let rightHeaders = trailing[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var matched = 0
        for rowIndex in 1..<leading.count {
            let leftRow = leading[rowIndex]
            let rightRow = trailing[rowIndex]
            let leftSum = leftRow.dropFirst().compactMap(XBRLUtils.parseHtmlNumber).reduce(0, +)
            var segmentSum = 0.0
            var totalValues: [Double] = []
            for col in 1..<rightHeaders.count {
                let header = col < rightHeaders.count ? rightHeaders[col] : ""
                let raw = col < rightRow.count ? rightRow[col] : ""
                guard let value = XBRLUtils.parseHtmlNumber(raw) else { continue }
                if isHorizontalTotalColumnHeader(header) {
                    totalValues.append(value)
                } else {
                    segmentSum += value
                }
            }
            guard !totalValues.isEmpty else { continue }
            let combined = leftSum + segmentSum
            let rowMatches = totalValues.contains { total in
                horizontalAmountsMatch(combined, total)
            }
            if !rowMatches { return false }
            matched += 1
        }
        return matched >= 1
    }

    private static func horizontalAmountsMatch(_ lhs: Double, _ rhs: Double) -> Bool {
        let scale = max(1.0, abs(rhs), abs(lhs))
        return abs(lhs - rhs) <= max(1.0, scale * Xbrl.noteHorizontalContinuationRelativeTolerance)
    }

    /// 未ラベルの数値表に期間を付ける。優先は呼び出し側で済ませた contextRef / キャプション /
    /// ヘッダーのあと: 同一レイアウトの隣接2表 → 先が前期・後が当期。残り（単独表を含む）は
    /// 当期。交互の「偶数=前期」は単独の当期表を落とすので使わない。
    static func applyPeriodOrdering(_ tables: inout [BreakdownTable]) {
        applyIdenticalPairPeriodLabels(&tables)
        for idx in tables.indices where tables[idx].period == nil {
            guard markdownHasNumericValue(tables[idx].markdown) else { continue }
            tables[idx].period = "当期"
            tables[idx].periodBasis = .fallback
        }
    }

    /// 隣接する数値表がヘッダー＋行ラベル（数値無視）で同じなら、先=前期・後=当期。
    /// 片方にだけ手がかりがあるときは、矛盾しないときだけ空いている側を埋める
    /// （先が前期キャプション・後が未ラベルなら後を当期。先が当期なら先を前期にしない）。
    static func applyIdenticalPairPeriodLabels(_ tables: inout [BreakdownTable]) {
        var i = 0
        while i + 1 < tables.count {
            let a = tables[i]
            let b = tables[i + 1]
            if markdownHasNumericValue(a.markdown),
               markdownHasNumericValue(b.markdown),
               tablesHaveIdenticalLayout(a, b)
            {
                switch (a.period, b.period) {
                case (nil, nil):
                    tables[i].period = "前期"
                    tables[i].periodBasis = .pair
                    tables[i + 1].period = "当期"
                    tables[i + 1].periodBasis = .pair
                    i += 2
                    continue
                case ("前期", nil):
                    tables[i + 1].period = "当期"
                    tables[i + 1].periodBasis = .pair
                    i += 2
                    continue
                case (nil, "当期"):
                    tables[i].period = "前期"
                    tables[i].periodBasis = .pair
                    i += 2
                    continue
                case ("当期", "当期"):
                    // 同一ブロックの比較2表がどちらも CurrentYearDuration / 当期キャプション
                    // のとき（1963）。レイアウトが同じなら先が前期。売上と固定資産は組まない。
                    if markdownLooksLikeAssetTable(a.markdown) != markdownLooksLikeAssetTable(b.markdown)
                        || !markdownMagnitudesComparable(a.markdown, b.markdown)
                    {
                        break
                    }
                    tables[i].period = "前期"
                    tables[i].periodBasis = .pair
                    tables[i + 1].periodBasis = .pair
                    i += 2
                    continue
                default:
                    break
                }
            }
            i += 1
        }
    }

    /// ヘッダーと行ラベルが同じ（数値・ハイフン・西暦年度ラベルは無視）。
    static func tablesHaveIdenticalLayout(_ a: BreakdownTable, _ b: BreakdownTable) -> Bool {
        let ga = markdownToGrid(a.markdown)
        let gb = markdownToGrid(b.markdown)
        guard ga.count == gb.count, !ga.isEmpty else { return false }
        for (ra, rb) in zip(ga, gb) {
            guard ra.count == rb.count else { return false }
            for (ca, cb) in zip(ra, rb) {
                if isIgnorablePeriodLayoutAmount(ca) && isIgnorablePeriodLayoutAmount(cb) {
                    continue
                }
                if stripFiscalYearLabel(ca) != stripFiscalYearLabel(cb) { return false }
            }
        }
        return true
    }

    /// 前期・当期の比較表なら最大金額は概ね同じ桁（0.5〜2倍）。売上高表の直後に見出しの無い
    /// 有形固定資産表（S100VYA0 3.2倍 / S100W0S7 11.9倍）が同じ地域列で並ぶと、レイアウト一致だけでは
    /// 先の当期売上を前期にしてしまう。
    private static func markdownMagnitudesComparable(_ a: String, _ b: String) -> Bool {
        func maxAmount(_ markdown: String) -> Double? {
            markdown.split(separator: "\n").flatMap { $0.split(separator: "|") }
                .compactMap { XBRLUtils.parseHtmlNumber(String($0).trimmingCharacters(in: .whitespaces)) }
                .map { abs($0) }.max()
        }
        guard let x = maxAmount(a), let y = maxAmount(b), x > 0, y > 0 else { return false }
        return (0.5...2.0).contains(x / y)
    }

    /// 売上高表と有形固定資産表が同じ地域見出しでも、当期×当期の対にしない。
    private static func markdownLooksLikeAssetTable(_ markdown: String) -> Bool {
        markdown.contains("固定資産") || markdown.contains("非流動資産")
            || markdown.contains("長期性資産")
    }

    private static func isIgnorablePeriodLayoutAmount(_ cell: String) -> Bool {
        let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if XBRLUtils.parseHtmlNumber(trimmed) != nil { return true }
        return decorativeStubCells.contains(trimmed)
    }

    // MARK: - TextBlock → テーブル抽出

    private static func findNextTable(after element: Element) -> Element? {
        var sibling = try? element.nextElementSibling()
        while let s = sibling {
            if s.tagName() == "table" { return s }
            if let found = (try? s.select("table"))?.first() { return found }
            sibling = try? s.nextElementSibling()
        }
        return nil
    }

    /// 文書順で次の表。table 自身 → 親 → 祖父母の兄弟の順に探す（表が div に包まれている提出）。
    private static func nextTableInDocument(after table: Element) -> Element? {
        var current: Element? = table
        var depth = 0
        while let element = current, depth < 3 {
            if let found = findNextTable(after: element) { return found }
            current = element.parent()
            depth += 1
        }
        return nil
    }

    /// table の直後に、短いラベル（例:「第125期」）だけを挟んで次の表が続いていないかを調べる。
    /// 「第n期及び第n+1期における...は以下のとおりであります」のように前期・当期を1つの見出しで
    /// まとめて紹介し、表ごとに個別の <div> でラップされているケースで必要（実データ: キヤノン
    /// 地域別注記）。table 自身の nextElementSibling だけでは辿れない（table が div の唯一の
    /// 子だと兄弟が無い）ため、table 自身の兄弟 → 1段親（ラッパー div 等）の兄弟の順に探す。
    /// 挟まる要素のテキストが長ければ無関係な話題への移行とみなし nil を返す。
    private static func findImmediatelyChainedTable(after table: Element) -> Element? {
        let startPoints: [Element] = [table, table.parent()].compactMap { $0 }
        for start in startPoints {
            var sibling = try? start.nextElementSibling()
            var hops = 0
            while let s = sibling, hops < Xbrl.noteTableChainMaxGapElements {
                hops += 1
                if s.tagName() == "table" { return s }
                if let found = (try? s.select("table"))?.first() { return found }
                let text = bs4Text(s, strip: true)
                // この起点（table 自身 or 1段親）での探索を打ち切るだけで、次の起点は引き続き試す
                // （1段目で長文に当たっても、2段目（親の兄弟）側は無関係とは限らないため）。
                if text.unicodeScalars.count > Xbrl.noteShortCaptionMaxLength { break }
                sibling = try? s.nextElementSibling()
            }
        }
        return nil
    }

    /// HTML内の全 <table> を Markdown 化して返す。
    /// `includeFootnotes`: 表の外にある「(注1) …」形式の脚注段落も同じ見出しの末尾候補に残す。
    /// 収益認識/IFRS 売上収益向け（ブリヂストン: タイヤ(注1)＝ソリューション、その他(注2)＝化工品・多角化。
    /// 表セルには注番号しか無く細目本文は段落側。実データ検証 2026-07-24）。
    /// セグメント情報の golden parity を壊さないよう、既定は false。
    /// `skipGeographyAssetMetricTables`: 直前キャプションが非流動資産・有形固定資産の表を除外
    /// （日本精工型: 地域別の情報①売上省略・②非流動資産のみ表あり）。
    /// `dropOfWhichRegionColumns`: geography 軸だけ、地域の内数子列（うち中国 / うち豪州）を落とす。
    /// 事業別経路では呼ばない（うち輸出高を消さない）。
    /// `defaultPeriod`: TextBlock の contextRef 由来の期間。HTML 側で判定できないときのフォールバック
    /// （dedicated 地域売上・製品サービスの Prior/Current 分離 TextBlock 用。mixed 見出し経路では渡さない）。
    /// `defaultPeriodCoversAllTables`: 同じタグが Prior / Current の別ブロックに分かれて提出されたとき。
    /// ブロック内の未ラベル表をすべて `defaultPeriod` にする（7162 S100W62Z: 事業ごとの地域表が
    /// 1ブロックに3枚。隣接対の「先=前期」で当期の表が前期になっていた）。
    /// `fiscalYearEnd`: キャプションの（自…至…）/「YYYY年度」を当期期末と照合する。
    static func allTablesFromHtml(
        _ html: String, defaultHeading: String, includeFootnotes: Bool = false,
        skipGeographyAssetMetricTables: Bool = false,
        defaultPeriod: String? = nil,
        defaultPeriodCoversAllTables: Bool = false,
        dropOfWhichRegionColumns: Bool = false,
        fiscalYearEnd: String? = nil
    ) -> [BreakdownTable] {
        guard let soup = try? SwiftSoup.parse(html),
              let tableEls = try? soup.select("table") else { return [] }
        var tables: [BreakdownTable] = []
        var pendingElement: Element?
        var pendingGrid: [[String]]?
        var pendingPeriod: String?
        var pendingPeriodBasis: BreakdownPeriodBasis?
        // 単位専用表は候補にしないが、キャプションは同じ HTML 内の後続データ表へ残す。
        var pendingUnitCaption: String?

        func flushPending() {
            guard let raw = pendingGrid else { return }
            let grid = dropOfWhichRegionColumns ? dropOfWhichHeaderColumns(raw) : raw
            if !isUnitCaptionOrDecorativeStub(grid) {
                let (caption, origin) = resolvedUnitCaption(
                    grid: grid, pending: pendingUnitCaption, table: pendingElement)
                tables.append(BreakdownTable(
                    heading: defaultHeading,
                    markdown: gridToMarkdown(grid),
                    period: pendingPeriod,
                    unitCaption: caption,
                    unitCaptionOrigin: origin,
                    periodBasis: pendingPeriodBasis,
                    precedingCaption: pendingElement.flatMap(nearestPeriodCaption(before:))
                ))
            }
            pendingElement = nil
            pendingGrid = nil
            pendingPeriod = nil
            pendingPeriodBasis = nil
        }

        for table in tableEls {
            let grid = expandTable(table)
            // 単位キャプション／空の装飾表だけ候補にしない（period 交互ラベルをずらす）。
            // 定性の対応表は残す。資産表スキップより先に単位を拾い、後続の売上表へ渡す。
            if isUnitCaptionOrDecorativeStub(grid) {
                // 先に未 flush の数値表を確定させる。後続スタブの単位で前表を上書きしない。
                flushPending()
                if let caption = unitCaption(from: grid) {
                    pendingUnitCaption = caption
                }
                continue
            }
            if skipGeographyAssetMetricTables,
                let metricCaption = nearestGeographyMetricCaption(before: table),
                isGeographyAssetMetricCaption(metricCaption)
            {
                continue
            }
            let md = gridToMarkdown(grid)
            if md.isEmpty { continue }
            // 地域売上向け: 有形固定資産合計行など資産専用表を markdown でも落とす
            // （富士フイルム型。セグメント専用経路の golden を変えないよう geography 時のみ）。
            let mdExclusionKeywords = skipGeographyAssetMetricTables
                ? Xbrl.noteTableExclusionKeywords + Xbrl.geographyAssetTableMarkdownExclusionKeywords
                : Xbrl.noteTableExclusionKeywords
            if mdExclusionKeywords.contains(where: md.contains) {
                continue
            }
            let detected = detectPeriod(table: table, grid: grid, fiscalYearEnd: fiscalYearEnd)
            let period = detected?.0
            let periodBasis = detected?.1
            if let prevEl = pendingElement, let prevGrid = pendingGrid,
               let chained = findImmediatelyChainedTable(after: prevEl),
               ObjectIdentifier(chained) == ObjectIdentifier(table),
               let merged = mergedContinuationGrid(
                leading: prevGrid, trailing: grid,
                leadingPeriod: pendingPeriod, trailingPeriod: period)
            {
                pendingGrid = merged
                pendingElement = table
                continue
            }
            flushPending()
            pendingElement = table
            pendingGrid = grid
            pendingPeriod = period
            pendingPeriodBasis = periodBasis
        }
        flushPending()
        // contextRef フォールバックは「このブロック内の未ラベル表がちょうど1つ」のときだけ。
        // Prior/Current に分かれた専用地域売上 TextBlock（表1枚ずつ）を救いつつ、
        // 単一 CurrentYearDuration 配下に前期・当期表が同居する会社（味の素・クボタ）では
        // 両方を当期で上書きせず identical-pair / fallback に委ねる。
        // 同じタグが Prior / Current の別ブロックに分かれているときは、ブロック内の表を全部その期間にする。
        if let defaultPeriod {
            let nilIndices = tables.indices.filter {
                tables[$0].period == nil && markdownHasNumericValue(tables[$0].markdown)
            }
            if nilIndices.count == 1 || defaultPeriodCoversAllTables {
                for index in nilIndices {
                    tables[index].period = defaultPeriod
                    tables[index].periodBasis = .contextRef
                }
            }
        }
        // 全表に contextRef を付けたブロックは、当期×当期の隣接対（1963 型）で先を前期に戻さない。
        if defaultPeriod == nil || !defaultPeriodCoversAllTables {
            applyPeriodOrdering(&tables)
        }
        if includeFootnotes, let footnotes = footnoteMarkdown(from: soup) {
            tables.append(BreakdownTable(heading: defaultHeading, markdown: footnotes, period: nil))
        }
        return tables
    }

    /// 表の直前（親を遡った兄弟要素含む）の短いキャプション候補（文書順: 遠い→直近）。
    /// 「所在地別の非流動資産…」のあと `(単位：百万円)` だけの表が挟まると、
    /// 末尾キャプションだけ見ると資産判定を外す（実データ: S100XR0M）。
    /// table 要素および table を含む要素の全文は候補にしない。
    private static func precedingShortCaptions(before table: Element) -> [String] {
        var current: Element? = table
        var captions: [String] = []
        while let node = current {
            guard let parent = node.parent() else { break }
            var levelCaptions: [String] = []
            for child in parent.getChildNodes() {
                guard child.siblingIndex < node.siblingIndex else { break }
                if let el = child as? Element {
                    if el.tagName() == "table" { continue }
                    if (try? el.select("table").first()) != nil { continue }
                }
                let text: String
                if let el = child as? Element {
                    text = bs4Text(el, strip: true)
                } else if let tn = child as? TextNode {
                    text = tn.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    continue
                }
                if text.isEmpty || text.unicodeScalars.count > Xbrl.noteShortCaptionMaxLength { continue }
                levelCaptions.append(text)
            }
            captions = levelCaptions + captions
            current = parent
            // body / html まで上がると無関係な見出しが混ざるので数段で止める
            if parent.tagName() == "body" || parent.tagName() == "html" { break }
        }
        return captions
    }

    /// 単位表記などを飛ばし、直近の「指標セクション」キャプションを返す。
    /// 資産表のあとに売上表が続く開示では、全先行キャプションに非流動資産が残るため
    /// 単純な any-match だと売上表まで落とす（S100W4MT）。
    /// `precedingShortCaptions` は文書順（末尾＝直近）なので末尾から探索する。
    static func nearestGeographyMetricCaption(before table: Element) -> String? {
        // 前の表の脚注「（注4）米国及び中国における非流動資産…記載を省略しております」は、表の指標を示す
        // キャプションではない。拾うと後続の売上表（当期）が資産表として丸ごと落ちる（アンリツ S100YH5E）。
        // 前の表の後ろに付く説明文・注記（「地域別非流動資産は、資産の所在地によっており…含んでおりません。」2120、
        // 「３　スイスにおける非流動資産は…です。」4536）も、次の表の指標を示すキャプションではない。
        // 句点つきの文で、表の導入文（「以下のとおり」等）でないものは落とす。拾うと当期の売上表が資産表として落ちる。
        let captions = precedingShortCaptions(before: table).filter {
            !isNumberedFootnoteLine($0) && !isTrailingNoteSentence($0)
        }
        for text in captions.reversed() {
            if isGeographyAssetMetricCaption(text) { return text }
            if text.contains("売上") || text.contains("収益") || text.contains("外部顧客") {
                return text
            }
        }
        return captions.last
    }

    /// 表のキャプションではなく、前の表を説明する文（句点で終わる文で、次の表への導入文ではない）。
    static func isTrailingNoteSentence(_ text: String) -> Bool {
        text.contains("。") && !isTableIntroCaption(text)
    }

    /// 「（注4）…」「(注１)…」のように注番号つきで始まる脚注行。
    static func isNumberedFootnoteLine(_ text: String) -> Bool {
        if text.range(of: #"^[（(]注[0-9０-９]*[）)]"#, options: .regularExpression) != nil { return true }
        // 「４．減価償却費、有形固定資産及び無形固定資産の増加額には、…」（イトーキ S100XRIU）のように、
        // 番号だけで始まる長い脚注文。「２．有形固定資産」のような短い見出しは脚注にしない。
        return text.range(of: #"^[0-9０-９]+[．.]"#, options: .regularExpression) != nil
            && text.count >= 24 && text.contains("には")
    }

    static func isGeographyAssetMetricCaption(_ text: String) -> Bool {
        let isAsset = Xbrl.geographyAssetMetricCaptionKeywords.contains(where: text.contains)
        guard isAsset else { return false }
        // 「売上高と非流動資産」のような併記は売上側として残す
        if text.contains("売上") || text.contains("収益") { return false }
        return true
    }

    /// 注記本文（表の外の `(注１) …` / `（注2）…` 段落）を箇条書き Markdown にする。
    /// 行ラベル側の「タイヤ(注１)」や、オークマ型の会計脚注「(注)１．連結会社間の…」は対象外。
    /// 製品・事業の細目説明（「…には、…事業が含まれております」）だけを拾う。
    static func footnoteMarkdown(from soup: Element) -> String? {
        guard let paragraphs = try? soup.select("p") else { return nil }
        var lines: [String] = []
        var seen = Set<String>()
        for p in paragraphs {
            let text = bs4Text(p, strip: true)
            guard text.unicodeScalars.count <= 400 else { continue }
            // `(注１)` / `（注2）` のように注番号が括弧内にある行だけ（`(注)１．` は除外）
            let startsWithNumberedNote =
                text.hasPrefix("(注1)") || text.hasPrefix("(注2)") || text.hasPrefix("(注3)")
                || text.hasPrefix("（注1）") || text.hasPrefix("（注2）") || text.hasPrefix("（注3）")
                || text.hasPrefix("(注１)") || text.hasPrefix("(注２)") || text.hasPrefix("(注３)")
                || text.hasPrefix("（注１）") || text.hasPrefix("（注２）") || text.hasPrefix("（注３）")
            guard startsWithNumberedNote else { continue }
            // 細目の定義文だけ（会計上の一般注記を避ける）
            guard text.contains("には") || text.contains("含まれ") else { continue }
            if seen.insert(text).inserted {
                lines.append("- \(text)")
            }
        }
        guard !lines.isEmpty else { return nil }
        return (["脚注:"] + lines).joined(separator: "\n")
    }

    /// 見出しキーワードに続く <table> を Markdown 化して返す。
    ///
    /// headingExclusionKeywords: 見出し候補の文字列がこれらを含む場合はスキップする
    /// （例: 事業別セグメント用の検索で「地域別セグメント情報」という地域注記の見出しを誤って拾わないようにする）。
    /// headingLikeOnly: true のとき、句点を含む散文と「…」引用内のキーワード一致を見出し候補から外す
    /// （business の mixed 経路専用。geography の散文見出し回帰を壊さないため既定は false）。
    /// 「〜は以下のとおりです。」等の表導入文は句点があっても残す。
    static func keywordTablesFromHtml(
        _ html: String,
        keywords: [String],
        headingExclusionKeywords: [String] = [],
        headingLikeOnly: Bool = false,
        dropOfWhichRegionColumns: Bool = false,
        skipNearestAssetCaptionTables: Bool = false,
        fiscalYearEnd: String? = nil
    ) -> [BreakdownTable] {
        guard let soup = try? SwiftSoup.parse(html) else { return [] }
        guard let elems = try? soup.select("*") else { return [] }
        var headings: [(elem: Element, text: String, matchText: String)] = []
        for elem in elems {
            let text = bs4Text(elem, strip: false)
            guard text.unicodeScalars.count <= 300 else { continue }
            // 句点付き散文は原則見出しではないが、「〜は以下のとおりです。」等の表導入文は残す
            // （オリックス S100YG5L: 注記番号見出しの直後は定義表で、本表は導入文の直後）。
            if headingLikeOnly, text.contains("。"), !isTableIntroCaption(text) { continue }
            // 「…」内は他注記・基準書名の引用なので除いてから判定（【…】は見出し自体に使う）
            let matchText = headingLikeOnly ? stripQuotedSpans(text) : text
            headings.append((elem, text, matchText))
        }
        var tables: [BreakdownTable] = []
        var seen = Set<ObjectIdentifier>()
        for keyword in keywords {
            for heading in headings {
                guard heading.matchText.contains(keyword) else { continue }
                if headingExclusionKeywords.contains(where: heading.text.contains) { continue }
                // 直後の表が除外対象（ノイズ）だった場合、同じ見出しの下にある次の表を
                // 一定回数まで探す（見出し直後にノイズ表→本表と並ぶ構成を取りこぼさないため）。
                var candidate = findNextTable(after: heading.elem)
                var attempts = 0
                var pendingUnitCaption = parseUnitCaption(heading.text)
                while let table = candidate, attempts < Xbrl.noteTableLookaheadLimit {
                    attempts += 1
                    guard !seen.contains(ObjectIdentifier(table)) else {
                        candidate = findNextTable(after: table)
                        continue
                    }
                    seen.insert(ObjectIdentifier(table))
                    // 見出し（「(4) 地域別情報」）と表の間に資産の小見出し（「②非流動資産」）が
                    // 挟まる型は、見出しの除外語では落ちない。直近の指標キャプションで判定する。
                    if skipNearestAssetCaptionTables,
                        let caption = nearestGeographyMetricCaption(before: table),
                        isGeographyAssetMetricCaption(caption)
                    {
                        candidate = findNextTable(after: table)
                        continue
                    }
                    let grid = expandTable(table)
                    if isUnitCaptionOrDecorativeStub(grid) {
                        // この経路は表を即 append するため、後続スタブが既出表の unitCaption を
                        // 書き換えない。pending は未公開の後続表だけに効く。
                        if let caption = unitCaption(from: grid) {
                            pendingUnitCaption = caption
                        }
                        candidate = findNextTable(after: table)
                        continue
                    }
                    let md = gridToMarkdown(grid)
                    if md.isEmpty || Xbrl.noteTableExclusionKeywords.contains(where: md.contains) {
                        candidate = findNextTable(after: table)
                        continue
                    }
                    let detected = detectPeriod(
                        table: table, grid: grid, fiscalYearEnd: fiscalYearEnd)
                    var workingGrid = grid
                    var workingTable = table
                    let workingPeriod = detected?.0
                    let workingBasis = detected?.1
                    // 改ページで割れた同一表は markdown を結合して1候補にする
                    // （縦: 武田製品別売上 / 横: 三菱商事の事業グループ別収益）。
                    // 小松・オリックスは mergedContinuationGrid が nil のため従来どおり
                    // 別候補として拾い続ける。
                    while let chained = findImmediatelyChainedTable(after: workingTable),
                          !seen.contains(ObjectIdentifier(chained))
                    {
                        let chainedGrid = expandTable(chained)
                        let chainedDetected = detectPeriod(
                            table: chained, grid: chainedGrid, fiscalYearEnd: fiscalYearEnd)
                        let chainedPeriod = chainedDetected?.0
                        guard let merged = mergedContinuationGrid(
                            leading: workingGrid, trailing: chainedGrid,
                            leadingPeriod: workingPeriod, trailingPeriod: chainedPeriod)
                        else { break }
                        seen.insert(ObjectIdentifier(chained))
                        workingGrid = merged
                        workingTable = chained
                    }
                    let published =
                        dropOfWhichRegionColumns
                        ? dropOfWhichHeaderColumns(workingGrid) : workingGrid
                    if isUnitCaptionOrDecorativeStub(published) {
                        if let caption = unitCaption(from: published) {
                            pendingUnitCaption = caption
                        }
                        candidate = findNextTable(after: workingTable)
                        continue
                    }
                    let (caption, origin) = resolvedUnitCaption(
                        grid: published, pending: pendingUnitCaption, table: workingTable)
                    tables.append(BreakdownTable(
                        heading: keyword,
                        markdown: gridToMarkdown(published),
                        period: workingPeriod,
                        unitCaption: caption,
                        unitCaptionOrigin: origin,
                        periodBasis: workingBasis,
                        precedingCaption: nearestPeriodCaption(before: workingTable)
                    ))

                    // 定性の対応表のあとに本表が続く場合は打ち切らず次の表を見る。
                    if !gridHasNumericValue(published) {
                        candidate = findNextTable(after: workingTable)
                        continue
                    }
                    // 収益の分解は種類別の直後に製品表が続き、改ページで複数表に割れる
                    // （Takeda 4502 S100YB5L の ENTYVIO / 消化器系疾患合計）。
                    // 地域表に入ったら打ち切る。
                    if keyword.contains("収益の分解"),
                       let following = nextTableInDocument(after: workingTable)
                    {
                        let followingGrid = expandTable(following)
                        let followingMd = gridToMarkdown(followingGrid)
                        let geographyHits = ["日本", "米国", "海外", "アジア"].filter {
                            followingMd.contains($0)
                        }.count
                        if geographyHits < 2 {
                            candidate = following
                            continue
                        }
                    }

                    // 同じ開示が前期・当期の表を1つの見出しでまとめて紹介しているケース
                    // （学び参照）: 直後に短いラベルだけを挟んで続く表があり、かつ次のいずれかを
                    // 満たすなら「同じ表の続き」とみなして拾い続ける。どちらも満たさなければ
                    // 別の開示とみなし打ち切る。
                    // (a) 見出し行（grid 先頭行）が完全一致するか、西暦年度ラベルだけが異なる
                    //     （実データ検証: 小松製作所の US-GAAP セグメント注記。「2024年度」
                    //     「2025年度」のように見出し行自体に年度が埋め込まれ、前期・当期表で
                    //     完全一致しないため見逃していた）
                    // (b) 見出し行（列構成）自体は一致しないが、行ラベル集合（財務項目名）が
                    //     Jaccard で高一致する（実データ検証: オリックスの US-GAAP セグメント
                    //     注記、issue #103。事業別 view→地域別 view のように列構成が変わる
                    //     開示は (a) では拾えず当期表を取りこぼしていた）
                    if let chained = findImmediatelyChainedTable(after: workingTable),
                       !seen.contains(ObjectIdentifier(chained)) {
                        let chainedGrid = expandTable(chained)
                        if headerRowsMatch(chainedGrid.first, workingGrid.first)
                            || rowLabelSetsOverlapEnough(workingGrid, chainedGrid) {
                            candidate = chained
                            continue
                        }
                    }
                    // オムロン型（S100LLFL）: 前期表のあとに（注）段落と「第84期（自…）」の期見出しを
                    // 挟んで、同じ行ラベルの当期表が続く。注記の長文で上の連鎖が切れる。
                    // 当期にセグメントが増えると見出し行は一致しない（S100TOYL の DSB）。
                    if workingPeriod == "前期",
                       let following = nextTableInDocument(after: workingTable),
                       !seen.contains(ObjectIdentifier(following))
                    {
                        let followingGrid = expandTable(following)
                        if rowLabelSetsOverlapEnough(workingGrid, followingGrid),
                           detectPeriod(
                               table: following, grid: followingGrid, fiscalYearEnd: fiscalYearEnd
                           )?.0 == "当期"
                        {
                            candidate = following
                            continue
                        }
                    }
                    break
                }
            }
        }
        applyPeriodOrdering(&tables)
        return tables
    }

    /// TextBlock要素からHTML表を抽出する汎用ロジック。
    ///
    /// dedicatedTags に一致するブロックは全 table を返す。
    /// mixedTags に一致するブロックは mixedKeywords で見出しを絞る。
    private static func extractFromTextBlocks(
        xbrlDir: URL,
        dedicatedTags: Set<String>,
        mixedTags: Set<String>,
        dedicatedHeading: String,
        mixedKeywords: [String],
        mixedHeadingExclusionKeywords: [String] = [],
        skipGeographyAssetMetricTables: Bool = false,
        mixedHeadingLikeOnly: Bool = false,
        dropOfWhichRegionColumns: Bool = false,
        mixedSkipNearestAssetCaptionTables: Bool = false
    ) -> [BreakdownTable] {
        var tables: [BreakdownTable] = []
        let targets = dedicatedTags.union(mixedTags)
        let fiscalYearEnd = currentFiscalYearEnd(fromXbrlDir: xbrlDir)
        var blocksByTag: [String: [(tag: String, content: String, contextRef: String?)]] = [:]
        var tagOrder: [String] = []
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            var layer: [String: [(tag: String, content: String, contextRef: String?)]] = [:]
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: targets)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    layer[block.tag, default: []].append(block)
                }
            }
            for (tag, blocks) in layer {
                if blocksByTag[tag] == nil { tagOrder.append(tag) }
                blocksByTag[tag] = blocks
            }
        }
        for tag in tagOrder {
            var contextPeriodIndices: [Int] = []
            var contextPeriodRefs: [String] = []
            // 表を含むブロックが前期・当期の両方の contextRef で提出されているか（7162 S100W62Z）。
            let blockPeriods = Set((blocksByTag[tag] ?? []).compactMap { block -> String? in
                guard block.content.lowercased().contains("<table") else { return nil }
                return periodLabel(fromContextRef: block.contextRef)
            })
            let splitByContext = blockPeriods.contains("前期") && blockPeriods.contains("当期")
            for block in blocksByTag[tag] ?? [] {
                var content = block.content
                if !content.lowercased().contains("<table") {
                    // 地域別の専用ブロックだけは、表を使わず 1 行で書いた開示も表にして読む。
                    guard dedicatedTags.contains(block.tag), dedicatedHeading == "地域ごとの情報",
                          let table = inlineRegionSalesTable(fromHtml: content)
                    else { continue }
                    content = table
                }
                if dedicatedTags.contains(block.tag) {
                    // 収益認識関係だけ脚注段落を候補に含める（セグメント情報の表件数 golden を変えない）
                    let includeFootnotes = dedicatedHeading == revenueRecognitionHeading
                    // contextRef→period は HTML に期間見出しが無い dedicated 分割ブロック向け。
                    // 地域（ニチレイ等）と製品・サービス別（ファナック・任天堂・太陽誘電）。
                    // 事業セグメント dedicated は HTML 見出し判定＋既存 golden（スズキ等）を変えない。
                    let contextPeriod =
                        dedicatedHeading == "地域ごとの情報"
                        || dedicatedHeading == productOrServiceHeading
                        ? periodLabel(fromContextRef: block.contextRef) : nil
                    let blockTables = allTablesFromHtml(
                        content, defaultHeading: dedicatedHeading,
                        includeFootnotes: includeFootnotes,
                        skipGeographyAssetMetricTables: skipGeographyAssetMetricTables,
                        defaultPeriod: contextPeriod,
                        defaultPeriodCoversAllTables: splitByContext,
                        dropOfWhichRegionColumns: dropOfWhichRegionColumns,
                        fiscalYearEnd: fiscalYearEnd
                    )
                    if contextPeriod != nil, dedicatedHeading == "地域ごとの情報",
                       let ref = block.contextRef
                    {
                        contextPeriodIndices.append(
                            contentsOf: tables.count..<(tables.count + blockTables.count))
                        contextPeriodRefs.append(ref)
                    }
                    tables.append(contentsOf: blockTables)
                } else if mixedTags.contains(block.tag) {
                    // mixed は1つの contextRef 配下に前期・当期 HTML が同居しうるため
                    // contextRef フォールバックは付けず、見出し直前テキストで判定する。
                    tables.append(contentsOf: keywordTablesFromHtml(
                        content,
                        keywords: mixedKeywords,
                        headingExclusionKeywords: mixedHeadingExclusionKeywords
                            + (skipGeographyAssetMetricTables
                                ? Xbrl.geographyAssetMetricCaptionKeywords : []),
                        headingLikeOnly: mixedHeadingLikeOnly,
                        dropOfWhichRegionColumns: dropOfWhichRegionColumns,
                        skipNearestAssetCaptionTables: mixedSkipNearestAssetCaptionTables,
                        fiscalYearEnd: fiscalYearEnd
                    ))
                }
            }
            // 地域の前期・当期の2ブロックがどちらも CurrentYearDuration で提出されたとき（1963 S100TVFX）、
            // contextRef では期間が決まらない。ブロックをまたいで同一レイアウトの隣接表対
            // （先が前期）に委ねる。contextRef が分かれている通常の提出は変えない。
            // 対は隣り合う2表だけ見る。1ブロックに売上と資産の表が入り [売上前期, 資産前期, 売上当期, 資産当期]
            // と並ぶ提出は対にならず、従来どおり両方当期のまま（未対応）。
            if Set(contextPeriodRefs).count < contextPeriodRefs.count {
                var paired = contextPeriodIndices.map { tables[$0] }
                applyIdenticalPairPeriodLabels(&paired)
                for (index, table) in zip(contextPeriodIndices, paired) {
                    tables[index] = table
                }
            }
        }
        return tables
    }

    private static let inlineRegionEntryPattern = try! NSRegularExpression(
        pattern: #"([^0-9\s、,。:：()（）]+)\s*([0-9][0-9,]*)\s*(百万円|千円)"#)

    /// 「日本 1,036,932千円 アジア 136,056千円 合計 1,172,988千円」（2388 S100ZR2Z）を表の HTML にする。
    /// 見出し以外の文字が残らず、単位が 1 つで、内訳の和が合計と一致するときだけ。それ以外は nil。
    static func inlineRegionSalesTable(fromHtml html: String) -> String? {
        let text = html
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .precomposedStringWithCompatibilityMapping
        let ns = text as NSString
        let matches = inlineRegionEntryPattern.matches(
            in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 3 else { return nil }
        let entries = matches.map { match in
            (label: ns.substring(with: match.range(at: 1)),
             amount: ns.substring(with: match.range(at: 2)),
             unit: ns.substring(with: match.range(at: 3)))
        }
        var rest = text
        for match in matches.reversed() {
            rest = (rest as NSString).replacingCharacters(in: match.range, with: "")
        }
        rest = rest.replacingOccurrences(of: #"\(1\)|売上高|\s"#, with: "", options: .regularExpression)
        let values = entries.compactMap { Double($0.amount.replacingOccurrences(of: ",", with: "")) }
        guard rest.isEmpty, Set(entries.map(\.unit)).count == 1, values.count == entries.count,
              let last = entries.last, last.label == "合計" || last.label == "計",
              let total = values.last,
              abs(values.dropLast().reduce(0, +) - total) <= Double(entries.count),
              entries.dropLast().contains(where: { entry in
                  Xbrl.segmentGeographyLabelKeywordsJa.contains(where: entry.label.contains)
              })
        else { return nil }
        let rows = entries.map { "<tr><td>\($0.label)</td><td>\($0.amount)</td></tr>" }.joined()
        return "<p>(単位：\(last.unit))</p><table><tr><td></td><td>売上高</td></tr>\(rows)</table>"
    }

    /// 『…』で囲まれた部分は他注記・基準書名の引用であり見出しではない
    /// （例: 注記23「セグメント情報」に記載…、基準書2023-07「セグメント情報開示の改善」）。
    /// 【…】は見出し自体に使われる（実データ: 【事業別セグメント情報】）ため対象外。
    private static let quotedSpanRegex = try! NSRegularExpression(pattern: "「[^」]*」")

    private static func stripQuotedSpans(_ text: String) -> String {
        quotedSpanRegex.stringByReplacingMatches(
            in: text, options: [], range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// 句点付きでも表の直前キャプションとして使う定型導入文か。
    /// 「前連結会計年度および当連結会計年度のセグメント情報は以下のとおりです。」等。
    static func isTableIntroCaption(_ text: String) -> Bool {
        text.contains("以下のとおり") || text.contains("次のとおり") || text.contains("下記のとおり")
    }

    // MARK: - dimension 付き fact 抽出（フォールバック）

    /// contextRef → {dimension局所名: member局所名} のマップを作る。
    static func loadDimensionContextMap(xbrlDir: URL) -> [String: [String: String]] {
        loadDimensionContextMaps(xbrlDir: xbrlDir).dims
    }

    static func loadDimensionContextMaps(xbrlDir: URL) -> (
        dims: [String: [String: String]], prefixes: [String: [String: String]]
    ) {
        var contextMap: [String: [String: String]] = [:]
        var prefixes: [String: [String: String]] = [:]
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let collector = ContextDimensionSAXCollector()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.delegate = collector
            parser.parse()
            contextMap.merge(collector.contextMap) { _, new in new }
            prefixes.merge(collector.memberPrefixByContext) { _, new in new }
            }
        }
        return (contextMap, prefixes)
    }

    /// dimension 付き fact を抽出する（売上等への意味づけはしない汎用処理）。
    /// `BltServerContext.resolveEmployeesBreakdown`/`resolveResearchAndDevelopmentBreakdown`
    /// （`Server/BltServerFacade.swift`、内訳取り込み employees / research_and_development 軸）
    /// からも再利用するため internal のまま公開する。
    ///
    /// 対象 dimension 付き fact があるタグについては、同じタグの dimension なし
    /// （または連結/非連結軸だけ）の fact も拾う。セグメント表の「連結財務諸表計上額」列に相当し、
    /// 報告セグメント計とは別値になり得る（第一生命: 計 11,373,330 ≠ 連結 9,873,251）。
    static func extractFactsByDimension(
        xbrlDir: URL,
        dimensionKeywords: [String],
        contextMap: [String: [String: String]]
    ) -> [BreakdownFact] {
        let allFacts = XBRLUtils.collectAllNumericFacts(in: xbrlDir)
        let prefixes = loadDimensionContextMaps(xbrlDir: xbrlDir).prefixes
        var results: [BreakdownFact] = []
        for (tag, ctxMap) in allFacts {
            for (ctxID, fact) in ctxMap {
                guard let dims = contextMap[ctxID], !dims.isEmpty else { continue }
                guard dims.keys.contains(where: { dim in dimensionKeywords.contains(where: dim.contains) }) else { continue }
                let member = XBRLUtils.primaryBreakdownMember(dims)
                results.append(BreakdownFact(
                    tag: tag,
                    contextRef: ctxID,
                    dimensions: dims,
                    value: fact.value,
                    label: fact.label,
                    unitRef: fact.unitRef,
                    decimals: fact.decimals,
                    memberPrefix: member.flatMap { prefixes[ctxID]?[$0] }
                ))
            }
        }
        let dimensionedTags = Set(results.map(\.tag))
        if !dimensionedTags.isEmpty {
            for (tag, ctxMap) in allFacts {
                guard dimensionedTags.contains(tag) else { continue }
                for (ctxID, fact) in ctxMap {
                    let dims = contextMap[ctxID] ?? [:]
                    let hasTargetDim = dims.keys.contains { dim in
                        dimensionKeywords.contains { dim.contains($0) }
                    }
                    guard !hasTargetDim else { continue }
                    // contextMap が欠けると dimension 付き context がここに落ちる。
                    // 連結/非連結以外の Member が contextRef にあれば全社合計ではない。
                    guard isEntityLevelContext(ctxID, dims: dims) else { continue }
                    results.append(BreakdownFact(
                        tag: tag,
                        contextRef: ctxID,
                        dimensions: dims,
                        value: fact.value,
                        label: fact.label,
                        unitRef: fact.unitRef,
                        decimals: fact.decimals,
                        memberPrefix: nil
                    ))
                }
            }
        }
        // Swift Dictionary は走査順が不定のため、出力を決定的にする
        return results.sorted { ($0.tag, $0.contextRef) < ($1.tag, $1.contextRef) }
    }

    /// セグメント表の「連結財務諸表計上額」列。dimension が空、または連結/非連結軸のみ。
    /// contextRef に他の Member が残っていれば contextMap 欠落の dimension 付き fact。
    private static func isEntityLevelContext(_ contextRef: String, dims: [String: String]) -> Bool {
        let extraDims = dims.keys.filter { $0 != "ConsolidatedOrNonConsolidatedAxis" }
        guard extraDims.isEmpty else { return false }
        let members = contextRef.split(separator: "_").filter { $0.hasSuffix("Member") }
        return members.allSatisfy { $0 == "NonConsolidatedMember" || $0 == "ConsolidatedMember" }
    }

    /// facts に売上高/銀行/保険いずれかの認識可能なタグが含まれる場合に限り、
    /// xbrl_facts（構造化・決定的）を html_table（表スクレイピング）より優先する。実データ検証:
    /// 東京海上・第一三共・キッコーマン等は専用 TextBlock タグ（`NotesSegmentInformation
    /// ConsolidatedFinancialStatementsIFRSTextBlock`）と `OperatingSegmentsAxis` 付き facts の
    /// 両方を持ち、facts の方が決定的に解決できる（銀行・保険基準等）ため優先すべき
    /// （issue調査 2026-07-21）。
    ///
    /// 「facts が非空なら無条件で優先」だと壊れる実例（CI で発覚、golden parity 回帰）:
    /// キヤノン・富士フイルムは `NumberOfEmployees`/`CapitalExpendituresOverviewOf...`等
    /// `OperatingSegmentsAxis` 付きだが売上に無関係な facts を持ち、無条件優先だと正しい
    /// html_table（US-GAAP注記の事業別セグメント表）を差し置いて解決不能な facts を選んでしまう。
    /// 認識可能なタグの有無で判定することで、この2社は従来どおり html_table のまま。
    ///
    /// facts 優先時も tables は破棄せず保持する（破棄すると、facts が
    /// 何らかの理由で正規化に失敗した会社が LLM フォールバックの手段を永久に失う）。
    /// 呼び出し側（`BusinessBreakdownResolver` 等）は `method == "xbrl_facts"` を
    /// 優先しつつ、正規化失敗時は `tables` が非空なら LLM 経路へフォールバックする。
    private static func buildResult(
        xbrlDir: URL,
        tables: [BreakdownTable],
        dimensionKeywords: [String]
    ) -> ExtractedBreakdown {
        let contextMap = loadDimensionContextMap(xbrlDir: xbrlDir)
        let facts = extractFactsByDimension(xbrlDir: xbrlDir, dimensionKeywords: dimensionKeywords, contextMap: contextMap)
        if !facts.isEmpty, factsContainRecognizedAmountTag(facts) {
            return ExtractedBreakdown(method: "xbrl_facts", tables: tables, facts: facts)
        }
        if !tables.isEmpty {
            return ExtractedBreakdown(method: "html_table", tables: tables, facts: [])
        }
        // facts はあっても売上相当タグを1つも含まない場合（例: 従業員数・設備投資額のみ）は
        // 「見つかった」とみなさず not_found にする。ZOZO・ベイカレント型（実データ検証: issue #137、
        // 2026-07-26）: OperatingSegmentsAxis 付きの非売上系 fact（CapEx・R&D・従業員数）だけが
        // 存在する単一セグメント企業で、ここを xbrl_facts のまま返すと shouldPreferRevenueRecognition の
        // swap 判定（not_found 必須）に到達できなくなる。`classifyNotApplicableReason` の単一セグメント
        // 診断（`detectSingleSegmentDisclosure`）は method を問わず先に判定するため、この分岐には
        // 依存しない（2026-07-26、資生堂型対応）。
        return ExtractedBreakdown(method: "not_found", tables: [], facts: [])
    }

    /// facts が `BreakdownNormalizer` の売上高ホワイトリスト・銀行・保険いずれかの基準タグを
    /// 1つでも含むか。含まなければ `NumberOfEmployees`/`CapitalExpendituresOverviewOf...`等の
    /// 売上に無関係な facts（キヤノン・富士フイルム型）とみなし、html_table を優先させる。
    /// 上記いずれにも一致しない場合でも、タグ名に "Sales" / "Revenue" を含めば売上相当とみなす
    /// （建設業の完成工事高等、会計基準ごとにタグ名が細かく割れるため個別列挙し切れない。
    /// 実データ検証: 三菱UFJ NetRevenue／建設業 NetSalesOfCompletedConstructionContracts、2026-07-24）。
    static func factsContainRecognizedAmountTag(_ facts: [BreakdownFact]) -> Bool {
        let tags = Set(facts.map(\.tag))
        if tags.contains(where: Xbrl.segmentExternalRevenueTags.contains) { return true }
        if tags.contains(where: Xbrl.segmentBankGrossProfitTags.contains) { return true }
        if tags.contains(where: Xbrl.segmentInsuranceRevenueTags.contains) { return true }
        return tags.contains { $0.contains("Sales") || $0.contains("Revenue") }
    }

    // MARK: - bs4 互換テキスト抽出

    /// BeautifulSoup の get_text() 互換: 子孫テキストノードを区切りなしで連結する。
    /// strip=true は各テキストノードを個別に trim して空を除く（全体 trim ではない）。
    static func bs4Text(_ node: Node, strip: Bool) -> String {
        var parts: [String] = []
        collectTextNodes(node, into: &parts)
        if strip {
            return parts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined()
        }
        return parts.joined()
    }

    private static func collectTextNodes(_ node: Node, into parts: inout [String]) {
        if let textNode = node as? TextNode {
            parts.append(textNode.getWholeText())
            return
        }
        for child in node.getChildNodes() {
            collectTextNodes(child, into: &parts)
        }
    }
}

// MARK: - SAX コレクター (private)

extension BreakdownExtractor {
    /// 報告セグメントの概要（区分の決め方・各区分の製品と子会社・区分の変更）を含む注記の冒頭。
    /// 再編の移り先を Jev に判定させる根拠にする。注記が無ければ nil。
    static func segmentNoteOverviewText(xbrlDir: URL, limit: Int = segmentNoteOverviewTextLimit) -> String? {
        let tags = Xbrl.businessSegmentTextBlockTags.union(Xbrl.businessSegmentEtcTextBlockTags)
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: tags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    // 金額の表は別の材料（区分名と売上の一覧）で渡す。文字の表（区分ごとの製品・事業の表）は残す。
                    let withoutTables = textOnlyTables(block.content)
                    let text = DescriptionOfBusinessExtractor.htmlToText(withoutTables)
                    guard let start = text.range(of: "報告セグメント") else { continue }
                    return String(text[start.lowerBound...].prefix(limit))
                }
            }
        }
        return nil
    }

    static let segmentNoteOverviewTextLimit = 6000

    /// セグメント注記が「売上高に代えて、…を「X」として記載」と書いた X。無いとき・複数の名前があるときは nil。
    static func declaredSegmentSalesLabel(xbrlDir: URL) -> String? {
        let tags = Xbrl.businessSegmentTextBlockTags.union(Xbrl.businessSegmentEtcTextBlockTags)
            .union(Xbrl.businessSegmentMixedTextBlockTags)
        var labels = Set<String>()
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: tags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks {
                    labels.formUnion(declaredSalesLabels(
                        in: DescriptionOfBusinessExtractor.htmlToText(block.content)))
                }
            }
        }
        return labels.count == 1 ? labels.first : nil
    }

    /// 本文中の「売上高に代えて、…「X」(として／を)記載」の X。1 文の中だけで対応を取る。
    static func declaredSalesLabels(in text: String) -> Set<String> {
        let compact = text.filter { !$0.isWhitespace }
        guard let pattern = try? NSRegularExpression(
            pattern: "売上高に代えて[^。]{0,120}?「([^」。]{1,30})」(?:として|を)記載")
        else { return [] }
        let source = compact as NSString
        return Set(
            pattern.matches(in: compact, range: NSRange(location: 0, length: source.length))
                .map { source.substring(with: $0.range(at: 1)) })
    }

    /// 表のうち、数字のセルが半分以上のもの（金額・構成の表）を除く。文字が中心の表は残す。
    static func textOnlyTables(_ html: String) -> String {
        guard let table = try? NSRegularExpression(
            pattern: "<table\\b.*?</table>", options: [.dotMatchesLineSeparators, .caseInsensitive]),
            let cell = try? NSRegularExpression(
                pattern: "<t[dh]\\b[^>]*>(.*?)</t[dh]>",
                options: [.dotMatchesLineSeparators, .caseInsensitive])
        else { return html }
        let source = html as NSString
        var result = ""
        var cursor = 0
        for match in table.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            let body = source.substring(with: match.range)
            var numeric = 0
            var total = 0
            for found in cell.matches(in: body, range: NSRange(location: 0, length: (body as NSString).length)) {
                let raw = (body as NSString).substring(with: found.range(at: 1))
                let text = DescriptionOfBusinessExtractor.htmlToText(raw)
                guard !text.isEmpty else { continue }
                total += 1
                let digits = text.filter { $0.isNumber || ",.△▲-−%() ".contains($0) }.count
                if digits == text.count { numeric += 1 }
            }
            if total > 0, numeric * 2 < total { result += body } else { result += " " }
        }
        result += source.substring(from: cursor)
        return result
    }
}

/// 指定 local tag の TextBlock 要素のインナーコンテンツを全件収集する。
/// EDINET の TextBlock はエスケープ済み HTML がテキストとして埋め込まれているため、
/// foundCharacters の連結でデコード済み HTML 文字列が得られる。
private final class TextBlockSAXCollector: NSObject, XMLParserDelegate {
    private let targetTags: Set<String>
    private(set) var blocks: [(tag: String, content: String, contextRef: String?)] = []
    private var capturingTag: String?
    private var capturingContextRef: String?
    private var buffer = ""
    private var depth = 0

    init(targetTags: Set<String>) {
        self.targetTags = targetTags
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        if capturingTag != nil {
            depth += 1
            let attrs = attributeDict.map { " \($0.key)=\"\($0.value)\"" }.joined()
            buffer += "<\(elementName)\(attrs)>"
            return
        }
        if targetTags.contains(XBRLUtils.localName(of: elementName)) {
            capturingTag = XBRLUtils.localName(of: elementName)
            capturingContextRef = attributeDict["contextRef"]
            buffer = ""
            depth = 0
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard let tag = capturingTag else { return }
        if depth == 0 {
            blocks.append((tag: tag, content: buffer, contextRef: capturingContextRef))
            capturingTag = nil
            capturingContextRef = nil
            buffer = ""
        } else {
            depth -= 1
            buffer += "</\(elementName)>"
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturingTag != nil { buffer += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if capturingTag != nil {
            buffer += String(decoding: CDATABlock, as: UTF8.self)
        }
    }
}

/// xbrli:context の xbrldi:explicitMember から dimension マップを収集する。
/// shouldProcessNamespaces = true で使うこと（elementName が local name になる）。
private final class ContextDimensionSAXCollector: NSObject, XMLParserDelegate {
    private static let xbrldiNS = "http://xbrl.org/2006/xbrldi"

    private(set) var contextMap: [String: [String: String]] = [:]
    private(set) var memberPrefixByContext: [String: [String: String]] = [:]
    private var currentContextID: String?
    private var currentDims: [String: String] = [:]
    private var currentPrefixes: [String: String] = [:]
    private var contextDepth = 0
    private var memberDimension: String?
    private var memberText = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        if currentContextID != nil {
            contextDepth += 1
            if elementName == "explicitMember", namespaceURI == Self.xbrldiNS {
                memberDimension = attributeDict["dimension"]
                memberText = ""
            }
        } else if elementName == "context", let id = attributeDict["id"] {
            currentContextID = id
            currentDims = [:]
            currentPrefixes = [:]
            contextDepth = 0
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if memberDimension != nil { memberText += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if let dim = memberDimension, elementName == "explicitMember", namespaceURI == Self.xbrldiNS {
            let qname = memberText.trimmingCharacters(in: .whitespacesAndNewlines)
            let dimLocal = localPart(dim)
            let valLocal = localPart(qname)
            if !dimLocal.isEmpty && !valLocal.isEmpty {
                currentDims[dimLocal] = valLocal
                if let colon = qname.lastIndex(of: ":") {
                    currentPrefixes[valLocal] = String(qname[..<colon])
                }
            }
            memberDimension = nil
            memberText = ""
        }
        guard currentContextID != nil else { return }
        if contextDepth == 0 {
            if !currentDims.isEmpty {
                contextMap[currentContextID!] = currentDims
                if !currentPrefixes.isEmpty {
                    memberPrefixByContext[currentContextID!] = currentPrefixes
                }
            }
            currentContextID = nil
        } else {
            contextDepth -= 1
        }
    }

    private func localPart(_ qname: String) -> String {
        guard let idx = qname.lastIndex(of: ":") else { return qname }
        return String(qname[qname.index(after: idx)...])
    }
}

extension BreakdownExtractor {
    /// 指定タグの TextBlock を（訂正の展開ディレクトリを後勝ちで）集める。`GeographyAssetCells` 用。
    static func textBlocks(
        xbrlDir: URL, tags: Set<String>
    ) -> [(tag: String, content: String, contextRef: String?)] {
        var blocksByTag: [String: [(tag: String, content: String, contextRef: String?)]] = [:]
        var tagOrder: [String] = []
        for root in XBRLUtils.xbrlSearchRoots(in: xbrlDir) {
            var layer: [String: [(tag: String, content: String, contextRef: String?)]] = [:]
            for file in XBRLUtils.findXbrlFiles(in: root) {
                guard let data = try? Data(contentsOf: file) else { continue }
                let collector = TextBlockSAXCollector(targetTags: tags)
                let parser = XMLParser(data: data)
                parser.delegate = collector
                parser.parse()
                for block in collector.blocks { layer[block.tag, default: []].append(block) }
            }
            for (tag, blocks) in layer {
                if blocksByTag[tag] == nil { tagOrder.append(tag) }
                blocksByTag[tag] = blocks
            }
        }
        return tagOrder.flatMap { blocksByTag[$0] ?? [] }
    }
}
