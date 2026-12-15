import Foundation

// MARK: - 新しい有報の年度だけを足す組立
//
// 古い年度はそれぞれ自分の年の有報（＋その年の訂正の overlay）から組み立てるので、新しい有報が
// 出ても値は変わらない。全組立と同じ索引で「対象の有報（新しい順に analysisYears 本）」を出し、
// 格納行に無い書類が全部格納行の最新年より新しく、残りがすべて格納行の書類のときだけ、
// 新しい書類だけを解いて格納行の年度に足す。年をまたぐ値は営業利益の前年差分解だけで、
// 前年は格納行から読む（`FinancialsYear.toYearEntry`）。条件から外れたら全組立へ戻す。

/// 新しい年度だけを足せるかの判定。
enum NewFinancialsYearsPlan {
    /// 解く有報（格納最新年より新しい書類だけ）と、窓に残る格納行の書類。
    case append(newDocuments: [[String: Any]], retainedDocIDs: Set<String>)
    /// 全組立に戻す理由（ログ用）。
    case fullRebuild(reason: String)
}

/// 新しい年度だけを足した結果。
enum IndividualNewYearsOutcome {
    /// `years` は新しい順の窓全体（新しい年度＋残った格納年度）。`newEntries` は解いた新しい年度。
    case appended(years: [FinancialsYear], newEntries: [YearEntry])
    case fullRebuild(reason: String)
}

/// 全組立が読む有報（`financialsAnnualDocuments` 済み）と格納行の年度から、新しい年度だけを足せるか決める。
/// - 格納行に年度が無い・年度に doc_id か fy_end が無い → 全組立
/// - 格納行に無い書類が無い（high-water が動いたのに窓が同じ）→ 全組立
/// - 格納行に無い書類のどれかが格納最新年以前 → 全組立（遅れて出た過去年度の有報など）
/// - 窓に残る書類に格納行に無いものがある（索引の抜け・解けなかった年など）→ 全組立
func planNewFinancialsYears(
    targetDocuments: [[String: Any]], stored: [FinancialsYear]
) -> NewFinancialsYearsPlan {
    guard !stored.isEmpty else { return .fullRebuild(reason: "no_stored_years") }
    var storedDocIDs = Set<String>()
    var storedNewest = ""
    for year in stored {
        guard let docID = year.docId, !docID.isEmpty, let fyEnd = year.fyEnd, !fyEnd.isEmpty else {
            return .fullRebuild(reason: "stored_year_without_doc")
        }
        storedDocIDs.insert(docID)
        storedNewest = max(storedNewest, String(fyEnd.prefix(10)))
    }

    var newDocuments: [[String: Any]] = []
    var retained = Set<String>()
    for doc in targetDocuments {
        guard let docID = doc["docID"] as? String, !docID.isEmpty,
            let fyEnd = doc["edinet_fy_end"] as? String, !fyEnd.isEmpty
        else { return .fullRebuild(reason: "target_document_without_fy_end") }
        if storedDocIDs.contains(docID) {
            retained.insert(docID)
        } else if String(fyEnd.prefix(10)) > storedNewest {
            newDocuments.append(doc)
        } else {
            return .fullRebuild(reason: "unstored_document_not_newest")
        }
    }
    guard !newDocuments.isEmpty else { return .fullRebuild(reason: "no_new_annual_document") }
    return .append(newDocuments: newDocuments, retainedDocIDs: retained)
}

/// 新しい年度（解いた `YearEntry`）と窓に残る格納年度を、全組立と同じ値になるよう合わせる。
/// 格納年度の値はそのまま使い、新しい年度だけ前年差分解などを計算する。
/// 窓の最古年は全組立では前年が無いので、前年依存の値を null に戻す。
func mergeNewFinancialsYears(
    newEntries: [YearEntry], stored: [FinancialsYear], retainedDocIDs: Set<String>
) -> [FinancialsYear] {
    let retained = stored.filter { retainedDocIDs.contains($0.docId ?? "") }
    let newDocIDs = Set(newEntries.compactMap(\.calculatedData.docID))

    // 新しい年度の前年差は前の年の値が要るので、残る格納年度を内部モデルへ戻して並べる。
    var entries = newEntries + retained.map { $0.toYearEntry() }
    entries.sort { ($0.fyEnd ?? "") > ($1.fyEnd ?? "") }
    applyOperatingProfitChangeToYears(&entries)
    applyRoeDuPontToYears(&entries)
    applyWorkingCapitalAndCCCToYears(&entries)

    let freshYears = entries
        .filter { newDocIDs.contains($0.calculatedData.docID ?? "") }
        .map { FinancialsYear($0) }
    var years = uniquedYearsByFyEnd(
        (freshYears + retained).sorted { ($0.fyEnd ?? "") > ($1.fyEnd ?? "") })
    if !years.isEmpty {
        years[years.count - 1].clearPriorDependentMetrics()
    }
    // 新しい有報の推移表で、格納年度の EPS・BPS も揃え直す（古い年度は自分の有報の値のままだと、
    // 新しい有報までに入った株式分割の遡及修正が反映されない）。
    if let latest = newEntries
        .filter({ $0.perShareHistory != nil })
        .max(by: { ($0.fyEnd ?? "") < ($1.fyEnd ?? "") })
    {
        applyPerShareHistory(latest.perShareHistory, latestFyEnd: latest.fyEnd, to: &years)
    }
    return years
}

extension IndividualAnalyzer {
    /// 格納行（`stored`）に、新しい有報の年度だけを解いて足す。足せないときは `.fullRebuild`。
    /// 書類の選び方・訂正の overlay は全組立（`fetchAndBuild`）と同じ。
    func appendNewYears(
        code: String, analysisYears: Int, stored: [FinancialsYear]
    ) async -> IndividualNewYearsOutcome {
        let docs = await EdinetDiscovery.buildDocumentIndexForCode(
            code: code, client: edinetClient, analysisYears: analysisYears)
        guard !docs.isEmpty else { return .fullRebuild(reason: "empty_document_index") }

        let targetDocs = financialsAnnualDocuments(docs)
        let plan = planNewFinancialsYears(targetDocuments: targetDocs, stored: stored)
        guard case .append(let newDocuments, let retainedDocIDs) = plan else {
            if case .fullRebuild(let reason) = plan { return .fullRebuild(reason: reason) }
            return .fullRebuild(reason: "unknown")
        }

        let originals = targetDocs.compactMap(xbrlSourceDocument(fromEdinetFields:))
        let corrections = docs.compactMap(xbrlSourceDocument(fromEdinetFields:))
            .filter { $0.docTypeCode == Api.docTypeAmendment }
        let correctionIDsByOriginal = preferredCorrectionDocIDsByOriginal(
            originals: originals, corrections: corrections)

        var newEntries: [YearEntry] = []
        for doc in newDocuments {
            let docID = doc["docID"] as? String ?? ""
            guard let entry = await processDocument(
                doc, issuerCode: code, correctionDocIDs: correctionIDsByOriginal[docID] ?? [])
            else { return .fullRebuild(reason: "new_document_unreadable") }
            newEntries.append(entry)
        }

        let years = mergeNewFinancialsYears(
            newEntries: newEntries, stored: stored, retainedDocIDs: retainedDocIDs)
        return .appended(years: years, newEntries: newEntries)
    }
}
