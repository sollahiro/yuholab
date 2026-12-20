// Feed Update の公開 JSON 組み立て（ネットワーク・DB 非依存）。
// 書類は `edinet_documents` 由来の正規化レコード。上場（5 桁 secCode 末尾 0。00000 は未割当）のみ載せる。

import Foundation

/// クエリ `limit` を [1, feedLimitMax] に閉じる。省略・0 以下は `defaultLimit`。
public func parseFeedLimit(_ raw: Int?, defaultLimit: Int = Api.feedLimitDefault) -> Int {
    guard let raw, raw > 0 else { return defaultLimit }
    return min(raw, Api.feedLimitMax)
}

/// filings の `max_years` を [1, filingsMaxYearsMax] に閉じる。省略・0 以下は既定。
public func parseFilingsMaxYears(_ raw: Int?) -> Int {
    guard let raw, raw > 0 else { return Api.filingsMaxYearsDefault }
    return min(raw, Api.filingsMaxYearsMax)
}

/// クエリ `days` を [1, feedDaysMax] に閉じる。省略・0 以下は `defaultDays`。
public func parseFeedDays(_ raw: Int?, defaultDays: Int = Api.feedUpdateDaysDefault) -> Int {
    guard let raw, raw > 0 else { return defaultDays }
    return min(raw, Api.feedDaysMax)
}

/// Feed Update の `days`。省略時は items を埋めるための長い窓。
public func parseFeedUpdateDays(_ raw: Int?) -> Int {
    parseFeedDays(raw, defaultDays: Api.feedUpdateDaysDefault)
}

/// 4 文字の銘柄コード（数字または英数字。例: 7203 / 477A）を大文字へ正規化する。それ以外は nil。
public func normalizedTickerCode(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count == 4 else { return nil }
    let upper = trimmed.uppercased()
    guard upper.unicodeScalars.allSatisfy({ tickerCodeScalars.contains($0) }) else {
        return nil
    }
    return upper
}

private let tickerCodeScalars = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")

