import Foundation
import Testing
@testable import BltCore

@Suite struct MasterDataManagerTests {

    @Test func testResolveEdinetCSVURLUsesEnvPathFirst() {
        let existing = "/opt/yuholab-assets/EdinetcodeDlInfo.csv"
        let url = resolveEdinetCSVURL(
            environment: ["BLT_ASSETS_PATH": "/opt/yuholab-assets"],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/usr/local/bin/ticker"),
            fileExists: { $0 == existing }
        )

        #expect(url?.path == existing)
    }

    @Test func testResolveEdinetCSVURLUsesCurrentDirectoryAssets() {
        let existing = "/repo/assets/EdinetcodeDlInfo.csv"
        let url = resolveEdinetCSVURL(
            environment: [:],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/usr/local/bin/ticker"),
            fileExists: { $0 == existing }
        )

        #expect(url?.path == existing)
    }

    @Test func testResolveEdinetCSVURLUsesExecutableAdjacentAssets() {
        let existing = "/tmp/yuholab/assets/EdinetcodeDlInfo.csv"
        let url = resolveEdinetCSVURL(
            environment: [:],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/tmp/yuholab/ticker"),
            fileExists: { $0 == existing }
        )

        #expect(url?.path == existing)
    }

    @Test func testResolveEdinetCSVURLUsesHomebrewPkgshareAssets() {
        let existing = "/opt/homebrew/Cellar/yuholab/26.5.3/share/yuholab/assets/EdinetcodeDlInfo.csv"
        let url = resolveEdinetCSVURL(
            environment: [:],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/opt/homebrew/Cellar/yuholab/26.5.3/bin/ticker"),
            fileExists: { $0 == existing }
        )

        #expect(url?.path == existing)
    }

    @Test func testResolveEdinetCSVWriteURLUsesEnvPathEvenWhenFileMissing() {
        let url = resolveEdinetCSVWriteURL(
            environment: ["BLT_ASSETS_PATH": "/opt/yuholab-assets"],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/usr/local/bin/ticker"),
            fileExists: { _ in false }
        )

        #expect(url?.path == "/opt/yuholab-assets/EdinetcodeDlInfo.csv")
    }

    @Test func testResolveEdinetCSVWriteURLFallsBackToExistingReadPathWithoutEnv() {
        let existing = "/repo/assets/EdinetcodeDlInfo.csv"
        let url = resolveEdinetCSVWriteURL(
            environment: [:],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/usr/local/bin/ticker"),
            fileExists: { $0 == existing }
        )

        #expect(url?.path == existing)
    }

    @Test func testResolveEdinetCSVWriteURLReturnsNilWithoutEnvOrExistingFile() {
        let url = resolveEdinetCSVWriteURL(
            environment: [:],
            currentDirectoryPath: "/repo",
            executableURL: URL(fileURLWithPath: "/usr/local/bin/ticker"),
            fileExists: { _ in false }
        )

        #expect(url == nil)
    }

    @Test func testCurrentEdinetCSVLoadsListedCompanyName() async throws {
        let manager = MasterDataManager()
        let stock = try #require(await manager.getByCode("6501"), "6501 が CSV に見つからない — EdinetcodeDlInfo.csv が欠落しているかコード検索が壊れている")

        #expect(stock.coName == "株式会社日立製作所")
        #expect(stock.s33nm == "電気機器")
        #expect(stock.mktNm == "上場")
    }

    @Test func testCurrentEdinetCSVLoadsAlphanumericSecurityCode() async throws {
        let manager = MasterDataManager()
        let stock = try #require(await manager.getByCode("477A"), "477A が CSV に見つからない — EdinetcodeDlInfo.csv が欠落しているか英数字コードのパースが壊れている")
        #expect(!stock.coName.isEmpty)

        let go = try #require(await manager.getByCode("581A"), "581A が CSV に見つからない")
        #expect(go.coName == "ＧＯ株式会社")
        #expect(go.mktNm == "上場")
    }

    @Test func testListedCodesExcludesForeignFilerEvenWhenListed() async throws {
        let manager = MasterDataManager()
        // 1773（ワイ・ティー・エル・コーポレーション・バーハッド）は上場区分「上場」だが
        // 提出者種別が「外国法人・組合」。listedCodes() は国内法人向けユニバースのため除外する。
        let stock = try #require(await manager.getByCode("1773"))
        #expect(stock.mktNm == "上場")
        #expect(stock.filerType == "外国法人・組合")

        let listed = await manager.listedCodes()
        #expect(!listed.contains("1773"))
        #expect(listed.contains("6501"))
        #expect(listed.contains("581A"))
    }

    @Test func testForeignFilerCodesIncludesListedForeignIssuers() async throws {
        let manager = MasterDataManager()
        let foreign = await manager.foreignFilerCodes()
        let listed = await manager.listedCodes()
        // 東証の外国法人・組合は listedCodes から除外し、書類同期でも同じ集合で落とす。
        for code in ["1773", "7699", "9399"] {
            let stock = try #require(await manager.getByCode(code))
            #expect(stock.filerType == "外国法人・組合")
            #expect(foreign.contains(code))
            #expect(!listed.contains(code))
        }
        #expect(!foreign.contains("6501"))
    }

    @Test func testCurrentEdinetCSVLoadsEdinetCodeForListedIssuer() async throws {
        let manager = MasterDataManager()
        let stock = try #require(await manager.getByCode("542A"))
        #expect(stock.edinetCode == "E41361")
        #expect(stock.mktNm == "上場")
        #expect(stock.coName.contains("ビタブリッド"))

        let byEdinet = await manager.listedSecCodeByEdinetCode()
        #expect(byEdinet["E41361"] == "542A0")
        #expect(await manager.edinetCode(forListedCode: "542A") == "E41361")
        #expect(await listedEdinetCode(forCode: "542A") == "E41361")
        #expect(await listedSecCodeByEdinetCode()["E41361"] == "542A0")
    }

    @Test func parseCSVRowKeepsCommasInsideQuotes() {
        let fields = parseCSVRow(#"72030,"株式会社 ""例"" 商会",製造業"#)
        #expect(fields.count == 3)
        #expect(fields[0] == "72030")
        #expect(fields[1] == #"株式会社 "例" 商会"#)
        #expect(fields[2] == "製造業")
    }

    @Test func parseCSVRowDoesNotSplitOnQuotedComma() {
        let fields = parseCSVRow(#"477A0,"Foo, Bar K.K.",情報・通信業"#)
        #expect(fields == ["477A0", "Foo, Bar K.K.", "情報・通信業"])
    }

    @Test func industryForEdinetCodeIsSubmitterIndustry() async throws {
        let manager = MasterDataManager()
        // ゆうちょ銀行 7182（貯金は DepositsLiabilities で BNK マーカーが無い）も銀行業。
        #expect(await manager.industry(forEdinetCode: "E31775") == "銀行業")
        #expect(await manager.industry(forEdinetCode: "E03606") == "銀行業")      // 三菱UFJ FG（銀行持株）
        #expect(await manager.industry(forEdinetCode: "E03729") == "その他金融業")  // 信金中央金庫
        #expect(await manager.industry(forEdinetCode: "E99999") == nil)
    }
}
