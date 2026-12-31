import Testing
@testable import BlueTickerCore

@Suite struct CompanySearchTests {
    private func codes(_ query: String, limit: Int = 50) async -> [String] {
        await MasterDataManager().search(query, limit: limit).map(\.code)
    }

    @Test(arguments: [
        ("sony", "6758"), ("そにー", "6758"), ("コマツ", "6301"), ("こまつ", "6301"),
        ("キャノン", "7751"), ("富士フィルム", "4901"), ("高島屋", "8233"),
        ("しょうせんみつい", "9104"), ("日本せいてつ", "5401"), ("川崎きせん", "9107"),
        ("アデカ", "4401"), ("あすかねっと", "2438"), ("トヨタ自動車(株)", "7203"),
        ("ブリジストン", "5108"), ("キーエンス", "6861"), ("6501", "6501"),
    ])
    func findsSpellingVariants(query: String, code: String) async {
        #expect(await codes(query).contains(code))
    }

    @Test func strongerMatchesComeFirst() async {
        #expect(await codes("イオン").first == "8267")
        #expect(await codes("7203").first == "7203")
        #expect(await codes("ソニーグループ").first == "6758")
    }

    @Test func everyAliasPutsItsListedCompanyFirst() async throws {
        let url = try #require(resolveAssetFileURL(filename: "search/aliases.tsv"))
        let aliases = parseSearchAliases(try String(contentsOf: url, encoding: .utf8))
        #expect(!aliases.isEmpty)
        let manager = MasterDataManager()
        var keys: [String: String] = [:]
        for (code, names) in aliases {
            #expect(await manager.getByCode(code)?.mktNm == "上場", "\(code)")
            for name in names {
                // 同じ照合キーを2社に付けない。
                let key = CompanySearchText.nameKey(name)
                #expect(keys.updateValue(code, forKey: key) == nil, "\(name)")
                #expect(await manager.search(name, limit: 1).first?.code == code, "\(name)")
            }
        }
    }

    @Test func otherCompaniesStayBelowTheAliasedOne() async {
        let found = await codes("日産")
        #expect(found.first == "7201")
        #expect(found.count > 1)
    }

    @Test func emptyAndSymbolOnlyQueriesReturnNothing() async {
        #expect(await codes("").isEmpty)
        #expect(await codes("　 ").isEmpty)
        #expect(await codes("・").isEmpty)
        #expect(await codes("株式会社").isEmpty)
    }

    @Test func englishCorporateWordsDoNotMatchEveryone() {
        let keys = CompanyNameKeys(name: "例商事株式会社", reading: "レイショウジカブシキガイシャ", english: "Rei Shoji Co., Ltd.")
        #expect(keys.rank(of: CompanySearchText.nameKey("LTD")) == nil)
        #expect(keys.rank(of: CompanySearchText.nameKey("shoji")) == 4)
        #expect(keys.rank(of: CompanySearchText.nameKey("oji")) == nil)
    }

    private let entries = [
        CompanyOverviewSearch.Entry(code: "0001", overview: "自動車部品と半導体検査装置を製造する。"),
        CompanyOverviewSearch.Entry(code: "0002", overview: "半導体の検査装置を開発・製造する。"),
        CompanyOverviewSearch.Entry(code: "0003", overview: "回転寿司チェーンを運営する。"),
        CompanyOverviewSearch.Entry(code: "0004", overview: "ゴルフ場を運営する。"),
    ]

    @Test func overviewRequiresAllWordsAndPrefersEarlierMention() {
        #expect(CompanyOverviewSearch.match("半導体 検査装置", in: entries) == ["0002", "0001"])
        #expect(CompanyOverviewSearch.match("半導体の検査装置", in: entries) == ["0002", "0001"])
        #expect(CompanyOverviewSearch.match("半導体 ゴルフ場", in: entries).isEmpty)
    }

    @Test func overviewFoldsKanaAndSynonyms() {
        #expect(CompanyOverviewSearch.match("すし", in: entries) == ["0003"])
        #expect(CompanyOverviewSearch.match("ごるふ場", in: entries) == ["0004"])
        #expect(CompanyOverviewSearch.match("を", in: entries).isEmpty)
        #expect(CompanyOverviewSearch.match("　", in: entries).isEmpty)
    }

    @Test func facadeAppendsOverviewMatchesAfterNameMatches() async throws {
        let entries = [
            CompanyOverviewSearch.Entry(code: "7203", overview: "ゴルフ場を運営する。"),
            CompanyOverviewSearch.Entry(code: "ZZZZ", overview: "ゴルフ場を運営する。"),
        ]
        let results = await MasterDataManager().searchResults(
            forCodes: CompanyOverviewSearch.match("ゴルフ場", in: entries))
        #expect(results.map(\.code) == ["7203"])
    }
}