/// クエリ `doc_type`（カンマ区切り）を許可種別へ正規化する。
/// 未知・空は落とし、残が無ければ既定（有報 120・半期 160）。順序は入力順（重複除去）。
public func parseFeedDocTypes(_ raw: String?) -> [String] {
    let parts = (raw ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    var seen = Set<String>()
    var types: [String] = []
    for part in parts where Api.feedAllowedDocTypes.contains(part) && seen.insert(part).inserted {
        types.append(part)
    }
    return types.isEmpty ? Api.feedDefaultDocTypes : types
}

/// UTC 暦日（YYYY-MM-DD）。`submit_date_time` の日付部分および Update の `date` に使う。
public func feedDateString(_ date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = DateFormat.hyphenated
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    return formatter.string(from: date)
}

/// 今日を含む UTC 暦日数の下限。`days=1` はその日、`days=7` は直近1週間。
public func feedInclusiveCutoffDateString(days: Int, now: Date = Date()) -> String {
    let todayStart = utcStartOfDay(now)
    let back = max(days, 1) - 1
    let cutoff = utcCalendar.date(byAdding: .day, value: -back, to: todayStart) ?? todayStart
    return feedDateString(cutoff)
}

/// `submit_date_time` の日付部分（YYYY-MM-DD）。短い値はそのまま。
public func feedSubmitDatePrefix(_ submitDateTime: String) -> String {
    if submitDateTime.count >= DateFormat.hyphenatedLength {
        return String(submitDateTime.prefix(DateFormat.hyphenatedLength))
    }
    return submitDateTime
}

/// UTC 暦日（YYYY-MM-DD）の翌日。`submit_date_time` の辞書順で「その日まで」を切る上限（含まない）。
/// 形式外は nil。
public func feedNextDateString(_ date: String) -> String? {
    let formatter = DateFormatter()
    formatter.dateFormat = DateFormat.hyphenated
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    guard date.count == DateFormat.hyphenatedLength, let parsed = formatter.date(from: date),
        let next = utcCalendar.date(byAdding: .day, value: 1, to: parsed)
    else { return nil }
    return feedDateString(next)
}

/// 上場の 4 桁コード。secCode が 5 桁かつ末尾 0 のときだけ。
/// `00000`（未割当・上場前プレースホルダ）は上場にしない。
public func listedTickerCode(fromSecCode secCode: String?) -> String? {
    guard let secCode, secCode.count == 5, secCode.hasSuffix("0") else { return nil }
    let code = String(secCode.dropLast())
    guard code.contains(where: { $0 != "0" }) else { return nil }
    return code
}

/// 書類の発行体 4 桁コード。secCode が上場形式ならそれを使い、空のときだけ
/// master の EDINETコード→5 桁証券コードで補う。`00000`（EDINET の未割当プレースホルダ。
/// 上場前に出した有報など）も空と同じに扱い、後から上場した発行体に寄せる。それ以外の
/// 非空で上場形式でない secCode（末尾 0 以外など）は従来どおり対象外（上書きしない）。
public func listedIssuerCode(
    secCode: String?,
    edinetCode: String?,
    listedSecCodeByEdinetCode: [String: String]
) -> String? {
    if let code = listedTickerCode(fromSecCode: secCode) { return code }
    let trimmedSec = secCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard trimmedSec.isEmpty || trimmedSec == "00000" else { return nil }
    let edinet = edinetCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !edinet.isEmpty else { return nil }
    return listedTickerCode(fromSecCode: listedSecCodeByEdinetCode[edinet])
}

/// Feed Update: 提出日時降順の書類ストリーム（1 行 = 1 書類）。
/// `records` は items 用（提出日時降順。同日過多ならその日の listed を全部含む）。
/// `total.day` / `total.week` は `dayTotal` / `weekTotal` があればそれを使い、
/// なければ `records` から数える（単体テスト用）。
/// `items` はクエリ `days` 窓を新しい暦日から埋め、同日が `limit` を超えるとその日から安定サンプリングする。
public func assembleFeedUpdates(
    from records: [EdinetDocumentRecord], limit: Int, days: Int, docTypes: [String],
    now: Date = Date(), dayTotal: Int? = nil, weekTotal: Int? = nil
) -> [String: Any] {
    let today = feedDateString(now)
    let itemsCutoff = feedInclusiveCutoffDateString(days: days, now: now)
    let weekCutoff = feedInclusiveCutoffDateString(days: Api.feedUpdateWeekDays, now: now)
    var rows: [FeedUpdateRow] = []
    var countedDay = 0
    var countedWeek = 0
    for record in records {
        guard let item = feedFilingItem(from: record) else { continue }
        let submitted = record.submitDateTime
        let date = feedSubmitDatePrefix(submitted)
        if date == today { countedDay += 1 }
        if submitted >= weekCutoff { countedWeek += 1 }
        if submitted >= itemsCutoff {
            rows.append(
                FeedUpdateRow(docID: record.docID, submitted: submitted, date: date, item: item))
        }
    }
    return [
        "schema_version": Api.feedSchemaVersion,
        "date": today,
        "days": days,
        "total": [
            "day": dayTotal ?? countedDay,
            "week": weekTotal ?? countedWeek,
        ] as [String: Any],
        "doc_types": docTypes,
        "items": feedSelectItems(rows, limit: limit, seed: today),
    ]
}

struct FeedUpdateRow {
    let docID: String
    let submitted: String
    let date: String
    let item: [String: Any]
}

/// 新しい暦日から `limit` 件埋める。1 日の件数が残り枠を超えるときは seed 付きで選ぶ。
func feedSelectItems(_ rows: [FeedUpdateRow], limit: Int, seed: String) -> [[String: Any]] {
    guard limit > 0 else { return [] }
    var groups: [(date: String, rows: [FeedUpdateRow])] = []
    for row in rows {
        if groups.last?.date == row.date {
            var last = groups.removeLast()
            last.rows.append(row)
            groups.append(last)
        } else {
            groups.append((row.date, [row]))
        }
    }
    var picked: [FeedUpdateRow] = []
    var remaining = limit
    for group in groups {
        if remaining <= 0 { break }
        if group.rows.count <= remaining {
            picked.append(contentsOf: group.rows)
            remaining -= group.rows.count
            continue
        }
        let chosen = Set(feedSampleIDs(group.rows.map(\.docID), count: remaining, seed: seed))
        picked.append(
            contentsOf: group.rows.filter { chosen.contains($0.docID) }
                .sorted { $0.submitted > $1.submitted })
        remaining = 0
    }
    return picked.map(\.item)
}

/// 同日過多の安定サンプル。seed（通常は集計 UTC 暦日）が同じなら同じ docID 集合。
func feedSampleIDs(_ ids: [String], count: Int, seed: String) -> [String] {
    guard count > 0 else { return [] }
    guard ids.count > count else { return ids }
    let ranked = ids.sorted { a, b in
        let ha = feedStableHash(seed + "\0" + a)
        let hb = feedStableHash(seed + "\0" + b)
        if ha != hb { return ha < hb }
        return a < b
    }
    return Array(ranked.prefix(count))
}

func feedStableHash(_ text: String) -> UInt64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 1_099_511_628_211
    }
    return hash
}

/// 1 書類の公開フィード行。非上場・会社開示府令以外は nil。filings 1 件に code / name を足した形。
func feedFilingItem(from record: EdinetDocumentRecord) -> [String: Any]? {
    guard Api.isCompanyDisclosureOrdinance(record.ordinanceCode) else { return nil }
    guard let code = listedTickerCode(fromSecCode: record.secCode) else { return nil }
    var item = filingDict(
        docID: record.docID,
        docType: record.docTypeCode ?? "",
        rawFyEnd: record.periodEnd ?? "",
        submitAt: record.submitDateTime,
        docDescription: record.docDescription ?? "")
    item["code"] = code
    item["name"] = displayFilerName(record.filerName)
    return item
}
