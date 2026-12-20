// Feed Update の公開 JSON 組み立て（DB 非依存）。

import Foundation
import Testing

@testable import BlueTickerCore

private func rec(
    _ docID: String,
    secCode: String? = "72030",
    filerName: String = "トヨタ自動車株式会社",
    docType: String = "120",
    ordinanceCode: String? = "010",
    periodEnd: String = "2025-03-31",
    submit: String
) -> EdinetDocumentRecord {
    EdinetDocumentRecord(
        docID: docID, edinetCode: "E00001", secCode: secCode, filerName: filerName,
        docTypeCode: docType, ordinanceCode: ordinanceCode, formCode: "030000",
        periodStart: "2024-04-01", periodEnd: periodEnd,
        submitDateTime: submit, docDescription: "有価証券報告書")
}

@Suite struct FeedAssemblyTests {
    @Test func parseLimitClampsAndDefaults() {
        #expect(parseFeedLimit(nil) == Api.feedLimitDefault)
        #expect(parseFeedLimit(0) == Api.feedLimitDefault)
        #expect(parseFeedLimit(-3) == Api.feedLimitDefault)
        #expect(parseFeedLimit(20) == 20)
        #expect(parseFeedLimit(Api.feedLimitMax + 50) == Api.feedLimitMax)
    }

    @Test func parseFilingsMaxYearsClampsAndDefaults() {
        #expect(parseFilingsMaxYears(nil) == Api.filingsMaxYearsDefault)
        #expect(parseFilingsMaxYears(0) == Api.filingsMaxYearsDefault)
        #expect(parseFilingsMaxYears(-1) == Api.filingsMaxYearsDefault)
        #expect(parseFilingsMaxYears(3) == 3)
        #expect(parseFilingsMaxYears(Api.filingsMaxYearsMax + 50) == Api.filingsMaxYearsMax)
    }

    @Test func parseDaysClampsAndDefaults() {
        #expect(parseFeedDays(nil) == Api.feedUpdateDaysDefault)
        #expect(parseFeedDays(0) == Api.feedUpdateDaysDefault)
        #expect(parseFeedDays(30) == 30)
        #expect(parseFeedDays(Api.feedDaysMax + 1) == Api.feedDaysMax)
        #expect(parseFeedUpdateDays(nil) == Api.feedUpdateDaysDefault)
        #expect(parseFeedUpdateDays(0) == Api.feedUpdateDaysDefault)
        #expect(parseFeedLimit(nil) == 10)
    }

    @Test func normalizedTickerCodeAcceptsFourCharacterJPCodes() {
        #expect(normalizedTickerCode("7203") == "7203")
        #expect(normalizedTickerCode("477a") == "477A")
        #expect(normalizedTickerCode(" 6758 ") == "6758")
        #expect(normalizedTickerCode("72030") == nil)
        #expect(normalizedTickerCode("12") == nil)
        #expect(normalizedTickerCode("7203!") == nil)
        #expect(normalizedTickerCode(nil) == nil)
    }

    @Test func parseDocTypesDropsUnknownAndDefaultsToAnnualAndHalfYear() {
        #expect(Api.feedDefaultDocTypes == ["120", "160"])
        #expect(parseFeedDocTypes(nil) == Api.feedDefaultDocTypes)
        #expect(parseFeedDocTypes("") == Api.feedDefaultDocTypes)
        #expect(parseFeedDocTypes("999") == Api.feedDefaultDocTypes)
        #expect(parseFeedDocTypes("120,160,120,999") == ["120", "160"])
        #expect(parseFeedDocTypes(" 130 ") == ["130"])
    }

    @Test func listedTickerCodeRequiresFiveDigitSuffixZero() {
        #expect(listedTickerCode(fromSecCode: "72030") == "7203")
        #expect(listedTickerCode(fromSecCode: "208A0") == "208A")
        #expect(listedTickerCode(fromSecCode: nil) == nil)
        #expect(listedTickerCode(fromSecCode: "7203") == nil)
        #expect(listedTickerCode(fromSecCode: "72031") == nil)
        #expect(listedTickerCode(fromSecCode: "00000") == nil)
    }

