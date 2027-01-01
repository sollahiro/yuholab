import Foundation

// Port of blue_ticker/utils/edinet_discovery.py

// withTaskGroup で [[String: Any]] を返すための @unchecked Sendable ラッパー。
// JSON 値は actor 内で生成され、所有権転送で受け渡す。
private struct YearDocs: @unchecked Sendable {
    let docs: [[String: Any]]
}

enum EdinetDiscovery {
    private static let seedDocTypes: Set<String> = [
        Api.docTypeAnnualReport,
        Api.docTypeQuarterlyReport,
        Api.docTypeHalfYearReport,
    ]
    private static let halfYearDocTypes: Set<String> = [
        Api.docTypeQuarterlyReport,
        Api.docTypeHalfYearReport,
    ]

    // MARK: - Main entry points

    /// 指定銘柄の過去 analysisYears 年分の有価証券報告書（+ 訂正書類）を返す。
    /// 各書類には edinet_fy_end / fiscal_year / period_type が付与される。
    static func buildDocumentIndexForCode(
        code: String,
        client: EdinetAPIClient,
        initialScanDays: Int = 365,
        analysisYears: Int = 5
    ) async -> [[String: Any]] {
        // ① 直近スキャンで有報または半期報告書を1件発見 → edinetCode を取得
        guard let recent = await findMostRecentFiling(code: code, client: client, scanDays: initialScanDays) else {
            return []
        }
        guard let edinetCode = recent["edinetCode"] as? String, !edinetCode.isEmpty else {
            return []
        }

        // ② 年次インデックスを並列取得
        // EDINET の「今日」は JST（`edinetToday`）。UTC 暦日だと JST 0:00〜8:59 に1日（年初は1年）ずれ、
        // 当日（JST）提出の書類と当年の年次インデックスを取りこぼす。
        let todayYear = utcCalendar.component(.year, from: edinetToday())
        let scanStartYear = todayYear - analysisYears
        var allDocs: [[String: Any]] = []
        await withTaskGroup(of: YearDocs.self) { group in
            for year in scanStartYear...todayYear {
                group.addTask {
                    // 全提出者の一覧は大きいので、連結する前にこの会社の分だけにする。
                    YearDocs(docs: await client.catchupDocumentIndexForYear(year).filter {
                        $0["edinetCode"] as? String == edinetCode
                    })
                }
            }
            for await r in group {
                allDocs.append(contentsOf: r.docs)
            }
        }

        // 年次インデックスの境界で同一 docID が重複しうるため docID で一意化する。
        // 重複は同一書類のため先勝ちで安全。Dictionary 構築のクラッシュと有報の二重計上を防ぐ。
        var seenDocIDs = Set<String>()
        allDocs = allDocs.filter { doc in
            guard let id = doc["docID"] as? String else { return true }
            return seenDocIDs.insert(id).inserted
        }

        // ③ edinetCode でフィルタ（会社有報・訂正を分類。特定有価証券府令は除外）
        let annualDocs = allDocs.filter {
            $0["edinetCode"] as? String == edinetCode &&
            $0["docTypeCode"] as? String == Api.docTypeAnnualReport &&
            Api.isCompanyDisclosureOrdinance($0["ordinanceCode"] as? String) &&
            !($0["periodEnd"] as? String ?? "").isEmpty
        }
        let amendmentCandidates = allDocs.filter {
            $0["edinetCode"] as? String == edinetCode &&
            $0["docTypeCode"] as? String == Api.docTypeAmendment &&
            Api.isCompanyDisclosureOrdinance($0["ordinanceCode"] as? String)
        }

        // ④ periodEnd 降順ソート → 上位 analysisYears 件を選択し、メタ情報付与
        let sorted = annualDocs.sorted {
            ($0["periodEnd"] as? String ?? "") > ($1["periodEnd"] as? String ?? "")
        }
        var docs: [[String: Any]] = []
        for var doc in sorted.prefix(analysisYears) {
            guard let peDate = parseDateString(doc["periodEnd"] as? String) else { continue }
            let fyEndStr = formatDateString(peDate)
            let fiscalYear = parseDateString(doc["periodStart"] as? String)
                .map { utcCalendar.component(.year, from: $0) }
                ?? calculateFiscalYear(fyEnd: doc["periodEnd"] as? String)
            doc["edinet_fy_end"] = fyEndStr
            doc["fiscal_year"] = fiscalYear
            doc["period_type"] = "FY"
            docs.append(doc)
        }

        // ⑤ 訂正書類: parentDocID が選択済み有報に対応するものを付与。
        // 通期 financials の年次行には使わない（`financialsAnnualDocuments`）。high-water と
        // filings 表示、および同一 FY の訂正 130 overlay 選定のための索引エントリ。
        let fyMetaByID: [String: (fyEnd: String, fiscalYear: Int?)] = Dictionary(
            uniqueKeysWithValues: docs.compactMap { doc -> (String, (String, Int?))? in
                guard let id = doc["docID"] as? String else { return nil }
                return (id, (doc["edinet_fy_end"] as? String ?? "", doc["fiscal_year"] as? Int))
            }
        )
        for var amendment in amendmentCandidates {
            guard let parentID = amendment["parentDocID"] as? String,
                  let meta = fyMetaByID[parentID] else { continue }
            amendment["edinet_fy_end"] = meta.fyEnd
            if let fy = meta.fiscalYear { amendment["fiscal_year"] = fy }
            amendment["period_type"] = "FY"
            amendment["_is_amendment"] = true
            docs.append(amendment)
        }
        return docs
    }

