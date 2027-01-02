import Foundation

/// `GET /v1/companies/{code}/waterfall/segment` の公開 JSON の手書き。画面が読むキーだけ持つ。
struct SegmentWaterfallResponse: Codable {
    var code: String?
    var metric: String?
    var years: [Year]

    struct Year: Codable {
        var docId: String?
        var fiscalYear: Int?
        var fyEnd: String?
        /// true の年は、前年との線を切る合図。
        var lineCut: Bool?
        var segments: [Segment]
        /// 売上の基準。`bank` は銀行が売上高に代えて開示する業務粗利益。古いサーバーには無い。
        var salesBasis: String?
        /// 前年と結べなかった旧区分と新区分の組。古いサーバーには無い。
        var reorgs: [Reorg]?
        /// 複数対複数の再編の旧区分 → 新区分の組。古いサーバーには無い。
        var reorgLinks: [ReorgLink]?
        /// 前年と当年の間に帯を引いてよい旧区分 → 新区分の組。古いサーバーには無い（帯は引かない）。
        var reorgFlows: [Flow]?
        /// 当年の区分に移っていない旧区分（終了）。
        var reorgEnds: [ReorgEnd]?
        /// 主な移り先が無く分かれた旧区分。
        var reorgSplits: [ReorgSplit]?
        /// 区分の切り方（事業別・地域別など）を変えた年だけ true。
        var reorgBasisChanged: Bool?
        /// 連結合計。報告セグメントの無い年（単一セグメント）でも、あれば返る。
        var consolidated: Consolidated?

        enum CodingKeys: String, CodingKey {
            case docId = "doc_id"
            case fiscalYear = "fiscal_year"
            case fyEnd = "fy_end"
            case lineCut = "line_cut"
            case segments, reorgs, consolidated
            case salesBasis = "sales_basis"
            case reorgLinks = "reorg_links"
            case reorgFlows = "reorg_flows"
            case reorgEnds = "reorg_ends"
            case reorgSplits = "reorg_splits"
            case reorgBasisChanged = "reorg_basis_changed"
        }
    }

    /// `kind` は continue / rename / restated / successor / split / group / absorbed。
    struct Flow: Codable {
        var from: String?
        var to: String?
        var kind: String?
    }

    struct ReorgEnd: Codable {
        var from: String?
    }

    struct ReorgSplit: Codable {
        var from: String?
    }

    struct Consolidated: Codable {
        var value: Double?
    }

    struct ReorgLink: Codable {
        var from: String?
        var to: String?
        var basis: String?
    }

    /// `kind` は merge（旧 2 以上・新 1）/ split / replace / regroup。
    struct Reorg: Codable {
        var kind: String?
        var from: [Ref]?
        var to: [Ref]?
        /// 旧と新の合計が近い部分集合に分けた組（regroup を分けた残り）。古いサーバーには無い。
        var balanced: Bool?
    }

    struct Ref: Codable {
        var label: String?
        var segmentKey: String?
        var value: Double?

        enum CodingKeys: String, CodingKey {
            case label
            case segmentKey = "segment_key"
            case value
        }
    }

    struct Segment: Codable {
        var label: String
        var segmentKey: String?
        var value: Double?
        var prior: Prior?

        enum CodingKeys: String, CodingKey {
            case label
            case segmentKey = "segment_key"
            case value, prior
        }
    }

    /// 前年のどの行と結ぶか。`decision` は connect / rename / reorg / break。
    /// `segmentKey` は connect / rename のときだけ前年の行のキー。
    struct Prior: Codable {
        var decision: String?
        var segmentKey: String?

        enum CodingKeys: String, CodingKey {
            case decision
            case segmentKey = "segment_key"
        }
    }
}

/// `GET /v1/companies/{code}/waterfall/geography` の公開 JSON の手書き。画面が読むキーだけ持つ。
struct GeographyWaterfallResponse: Codable {
    var years: [Year]
    /// 直近の有報の地域別の状態。`ok`（実データあり）/ 省略の理由 / `unavailable`（未取得）。古いサーバーは無い。
    var latestStatus: String?
    /// 範囲内で地域別が無い年と、その年の連結売上高。古いサーバーには無い。
    var missingYears: [MissingYear]?

    enum CodingKeys: String, CodingKey {
        case years
        case latestStatus = "latest_status"
        case missingYears = "missing_years"
    }

    struct MissingYear: Codable {
        var fyEnd: String?
        var sales: Double?

