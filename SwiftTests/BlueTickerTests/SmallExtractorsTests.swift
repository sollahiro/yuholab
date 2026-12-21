// employees / capital_expenditure / research_development を FieldSet ダイレクト構築でテストする。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct SmallExtractorsTests {

    // MARK: - EmployeesExtractor

    @Test func testEmployeesConsolidatedDirect() {
        let tagElements: XbrlTagElements = [
            "NumberOfEmployees": [
                "CurrentYearInstant": 5000.0,
                "Prior1YearInstant": 4800.0,
            ]
        ]
        let fs = makeFieldSet(("NumberOfEmployees", 5000.0, 4800.0))
        let result = EmployeesExtractor.extract(fieldSet: fs, tagElements: tagElements)
        #expect(result.current == 5000.0)
        #expect(result.prior == 4800.0)
        #expect(result.method == "direct")
    }

    @Test func testEmployeesFallbackToGroupEmployees() {
        let tagElements: XbrlTagElements = [
            "NumberOfGroupEmployees": ["CurrentYearInstant": 3000.0]
        ]
        let fs = makeFieldSet(("NumberOfGroupEmployees", 3000.0, nil))
        let result = EmployeesExtractor.extract(fieldSet: fs, tagElements: tagElements)
        #expect(result.current == 3000.0)
        #expect(result.method == "direct")
    }

    @Test func testEmployeesNotFound() {
        let result = EmployeesExtractor.extract(fieldSet: [:], tagElements: [:])
        #expect(result.current == nil)
        #expect(result.method == "not_found")
        #expect(result.scope == "unknown")
    }

    @Test func testEmployeesScopeConsolidatedWhenInstantContext() {
        let tagElements: XbrlTagElements = [
            "NumberOfEmployees": ["CurrentYearInstant": 5000.0]
        ]
        let fs = makeFieldSet(("NumberOfEmployees", 5000.0, nil))
        let result = EmployeesExtractor.extract(fieldSet: fs, tagElements: tagElements)
        #expect(result.scope == "consolidated")
    }

    /// 6016 ジャパンエンジン 2023/03: 連結の当期は nil、前期だけ連結値があり、当期は非連結のみ開示。
    @Test func testEmployeesNonConsolidatedWhenConsolidatedCurrentNilButPriorPresent() {
        let tagElements: XbrlTagElements = [
            "NumberOfEmployees": [
                "Prior1YearInstant": 345.0,
                "CurrentYearInstant_NonConsolidatedMember": 355.0,
                "Prior1YearInstant_NonConsolidatedMember": 333.0,
            ]
        ]
        let fs = fieldSetFromInstant(tagElements)
        let result = EmployeesExtractor.extract(fieldSet: fs, tagElements: tagElements)
        #expect(result.current == 355.0)
        #expect(result.scope == "nonconsolidated")
    }

    // MARK: - RDExtractor

    @Test func testRdCommonTagFound() {
        let fs = makeFieldSet(("ResearchAndDevelopmentExpensesResearchAndDevelopmentActivities", 1_000_000.0, 900_000.0))
        let result = RDExtractor.extract(fieldSet: fs, accountingStandard: "J-GAAP")
        #expect(result.current == 1_000_000.0)
    }

    @Test func testRdJgaapFallback() {
        // 共通タグなし → J-GAAP フォールバック
        let fs = makeFieldSet(("ResearchAndDevelopmentExpenses", 800_000.0, 750_000.0))
        let result = RDExtractor.extract(fieldSet: fs, accountingStandard: "J-GAAP")
        #expect(result.current == 800_000.0)
    }

    @Test func testRdIfrsFallback() {
        let fs = makeFieldSet(("ResearchAndDevelopmentExpensesIFRS", 600_000.0, nil))
        let result = RDExtractor.extract(fieldSet: fs, accountingStandard: "IFRS")
        #expect(result.current == 600_000.0)
    }

    @Test func testRdNotFound() {
        let result = RDExtractor.extract(fieldSet: [:], accountingStandard: "J-GAAP")
        #expect(result.current == nil)
        #expect(result.method == "not_found")
    }
}