    /// 指定銘柄の半期/2Q報告書を返す。
    /// annualDocs を渡すと build_document_index_for_code の再呼び出しを省ける。
    static func buildHalfYearDocumentIndexForCode(
        code: String,
        client: EdinetAPIClient,
        initialScanDays: Int = 365,
        analysisYears: Int = 5,
        prebuiltAnnualDocs: [[String: Any]]? = nil
    ) async -> [[String: Any]] {
        let allDocs: [[String: Any]]
        if let prebuild = prebuiltAnnualDocs {
            allDocs = prebuild
        } else {
            allDocs = await buildDocumentIndexForCode(
                code: code, client: client,
                initialScanDays: initialScanDays, analysisYears: analysisYears
            )
        }
        let annualOnly = allDocs.filter {
            $0["docTypeCode"] as? String == Api.docTypeAnnualReport &&
            ($0["_is_amendment"] as? Bool) != true
        }
        guard !annualOnly.isEmpty else { return [] }

        // 年度ごとの (period_start, fy_end) を収集
        var fyPeriods: [String: (start: Date, end: Date)] = [:]
        for doc in annualOnly {
            guard let fyEndDate = parseDateString(doc["edinet_fy_end"] as? String),
                  let fyStartDate = parseDateString(doc["periodStart"] as? String) else { continue }
            fyPeriods[formatDateString(fyEndDate)] = (fyStartDate, fyEndDate)
        }

        // 最新年度の翌年を追加（予測）
        if let newestFyEnd = fyPeriods.keys.max(),
           let (_, end) = fyPeriods[newestFyEnd] {
            let nextStart = addDays(end, 1)
            let nextEnd = addYearSafe(end, 1)
            fyPeriods[formatDateString(nextEnd)] = (nextStart, nextEnd)
        }

        var docs: [[String: Any]] = []
        for fyEndStr in fyPeriods.keys.sorted(by: >) {
            if docs.count >= analysisYears { break }
            let (periodStart, fyEnd) = fyPeriods[fyEndStr]!
            if let found = await findHalfReportForFy(
                code: code, periodStart: periodStart, fyEnd: fyEnd, client: client
            ) {
                docs.append(found)
            }
        }
        return docs
    }

    // MARK: - Private helpers

    private static func findMostRecentFiling(
        code: String,
        client: EdinetAPIClient,
        scanDays: Int
    ) async -> [String: Any]? {
        let code4 = String(code.prefix(4))
        let listedEdinet = await masterDataManager.edinetCode(forListedCode: code)
        let today = edinetToday()
        let scanStart = addDays(today, -(scanDays - 1))

        let docsByDate = await client.getDocumentsForDateRange(start: scanStart, end: today) { doc in
            matchesListedIssuer(doc, code4: code4, listedEdinetCode: listedEdinet)
        }
        for dateStr in docsByDate.keys.sorted(by: >) {
            for doc in (docsByDate[dateStr] ?? []) ?? [] {
                guard let docType = doc["docTypeCode"] as? String, seedDocTypes.contains(docType) else { continue }
                // 会社開示府令のみ（信託受益証券等の 120 で edinetCode を拾わない）
                guard Api.isCompanyDisclosureOrdinance(doc["ordinanceCode"] as? String) else { continue }
                guard let ec = doc["edinetCode"] as? String, !ec.isEmpty else { continue }
                return doc
            }
        }
        return nil
    }

