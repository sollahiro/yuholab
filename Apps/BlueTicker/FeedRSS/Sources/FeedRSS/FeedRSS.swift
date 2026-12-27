import Foundation

#if canImport(FoundationXML)
    import FoundationXML
#endif

/// Top feed の取得元。公開 RSS（`workers/feed-rss`。日次 19:15 JST に R2 へ生成）を読む。
/// HAPIS・トークン・オリジン・Neon を通らない。出すのは直近 2 週間の有報（120）・半期報告書（160）と、期間に関係ない直近 10 件
/// （RSS も有報と半期報告書だけで、14 日窓＋期間に関係ない直近 10 件）。
/// 銘柄コードは `<category domain="jp:sec_code">` から取る（タイトルから読まない）。
/// 社名はタイトルの「社名（コード） 書類種別」から、コードの括弧より前を取る。
enum FeedRSS {
    static let url = URL(string: "https://feed.yuholab.com/blue-ticker/edinet-filings.xml")!
    /// RSS の `Cache-Control: max-age=3600` に合わせる。前回の取得からこの間は再検証しない。
    static let revalidateInterval: TimeInterval = 60 * 60
    /// Top feed に出す書類種別。有報（120）と半期報告書（160）。RSS の `RSS_DOC_TYPES` と同じだが、他の種別が混ざっても出さない。
    static let topFeedDocTypes: Set<String> = ["120", "160"]
    /// Top feed の期間。今日（JST）を含む直近 14 暦日。RSS の `FEED_DAYS` と同じ。
    static let topFeedDays = 14
    /// 期間に関係なく必ず出す件数。閑散期に 2 週間の窓が数件しか無くても、この件数は並べる
    /// （RSS の `FEED_LATEST_MIN` と同じ 10 件）。
    static let topFeedMinimum = 10

    /// 解析した RSS から Top feed に出す行だけを残す。有報と半期報告書だけを RSS の新しい順のまま、
    /// 先頭 `topFeedMinimum` 件か、提出日が直近 `topFeedDays` 暦日（JST）の行。行は新しい順なので先頭からの連続区間になる。
    static func topFeed(_ items: [Item], now: Date = Date()) -> [Item] {
        let cutoff = topFeedCutoffDate(now: now)
        return items
            .filter { topFeedDocTypes.contains($0.docType) }
            .enumerated()
            .filter { index, item in index < topFeedMinimum || String(item.submittedAt.prefix(10)) >= cutoff }
            .map(\.element)
    }

