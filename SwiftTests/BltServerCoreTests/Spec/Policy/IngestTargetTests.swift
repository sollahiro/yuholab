// `--stages` CSV のパース仕様を検証する。未指定＝overviews 以外、部分選択、不正入力＝nil。

import BlueTickerCore
import Testing

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore

@Suite("parseIngestTargets")
struct IngestTargetTests {
    @Test("未指定は全対象")
    func nilSelectsAll() {
        #expect(
            parseIngestTargets(nil)
                == Set(IngestTarget.allCases).subtracting([.overviews]))
        #expect(parseIngestTargets(nil)?.contains(.overviews) == false)
        #expect(parseIngestTargets(nil)?.contains(.financialsFirstHalf) == true)
        #expect(parseIngestTargets("overviews") == [.overviews])
    }

    @Test("単一対象を選択")
    func singleTarget() {
        #expect(parseIngestTargets("financials") == [.financials])
        #expect(parseIngestTargets("financials-h1") == [.financialsFirstHalf])
        #expect(parseIngestTargets("filing-sections") == nil)  // 廃止済み
        #expect(parseIngestTargets("breakdowns") == [.breakdowns])
        #expect(parseIngestTargets("statements") == [.statements])
        #expect(parseIngestTargets("statement-notes") == [.notes])
        #expect(parseIngestTargets("overviews") == [.overviews])
        #expect(parseIngestTargets("relations") == nil)  // 廃止済み
        #expect(parseIngestTargets("industry-kpis") == nil)  // 廃止済み
    }

    @Test("複数対象をカンマ区切りで選択")
    func multipleTargets() {
        #expect(parseIngestTargets("financials,filing-sections") == nil)
        #expect(
            parseIngestTargets(
                "financials,financials-h1,breakdowns,statements,statement-notes,overviews")
                == Set(IngestTarget.allCases))
    }

    @Test("前後空白と重複を許容する")
    func whitespaceAndDuplicates() {
        #expect(parseIngestTargets(" financials , breakdowns ") == [.financials, .breakdowns])
        #expect(parseIngestTargets("statements,statements") == [.statements])
    }

    @Test("旧数値トークンと未知トークンは nil")
    func legacyAndUnknownTokensAreNil() {
        for token in ["3", "4", "4half", "5", "6", "7", "financials,4", "foo", "icons"] {
            #expect(parseIngestTargets(token) == nil)
        }
    }

    @Test("有効トークンが 0 個なら nil")
    func emptySelectionIsNil() {
        #expect(parseIngestTargets("") == nil)
        #expect(parseIngestTargets(",") == nil)
        #expect(parseIngestTargets(" ") == nil)
    }
}

@Suite("parseStatementNoteTypes")
struct StatementNoteTypesParseTests {
    @Test("未指定は全 note_type（nil）")
    func nilSelectsAll() {
        #expect(parseStatementNoteTypes(nil) == nil)
    }

    @Test("単一 note_type")
    func singleType() {
        #expect(parseStatementNoteTypes("per_share_information") == ["per_share_information"])
    }

    @Test("複数 note_type")
    func multipleTypes() {
        let selected = parseStatementNoteTypes("per_share_information,issued_shares_and_capital")
        #expect(selected == ["per_share_information", "issued_shares_and_capital"])
    }

    @Test("未知トークンは nil")
    func unknownTokenIsNil() {
        #expect(parseStatementNoteTypes("per_share_information,foo") == nil)
    }

    @Test("廃止した note_type は未知")
    func droppedTypesAreUnknown() {
        #expect(parseStatementNoteTypes("dividends") == nil)
        #expect(parseStatementNoteTypes("policy_holding_securities") == nil)
        #expect(parseStatementNoteTypes("borrowings_schedule") == nil)
        #expect(parseStatementNoteTypes("lease_liabilities") == nil)
        #expect(parseStatementNoteTypes("property_plant_equipment_schedule") == nil)
        #expect(parseStatementNoteTypes("goodwill_and_intangibles") == nil)
    }

    @Test("空選択は nil")
    func emptyIsNil() {
        #expect(parseStatementNoteTypes("") == nil)
    }
}

/// `--axes`: breakdowns ステージを指定した軸だけに絞る。未指定は全軸、未知の軸・空は nil(usage エラー)。
@Suite("parseIngestAxes")
struct IngestAxesTests {
    @Test("未指定は絞り込みなし")
    func nilMeansAllAxes() {
        #expect(parseIngestAxes(nil) == nil)
    }

    @Test("単一・複数の軸を選択")
    func selectsAxes() {
        #expect(parseIngestAxes("segment") == ["segment"])
        #expect(
            parseIngestAxes("segment, interest_bearing_debt")
                == ["segment", "interest_bearing_debt"])
        #expect(parseIngestAxes("employees") == nil)
        #expect(parseIngestAxes("capex") == nil)
        #expect(parseIngestAxes("research_and_development") == nil)
    }

    @Test("未知の軸・空は nil")
    func rejectsUnknownOrEmpty() {
        #expect(parseIngestAxes("segment,unknown_axis") == nil)
        #expect(parseIngestAxes("") == nil)
        #expect(parseIngestAxes(",") == nil)
    }

    @Test("廃止した軸は受理しない")
    func rejectsRetiredAxes() {
        for axis in retiredBreakdownAxes {
            #expect(parseIngestAxes(axis) == nil, "\(axis)")
        }
        #expect(parseIngestAxes(breakdownAxisProductService) == nil)
    }

    @Test("実装済みの軸はすべて受理する")
    func acceptsEverySupportedAxis() {
        for axis in [
            breakdownAxisSegment, breakdownAxisGeography,
            breakdownAxisInterestBearingDebt,
        ] + breakdownSegmentMetricAxes {
            #expect(parseIngestAxes(axis) == [axis], "\(axis)")
        }
    }
}

@Suite("parseIngestFields")
struct IngestFieldsTests {
    @Test func parsesKnownFinancialsFields() {
        #expect(parseIngestFields("capex,depreciation") == ["capex", "depreciation"])
        #expect(parseIngestFields(" depreciation ") == ["depreciation"])
    }

    @Test func rejectsUnknownOrEmpty() {
        #expect(parseIngestFields("capex,sga") == nil)
        #expect(parseIngestFields(",") == nil)
        #expect(parseIngestFields(nil) == nil)
    }

    @Test func listsSupportedFields() {
        #expect(supportedIngestFields == [
            "capex", "depreciation", "lease_repayment", "equity_ratio", "cet1_ratio", "domestic_capital_ratio", "loans", "deposits", "employees",
            "buyback_ss", "buyback_cf", "dividend_paid_cf"])
    }
}
