// 単一セグメントの文から事業名を取る純関数のテスト。文言は有報の実文。

import Testing

@testable import BlueTickerCore

@Suite struct SingleSegmentBusinessNameTests {
    private func name(_ sentence: String) -> String? {
        SegmentNotePatternClassifier.singleSegmentBusinessName(from: sentence)
    }

    /// 324A S100YSTV: 後から始めた事業ではなく、単一セグメントの事業。
    @Test func laterStartedBusinessIsNotTheSegmentName() {
        #expect(
            name("当社は、従来、集客事業の単一セグメントとして事業を営んでおりましたが、当事業年度より施設再生・リセール事業を開始しております。")
                == "集客事業")
    }

    @Test func fragmentIsReplacedByTheWholePhrase() {
        #expect(
            name("当社は、空調・防災関連機器の製造販売並びにこれらに付帯する事業の単一セグメントであるため、記載を省略しております。")
                == "空調・防災関連機器の製造販売並びにこれらに付帯する事業")
        #expect(name("当社グループは、化学工業製品の製造販売事業の単一セグメントです。") == "化学工業製品の製造販売事業")
        #expect(name("当社グループは集約した「人材育成事業」の単一セグメントです。") == "人材育成事業")
    }

    @Test func noNameWhenNothingReadsAsAName() {
        #expect(name("当社グループは、小売及びこれに付随する事業を行う単一セグメントであるため、記載を省略しております。") == nil)
    }

    @Test func ordinaryNameIsKept() {
        #expect(name("当社グループは、不動産事業の単一セグメントであるため、記載を省略しております。") == "不動産事業")
    }
}