    @Test func listedIssuerCodeFillsEmptySecCodeFromEdinetMap() {
        let map = ["E41361": "542A0"]
        #expect(
            listedIssuerCode(
                secCode: nil, edinetCode: "E41361", listedSecCodeByEdinetCode: map) == "542A")
        #expect(
            listedIssuerCode(
                secCode: "  ", edinetCode: "E41361", listedSecCodeByEdinetCode: map) == "542A")
        #expect(
            listedIssuerCode(
                secCode: "542A0", edinetCode: "E00000", listedSecCodeByEdinetCode: map) == "542A")
    }

    @Test func listedIssuerCodeFillsUnassigned00000FromEdinetMap() {
        // 上場前に出した有報は secCode が 00000。後から上場した発行体（646A クラサスケミカル）へ寄せる。
        let map = ["E42126": "646A0"]
        #expect(
            listedIssuerCode(
                secCode: "00000", edinetCode: "E42126", listedSecCodeByEdinetCode: map) == "646A")
        #expect(
            listedIssuerCode(
                secCode: "00000", edinetCode: "E99999", listedSecCodeByEdinetCode: map) == nil)
    }

    @Test func listedIssuerCodeDoesNotOverrideNonEmptyInvalidSecCode() {
        let map = ["E41361": "542A0"]
        #expect(
            listedIssuerCode(
                secCode: "12345", edinetCode: "E41361", listedSecCodeByEdinetCode: map) == nil)
        #expect(
            listedIssuerCode(
                secCode: nil, edinetCode: "E99999", listedSecCodeByEdinetCode: map) == nil)
    }

    @Test func updatesSkipUnassignedSecCode00000() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 12))!
        let records = [
            rec("S100Z0VF", secCode: "00000", filerName: "クラサスケミカル株式会社",
                submit: "2026-09-07 15:30"),
            rec("S100Z0JO", secCode: "208A0", filerName: "株式会社構造計画研究所ホールディングス",
                submit: "2026-09-04 15:37"),
        ]
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 90, docTypes: ["120"], now: now)
        let items = json["items"] as? [[String: Any]]
        #expect(items?.compactMap { $0["doc_id"] as? String } == ["S100Z0JO"])
        #expect(items?.first?["code"] as? String == "208A")
        let total = json["total"] as? [String: Any]
        #expect(total?["day"] as? Int == 0)
        #expect(total?["week"] as? Int == 1)
    }

    @Test func updatesFillLimitAcrossMoreThanAWeek() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 12))!
        let records = (0..<12).map { i -> EdinetDocumentRecord in
            let day = utcCalendar.date(byAdding: .day, value: -i, to: now)!
            return rec("S\(i)", submit: "\(feedDateString(day)) 09:00")
        }
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 90, docTypes: ["120"], now: now)
        let items = json["items"] as? [[String: Any]]
        #expect(items?.count == 10)
        #expect(items?.compactMap { $0["doc_id"] as? String } == (0..<10).map { "S\($0)" })
        let total = json["total"] as? [String: Any]
        #expect(total?["day"] as? Int == 1)
        #expect(total?["week"] as? Int == 7)
    }

    @Test func updatesSampleWhenOneDayExceedsLimit() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 20, hour: 12))!
        let records = (0..<15).map { i in
            rec("S\(String(format: "%02d", i))", submit: String(format: "2026-06-20 %02d:00", 15 - i))
        }
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 7, docTypes: ["120"], now: now)
        let items = json["items"] as? [[String: Any]]
        let ids = items?.compactMap { $0["doc_id"] as? String } ?? []
        let expected = Set(feedSampleIDs(records.map(\.docID), count: 10, seed: "2026-06-20"))
        #expect(Set(ids) == expected)
        #expect(ids.count == 10)
        let submitted = items?.compactMap { $0["submitted_at"] as? String } ?? []
        #expect(submitted == submitted.sorted(by: >))
        let again = assembleFeedUpdates(
            from: records, limit: 10, days: 7, docTypes: ["120"], now: now)
        let againIds = (again["items"] as? [[String: Any]])?.compactMap { $0["doc_id"] as? String }
        #expect(againIds == ids)
    }

    @Test func feedSampleIDsIsStableAndIgnoresInputOrder() {
        let ids = (0..<15).map { "DOC\($0)" }
        let sampled = feedSampleIDs(ids, count: 10, seed: "2026-06-20")
        #expect(sampled.count == 10)
        #expect(Set(sampled).isSubset(of: Set(ids)))
        #expect(feedSampleIDs(ids, count: 10, seed: "2026-06-20") == sampled)
        #expect(feedSampleIDs(ids.reversed(), count: 10, seed: "2026-06-20") == sampled)
    }

    @Test func updatesAreChronologicalDocumentsAndSkipUnlisted() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 20, hour: 12))!
        let records = [
            rec("S1", submit: "2026-06-20 09:00"),
            rec("S2", secCode: nil, filerName: "某ファンド", submit: "2026-06-20 10:00"),
            rec("S3", secCode: "67580", filerName: "ソニーグループ株式会社", submit: "2026-06-19 08:00"),
        ]
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 7, docTypes: ["120"], now: now)
        #expect(json["schema_version"] as? Int == Api.feedSchemaVersion)
        #expect(json["date"] as? String == "2026-06-20")
        #expect(json["days"] as? Int == 7)
        let total = json["total"] as? [String: Any]
        #expect(total?["day"] as? Int == 1)
        #expect(total?["week"] as? Int == 2)
        #expect(json["doc_types"] as? [String] == ["120"])
        let items = json["items"] as? [[String: Any]]
        #expect(items?.compactMap { $0["doc_id"] as? String } == ["S1", "S3"])
        #expect(items?.first?["code"] as? String == "7203")
        #expect(items?.first?["name"] as? String == "トヨタ自動車株式会社")
        #expect(items?.first?["doc_type"] as? String == "120")
        #expect(items?.first?["submitted_at"] as? String == "2026-06-20 09:00")
        #expect(items?.first?["filing_count"] == nil)
    }

    @Test func updatesRespectLimit() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 27, hour: 12))!
        let records = (0..<8).map { rec("S\($0)", submit: "2026-06-2\(7 - $0) 09:00") }
        let json = assembleFeedUpdates(
            from: records, limit: 3, days: 7, docTypes: ["120"], now: now)
        let items = json["items"] as? [[String: Any]]
        let total = json["total"] as? [String: Any]
        #expect(items?.count == 3)
        #expect(total?["day"] as? Int == 1)
        #expect(total?["week"] as? Int == 7)
        #expect(items?.compactMap { $0["doc_id"] as? String } == ["S0", "S1", "S2"])
    }

    @Test func updatesTotalSplitsTodayAndWeekIndependentOfItemDays() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 8, day: 22, hour: 8))!
        let records = [
            rec("TODAY", submit: "2026-08-22 09:00"),
            rec("YDAY", secCode: "67580", filerName: "ソニーグループ株式会社", submit: "2026-08-21 09:00"),
            rec("WEEK", secCode: "99840", filerName: "ソフトバンクグループ株式会社",
                submit: "2026-08-16 09:00"),
            rec("OLD", submit: "2026-08-10 09:00"),
        ]
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 1, docTypes: ["120"], now: now)
        let total = json["total"] as? [String: Any]
        #expect(json["date"] as? String == "2026-08-22")
        #expect(total?["day"] as? Int == 1)
        #expect(total?["week"] as? Int == 3)
        let items = json["items"] as? [[String: Any]]
        #expect(items?.compactMap { $0["doc_id"] as? String } == ["TODAY"])
    }

    @Test func feedInclusiveCutoffDateStringIsUTCHyphenated() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 8, day: 22, hour: 7))!
        #expect(feedDateString(now) == "2026-08-22")
        #expect(feedInclusiveCutoffDateString(days: 1, now: now) == "2026-08-22")
        #expect(feedInclusiveCutoffDateString(days: 7, now: now) == "2026-08-16")
        #expect(feedSubmitDatePrefix("2026-08-22 09:00") == "2026-08-22")
    }

    @Test func nextDateStringRollsOverMonthAndYear() {
        #expect(feedNextDateString("2026-08-22") == "2026-08-23")
        #expect(feedNextDateString("2026-02-28") == "2026-03-01")
        #expect(feedNextDateString("2028-02-28") == "2028-02-29")
        #expect(feedNextDateString("2026-12-31") == "2027-01-01")
        #expect(feedNextDateString("2026-08-22 09:00") == nil)
        #expect(feedNextDateString("") == nil)
    }

    @Test func updatesUseProvidedTotalsInsteadOfScanningRecords() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 20, hour: 12))!
        let records = (0..<10).map { i in
            rec("S\(String(format: "%02d", i))", submit: String(format: "2026-06-20 %02d:00", 15 - i))
        }
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 7, docTypes: ["120"], now: now,
            dayTotal: 15, weekTotal: 40)
        let total = json["total"] as? [String: Any]
        #expect(total?["day"] as? Int == 15)
        #expect(total?["week"] as? Int == 40)
        let items = json["items"] as? [[String: Any]]
        #expect(items?.count == 10)
    }

    @Test func updatesSkipTrustBeneficiaryOrdinance030() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 8, day: 29, hour: 12))!
        let records = [
            rec("S100YCDE", submit: "2026-06-16 11:38"),
            rec("S100YZ8K", ordinanceCode: "030", submit: "2026-08-28 16:00"),
        ]
        let json = assembleFeedUpdates(
            from: records, limit: 10, days: 7, docTypes: ["120"], now: now)
        let items = json["items"] as? [[String: Any]]
        #expect(items?.compactMap { $0["doc_id"] as? String } == [])
        let total = json["total"] as? [String: Any]
        #expect(total?["day"] as? Int == 0)
        #expect(total?["week"] as? Int == 0)
    }
}
