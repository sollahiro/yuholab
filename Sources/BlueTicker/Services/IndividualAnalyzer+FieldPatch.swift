// financials の項目だけの組み直し（`FinancialsPatchField`）: 格納年度の書類から指定した項目だけを読み直す。

import Foundation

/// `IndividualAnalyzer.patchFields` の結果。
enum FinancialsFieldPatchOutcome {
    case patched([FinancialsYear])
    case fullRebuild(reason: String)
}

extension IndividualAnalyzer {
    /// 格納行（`stored`）の各年度で、`fields` だけをその年の書類（訂正の overlay 込み）から読み直す。
    /// 書類の選び方・訂正の overlay は全組立（`fetchAndBuild`）と同じ。Jev は呼ばない。
    func patchFields(
        code: String, analysisYears: Int, stored: [FinancialsYear],
        fields: Set<FinancialsPatchField>
    ) async -> FinancialsFieldPatchOutcome {
        guard !fields.isEmpty else { return .fullRebuild(reason: "no_fields") }
        let docs = await EdinetDiscovery.buildDocumentIndexForCode(
            code: code, client: edinetClient, analysisYears: analysisYears)
        guard !docs.isEmpty else { return .fullRebuild(reason: "empty_document_index") }

        let targetDocs = financialsAnnualDocuments(docs)
        let plan = planFinancialsFieldPatch(targetDocuments: targetDocs, stored: stored)
        guard case .patch(let documentsByDocID) = plan else {
            if case .fullRebuild(let reason) = plan { return .fullRebuild(reason: reason) }
            return .fullRebuild(reason: "unknown")
        }

        let originals = targetDocs.compactMap(xbrlSourceDocument(fromEdinetFields:))
        let corrections = docs.compactMap(xbrlSourceDocument(fromEdinetFields:))
            .filter { $0.docTypeCode == Api.docTypeAmendment }
        let correctionIDsByOriginal = preferredCorrectionDocIDsByOriginal(
            originals: originals, corrections: corrections)

        var years = stored
        let ordered = fields.sorted()
        for index in years.indices {
            guard let docID = years[index].docId, documentsByDocID[docID] != nil else {
                return .fullRebuild(reason: "stored_year_without_doc")
            }
            guard let annual = await resolveAnnualXbrlDirectory(
                originalDocID: docID,
                correctionDocIDs: correctionIDsByOriginal[docID] ?? [],
                download: { await edinetClient.downloadDocument($0) }
            ) else { return .fullRebuild(reason: "xbrl_unavailable") }
            defer { annual.removeTemporaryCopy() }
            let xbrlDir = annual.url
            var document = FinancialsPatchDocument(xbrlDir: xbrlDir, edinetIndustry: edinetIndustry)
            for field in ordered {
                field.assign(field.read(from: &document), to: &years[index])
                field.assignCompanion(from: &document, to: &years[index])
            }
        }
        FinancialsPatchField.recomputeDependents(of: fields, in: &years)
        return .patched(years)
    }
}
