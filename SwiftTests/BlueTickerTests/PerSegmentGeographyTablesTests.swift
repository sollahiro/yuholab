// 回帰: 7162。地域ごとの情報がセグメントごとの表に分かれる書類は、1事業の表を全社の地域別にしない。

import Testing
@testable import BlueTickerCore

@Suite struct PerSegmentGeographyTablesTests {
    @Test func captionsNamingBusinessesArePerSegmentTables() {
        let text = """
            ２ 地域ごとの情報
            (1) 営業収益
            ① ディーリング事業における営業収益
            日本 海外 合計
            (注) 同事業の営業収益は、国内外の裁定取引等から生じたものです。
            ② 電力取引関連事業における営業収益
            日本 海外 合計
            """
        #expect(BreakdownExtractor.textShowsPerSegmentGeographyTables(text))
    }

    @Test func wholeCompanyTableIsNotPerSegment() {
        let text = """
            ２ 地域ごとの情報
            (1) 売上高
            日本 米国 合計
            (注) 不動産事業における売上高は日本に含めています。
            """
        #expect(!BreakdownExtractor.textShowsPerSegmentGeographyTables(text))
    }
}