    private static func findHalfReportForFy(
        code: String,
        periodStart: Date,
        fyEnd: Date,
        client: EdinetAPIClient
    ) async -> [String: Any]? {
        let code4 = String(code.prefix(4))
        let listedEdinet = await masterDataManager.edinetCode(forListedCode: code)
        let halfEnd = addDays(addMonthsSafe(periodStart, 6), -1)
        let fyEndStr = formatDateString(fyEnd)
        let halfEndStr = formatDateString(halfEnd)
        let periodStartStr = formatDateString(periodStart)
        let today = edinetToday()
        let searchStart = addDays(halfEnd, 1)
        let searchEnd = min(addDays(halfEnd, 90), today)
        guard searchStart <= searchEnd else { return nil }

        let docsByDate = await client.getDocumentsForDateRange(start: searchStart, end: searchEnd)
        var candidates: [[String: Any]] = []
        for dateStr in docsByDate.keys.sorted(by: >) {
            for doc in (docsByDate[dateStr] ?? []) ?? [] {
                guard matchesListedIssuer(doc, code4: code4, listedEdinetCode: listedEdinet) else { continue }
                guard let docType = doc["docTypeCode"] as? String,
                      halfYearDocTypes.contains(docType) else { continue }
                // 会社開示府令のみ（信託・投信の 160 を会社半期として採用しない）
                guard Api.isCompanyDisclosureOrdinance(doc["ordinanceCode"] as? String) else { continue }
                let desc = doc["docDescription"] as? String ?? ""
                guard !desc.contains("訂正") && !desc.contains("補正") else { continue }

                let docPeriodEnd = doc["periodEnd"] as? String ?? ""
                let docPeriodStart = doc["periodStart"] as? String ?? ""
                if docType == Api.docTypeHalfYearReport {
                    // 半期報告書: periodEnd は多くの場合通期期末だが、一部の企業では半期自体の
                    // 期末になっている（EDINET側の提出データによる揺らぎ）。両方を許容する。
                    if !docPeriodEnd.isEmpty && !docPeriodEnd.hasPrefix(fyEndStr)
                        && !docPeriodEnd.hasPrefix(halfEndStr) { continue }
                    if !docPeriodStart.isEmpty && !docPeriodStart.hasPrefix(periodStartStr) { continue }
                } else {
                    // 旧2Q四半期報告書: periodEnd は2Q末
                    if !docPeriodEnd.isEmpty && !docPeriodEnd.hasPrefix(halfEndStr) { continue }
                    // 概要に回次のない素の「四半期報告書」は、periodEnd が2Q末のものだけ採る。
                    if desc.contains("第2四半期") {
                    } else if !isSecondQuarterDescription(desc) || !docPeriodEnd.hasPrefix(halfEndStr) {
                        continue
                    }
                }
                candidates.append(doc)
            }
        }
        guard let found = candidates.max(by: {
            ($0["submitDateTime"] as? String ?? "") < ($1["submitDateTime"] as? String ?? "")
        }) else { return nil }

        var result = found
        result["edinet_fy_end"] = fyEndStr
        result["fiscal_year"] = utcCalendar.component(.year, from: periodStart)
        result["period_type"] = "2Q"
        result["edinet_period_start"] = periodStartStr
        result["edinet_period_end"] = halfEndStr
        return result
    }

    /// secCode 前方一致、または（`secCode` が空のときだけ）master の EDINETコード一致。
    /// 提出当日の一覧が `secCode` を欠いても、上場発行体の有報を seed にできる。
    /// 非空の別銘柄 `secCode` は EDINETコード一致でも拾わない。
    private static func matchesListedIssuer(
        _ doc: [String: Any], code4: String, listedEdinetCode: String?
    ) -> Bool {
        let sec = (doc["secCode"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if !code4.isEmpty, sec.hasPrefix(code4) { return true }
        guard sec.isEmpty else { return false }
        if let listedEdinetCode, !listedEdinetCode.isEmpty,
            (doc["edinetCode"] as? String) == listedEdinetCode
        {
            return true
        }
        return false
    }

    // MARK: - Date helpers
    // 日付処理は共有 `utcCalendar`（Utils/UTCCalendar.swift）を使う。
    // utcStartOfDay は Utils/UTCCalendar.swift の共有関数。

    private static func addDays(_ date: Date, _ days: Int) -> Date {
        utcCalendar.date(byAdding: .day, value: days, to: date)!
    }

    private static func addMonthsSafe(_ date: Date, _ months: Int) -> Date {
        utcCalendar.date(byAdding: .month, value: months, to: date)!
    }

    private static func addYearSafe(_ date: Date, _ years: Int) -> Date {
        utcCalendar.date(byAdding: .year, value: years, to: date)!
    }
}
