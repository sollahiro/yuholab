import Testing

@testable import BlueTickerCore

struct ShareholderCategoryTests {
    private func classify(_ name: String, _ address: String?, listed: Bool = false) -> ShareholderCategory? {
        ShareholderCategoryRules.classify(name: name, address: address, isListed: listed)
    }

    @Test func trustAndCustody() {
        #expect(classify("日本マスタートラスト信託銀行㈱", "東京都港区赤坂一丁目８番１号") == .trust)
        #expect(classify("㈱日本カストディ銀行", "東京都中央区晴海一丁目８番12号") == .trust)
    }

    @Test func foreignByNomineeOrAddress() {
        #expect(classify(
            "ステート ストリート バンク アンド トラスト カンパニー（常任代理人 ㈱みずほ銀行決済営業部）",
            "One Congress Street, Suite 1, Boston, Massachusetts, U.S.A.（東京都港区港南二丁目15番１号）") == .foreign)
        // 名前に目印が無くても、海外の住所なら外国。
        #expect(classify("ＴＴＹ Ｍａｎａｇｅｍｅｎｔ Ｂ．Ｖ．", "Prins Bernhardplein 200, Amsterdam, Netherlands") == .foreign)
        #expect(classify("ヤマダ商事", "10 Anson Road, Singapore") == .foreign)
    }

    @Test func insurerSecuritiesOther() {
        #expect(classify("日本生命保険（相）", "大阪府大阪市中央区今橋三丁目５番12号") == .insurer)
        #expect(classify("野村證券㈱", "東京都中央区日本橋一丁目13番１号") == .securities)
        #expect(classify("トヨタ自動車取引先持株会", "愛知県豊田市トヨタ町１番地") == .employeeStock)
        #expect(classify("㈶豊田財団", "愛知県豊田市トヨタ町１番地") == .other)
        #expect(classify("㈱三菱ＵＦＪ銀行", "東京都千代田区丸の内二丁目７番１号") == .bank)
    }

    @Test func corporationByFormOrListing() {
        #expect(classify("㈱デンソー", "愛知県刈谷市昭和町一丁目１番地") == .corporation)
        #expect(classify("豊田自動織機", "愛知県刈谷市豊田町二丁目１番地", listed: true) == .corporation)
    }

    @Test func personHasNoStreetNumber() {
        #expect(classify("豊田 章男", "愛知県豊田市") == .person)
        // 番地まである同形の名前は個人と決めない。
        #expect(classify("豊田 章男", "愛知県豊田市トヨタ町１番地") == nil)
        #expect(classify("豊田章男", "愛知県豊田市") == .person)
    }

    @Test func latinOnlyJapaneseCompanyIsNotForeign() {
        // 画面で「外国」になっていた㈱UNO-HD（住所は日本）。
        #expect(classify("㈱UNO-HD", "東京都港区六本木六丁目10番１号") == .corporation)
        #expect(classify("KDDI", "東京都千代田区飯田橋三丁目10番10号") == .corporation)
        // 住所が無いときは名前で外国と推す。
        #expect(classify("GOLDMAN SACHS INTERNATIONAL", nil) == .foreign)
        #expect(classify("セントラル短資㈱", "東京都中央区日本橋本石町一丁目２番２号") == .securities)
    }

    @Test func undecidedIsNil() {
        #expect(classify("アルファ興産", "愛知県名古屋市中区栄一丁目１番１号") == nil)
    }
}