        enum CodingKeys: String, CodingKey {
            case fyEnd = "fy_end"
            case sales
        }
    }

    struct Year: Codable {
        var fyEnd: String?
        var fiscalYear: Int?
        /// 地域の切り方が同じ（または持ち上げて同じにできる）年どうしの塊の番号。同じ値の年どうしは比べられる。
        var comparableGroup: Int?
        /// 塊の境目の年で true。
        var lineCut: Bool?
        /// 開示のままの地域。`region` は正規化コード（辞書に無いときは null）。
        var regions: [Region]?
        /// 塊の全年で同じキーにそろえた地域。
        var comparableRegions: [Block]?
        /// `segment`: 報告セグメントが地域別の書類を地域別に読み替えた年。古いサーバーには無い。
        var source: String?
        /// 読み替えた年の元の行（開示のままの名前と外部売上）。
        var segmentRows: [SegmentRow]?
        /// 読み替えた年と、1 つ古い年（決算期が 1 年差）の行を、地理タグの国の集合でつないだ組。
        var geoLinks: [GeoLink]?

        enum CodingKeys: String, CodingKey {
            case fyEnd = "fy_end"
            case fiscalYear = "fiscal_year"
            case comparableGroup = "comparable_group"
            case lineCut = "line_cut"
            case regions
            case comparableRegions = "comparable_regions"
            case source
            case segmentRows = "segment_rows"
            case geoLinks = "geo_links"
        }
    }

    struct SegmentRow: Codable {
        var label: String
        var value: Double?
    }

    /// `kind` は `same`（国の集合が同じ）/ `overlap`（重なる。枝分かれ・まとまり）。`from` は古い年、`to` は今の年の行名。
    struct GeoLink: Codable {
        var from: String
        var to: String
        var kind: String?
    }

    struct Region: Codable {
        var label: String
        var region: String?
        var value: Double?
    }

    struct Block: Codable {
        var region: String
        var members: [String]?
        var value: Double?
    }
}

/// `GET /v1/companies/{code}/breakdown?axis=segment|geography` の公開 JSON の手書き。
struct BreakdownResponse: Codable {
    var docId: String?
    var breakdown: Body?

    enum CodingKeys: String, CodingKey {
        case docId = "doc_id"
        case breakdown
    }

    struct Body: Codable {
        var rows: [Row]
        var segmentStructure: String?
        /// `bank` は、売上高に代えて業務粗利益を載せた銀行（`segment` 軸）。
        var salesBasis: String?

        enum CodingKeys: String, CodingKey {
            case rows
            case segmentStructure = "segment_structure"
            case salesBasis = "sales_basis"
        }
    }

    struct Row: Codable {
        var label: String
        var rowKind: String?
        var segmentKey: String?
        /// `business` / `geographic`（`segment` 軸のみ）。
        var segmentBasis: String?
        /// `geography` 軸の売上高。
        var amount: Double?
        /// `segment` 軸のセル。
        var externalSales: Cell?
        var profit: Cell?
        /// この書類の前期列にある、この書類の区分での前期の外部売上。前期列を読めた行だけに付く（古い行には無い）。
        var priorYearExternalSales: Cell?
        /// 地理タグ（地域別の行のうちタグが付いたもの）。古い行・対象外の行には無い。
        var geo: Geo?

        enum CodingKeys: String, CodingKey {
            case label
            case rowKind = "row_kind"
            case segmentKey = "segment_key"
            case segmentBasis = "segment_basis"
            case amount
            case externalSales = "external_sales"
            case profit
            case priorYearExternalSales = "prior_year_external_sales"
            case geo
        }
    }

    struct Cell: Codable {
        var value: Double?
    }

    /// 行の地理タグ（`GeoRowTag` の公開 JSON）。`kind` は KEYS / DIFFERENCE / OTHERS / RELATIVE / NON_GEO / UNRESOLVED。
    struct Geo: Codable {
        var kind: String
        var keys: [String]?
        var parent: String?
        var base: StringList?
        var except: [String]?
        var reason: String?
    }

    /// 文字列 1 つでも文字列の配列でも読む（`base` はサーバーが両方の形で返す）。
    struct StringList: Codable, Equatable {
        var values: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let one = try? container.decode(String.self) {
                values = [one]
            } else {
                values = try container.decode([String].self)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(values)
        }
    }
}

/// `GET /v1/geo/regions` の公開 JSON。
struct GeoRegionsResponse: Codable {
    var version: String
    var countries: [String]
    var regions: [String: [String]]
}