    /// 窓の下限日（JST の `YYYY-MM-DD`、下限含む）。今日から `topFeedDays - 1` 日前。
    static func topFeedCutoffDate(now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let start = calendar.startOfDay(for: now)
        let cutoff = calendar.date(byAdding: .day, value: -(max(topFeedDays, 1) - 1), to: start) ?? start
        let parts = calendar.dateComponents([.year, .month, .day], from: cutoff)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    struct Item: Hashable, Identifiable, Sendable {
        var docId: String
        var code: String
        var name: String
        var docType: String
        var docTypeLabel: String
        /// JST の `YYYY-MM-DD HH:mm`（REST の `submitted_at` と同じ形）。`pubDate` が無ければ空。
        var submittedAt: String
        /// `<media:thumbnail url>`。アイコンの無い会社は `nil`。
        var iconURL: String?

        var id: String { docId }

        /// 半期報告書（160）以外は有報として扱う（Top feed に出るのは 120 と 160 だけ）。
        var reportKind: ReportKind { docType == "160" ? .half : .annual }
    }

    /// 画面で呼び分ける書類の種類。
    enum ReportKind: Equatable, Sendable {
        case annual
        case half

        /// レールの日付の前に付ける短い呼び名。
        var shortName: String { self == .annual ? "有報" : "半期" }
        /// 読み上げに使う呼び名。
        var fullName: String { self == .annual ? "有価証券報告書" : "半期報告書" }
    }

    /// その会社の未読のうち、いちばん新しい書類の種類。`items` は新しい順。未読が無ければ `nil`。
    static func unreadKind(code: String, in items: [Item], readDocIds: Set<String>) -> ReportKind? {
        items.first { $0.code == code && !readDocIds.contains($0.docId) }?.reportKind
    }

    /// 端末に保存する生の XML と検証子（`ETag` / `Last-Modified`）と取得時刻。
    struct Record: Codable, Equatable, Sendable {
        var xml: Data
        var etag: String?
        var lastModified: String?
        var fetchedAt: Date
    }

    enum Outcome: Equatable, Sendable {
        /// 304。保存済みの XML を使い続け、取得時刻（と届いた検証子）だけ進める。
        case notModified(Record)
        /// 200 で解析できた。保存を差し替えて画面を更新する。
        case replaced(Record, [Item])
        /// HTTP・解析の失敗。保存済みの分を出し続ける。
        case failed
    }

    /// 保存が無い、または前回の取得から `revalidateInterval` 以上経っていれば再検証する。
    /// 端末の時計が戻って取得時刻が未来になったときも再検証する。
    static func needsRevalidation(_ record: Record?, now: Date) -> Bool {
        guard let record else { return true }
        let age = now.timeIntervalSince(record.fetchedAt)
        return age < 0 || age >= revalidateInterval
    }

    /// 条件付き GET のヘッダ。保存が無ければ検証子を付けない（全件取得）。
    static func requestHeaders(for record: Record?) -> [String: String] {
        var headers = ["Accept": "application/rss+xml, application/xml;q=0.9, */*;q=0.1"]
        if let etag = record?.etag, !etag.isEmpty {
            headers["If-None-Match"] = etag
        }
        if let lastModified = record?.lastModified, !lastModified.isEmpty {
            headers["If-Modified-Since"] = lastModified
        }
        return headers
    }

    static func outcome(
        status: Int,
        etag: String?,
        lastModified: String?,
        body: Data,
        previous: Record?,
        now: Date
    ) -> Outcome {
        switch status {
        case 304:
            guard var record = previous else { return .failed }
            record.fetchedAt = now
            if let etag, !etag.isEmpty { record.etag = etag }
            if let lastModified, !lastModified.isEmpty { record.lastModified = lastModified }
            return .notModified(record)
        case 200..<300:
            guard let items = parse(body) else { return .failed }
            let record = Record(xml: body, etag: etag, lastModified: lastModified, fetchedAt: now)
            return .replaced(record, items)
        default:
            return .failed
        }
    }

    /// RSS 2.0 を解析する。XML として壊れている・`<rss>` でない・`</rss>` まで届いていなければ `nil`
    /// （途中で切れた本文で保存を差し替えない。Linux の `XMLParser` は途中切れでも成功を返す）。
    /// `guid`（doc_id）か `jp:sec_code` の無い item は飛ばす。
    static func parse(_ data: Data) -> [Item]? {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.closedRSS else { return nil }
        let dates = PubDateFormatter()
        return delegate.items.compactMap { raw in
            let docId = raw.guid.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = raw.secCode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !docId.isEmpty, !code.isEmpty else { return nil }
            let title = splitTitle(raw.title, code: code)
            let icon = raw.thumbnail?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Item(
                docId: docId,
                code: code,
                name: title.name,
                docType: raw.docType.trimmingCharacters(in: .whitespacesAndNewlines),
                docTypeLabel: title.label,
                submittedAt: dates.jstMinute(raw.pubDate) ?? "",
                iconURL: (icon?.isEmpty ?? true) ? nil : icon
            )
        }
    }

    /// 「社名（コード） 書類種別」を分ける。コードの括弧が無ければタイトル全体を社名とみなす。
    static func splitTitle(_ raw: String, code: String) -> (name: String, label: String) {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = title.range(of: "（\(code)）", options: .backwards) else {
            return (title, "")
        }
        let name = title[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let label = title[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? title : name, label)
    }

    /// `pubDate`（RFC 822。Worker は `+0900`）を JST の `YYYY-MM-DD HH:mm` にする。
    struct PubDateFormatter {
        private let input: DateFormatter
        private let output: DateFormatter

        init() {
            let posix = Locale(identifier: "en_US_POSIX")
            let jst = TimeZone(identifier: "Asia/Tokyo") ?? TimeZone(secondsFromGMT: 9 * 60 * 60)!
            input = DateFormatter()
            input.locale = posix
            input.calendar = Calendar(identifier: .gregorian)
            input.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
            output = DateFormatter()
            output.locale = posix
            output.calendar = Calendar(identifier: .gregorian)
            output.timeZone = jst
            output.dateFormat = "yyyy-MM-dd HH:mm"
        }

        func jstMinute(_ raw: String) -> String? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let date = input.date(from: trimmed) else { return nil }
            return output.string(from: date)
        }
    }

    private struct RawItem {
        var title = ""
        var guid = ""
        var pubDate = ""
        var docType = ""
        var secCode = ""
        var thumbnail: String?
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var items: [RawItem] = []
        var closedRSS = false
        private var openedRSS = false
        private var current: RawItem?
        private var field: String?
        private var text = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            if elementName == "rss" {
                openedRSS = true
                return
            }
            if elementName == "item" {
                current = RawItem()
                return
            }
            guard current != nil else { return }
            switch elementName {
            case "title", "guid", "pubDate":
                field = elementName
            case "category":
                switch attributeDict["domain"] {
                case "jp:sec_code": field = "sec_code"
                case "edinet:doc_type": field = "doc_type"
                default: field = nil
                }
            case "media:thumbnail":
                if let url = attributeDict["url"] {
                    current?.thumbnail = url
                }
                field = nil
            default:
                field = nil
            }
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard field != nil else { return }
            text += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if elementName == "rss" {
                closedRSS = openedRSS
                return
            }
            if elementName == "item" {
                if let current { items.append(current) }
                current = nil
                field = nil
                return
            }
            guard let name = field else { return }
            switch name {
            case "title": current?.title = text
            case "guid": current?.guid = text
            case "pubDate": current?.pubDate = text
            case "sec_code": current?.secCode = text
            case "doc_type": current?.docType = text
            default: break
            }
            field = nil
            text = ""
        }
    }
}
