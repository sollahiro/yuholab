import Foundation
import ZIPFoundation

// MARK: - EdinetCacheStore

/// EDINET の日別検索結果と XBRL 展開ディレクトリをローカルで管理する。
final class EdinetCacheStore: Sendable {
    let cacheDir: URL
    let documentsByDateDir: URL
    let documentIndexesDir: URL
    let xbrlRootDir: URL
    let locksDir: URL

    private let searchEmptyTTLDays: Int
    private let searchHitTTLDays: Int
    private let searchPastTTLDays: Int
    private let searchTodayTTLHours: Int
    private let maxXbrlBytes: Int64?
    /// 非 nil なら、解析した年次書類インデックスをファイルが変わるまで持ち回る。
    private let documentIndexMemo: DocumentIndexMemo?

    /// `retainsDocumentIndexes` は全社を続けて処理する取り込み用。1社ごとに年次インデックス
    /// （1年分で数十MB超）を読み直さない代わりに、解析結果をプロセスが終わるまで保持する。
    init(
        cacheDir: URL,
        searchEmptyTTLDays: Int = Api.searchEmptyTTLDays,
        searchHitTTLDays: Int = Api.searchHitTTLDays,
        searchPastTTLDays: Int = Api.searchPastTTLDays,
        searchTodayTTLHours: Int = Api.searchTodayTTLHours,
        maxXbrlBytes: Int64? = Api.xbrlMaxBytes,
        retainsDocumentIndexes: Bool = false
    ) {
        self.documentIndexMemo = retainsDocumentIndexes ? DocumentIndexMemo() : nil
        self.cacheDir = cacheDir
        self.documentsByDateDir = cacheDir.appendingPathComponent("documents_by_date", isDirectory: true)
        self.documentIndexesDir = cacheDir.appendingPathComponent("document_indexes", isDirectory: true)
        self.xbrlRootDir = cacheDir.appendingPathComponent("xbrl", isDirectory: true)
        self.locksDir = cacheDir.appendingPathComponent("locks", isDirectory: true)
        self.searchEmptyTTLDays = searchEmptyTTLDays
        self.searchHitTTLDays = searchHitTTLDays
        self.searchPastTTLDays = searchPastTTLDays
        self.searchTodayTTLHours = searchTodayTTLHours
        self.maxXbrlBytes = maxXbrlBytes
    }

    // MARK: - 日別検索キャッシュ

    func searchCacheKey(_ dateStr: String) -> String { "search_\(dateStr).json" }

    func loadSearchCache(_ filename: String, allowExpired: Bool = false) -> [[String: Any]]? {
        let path = documentsByDateDir.appendingPathComponent(filename)
        guard fm.fileExists(atPath: path.path),
              let data = try? Data(contentsOf: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        if !allowExpired && isSearchCacheExpired(path, hasResults: !obj.isEmpty) { return nil }
        return obj
    }

    /// その日の日次検索キャッシュが確定版か（EDINET 日が締まった後＝翌日 0:00 JST 以降に書かれた過去日分）。
    /// 年次インデックスの `built_through` は確定版の日だけを越えて進める（取得失敗時の期限切れ
    /// フォールバックで同日スナップショットが返っても、その日を確定扱いにしない）。
    func isSearchCacheFinal(_ dateStr: String, now: Date = Date()) -> Bool {
        guard let date = parseDateString(dateStr), date < edinetToday(now) else { return false }
        let path = documentsByDateDir.appendingPathComponent(searchCacheKey(dateStr))
        guard let mtime = (try? fm.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date
        else { return false }
        return mtime >= edinetDayClose(date)
    }

    func saveSearchCache(_ filename: String, data: [[String: Any]]) {
        let path = documentsByDateDir.appendingPathComponent(filename)
        try? fm.createDirectory(at: documentsByDateDir, withIntermediateDirectories: true)
        guard let encoded = try? JSONSerialization.data(withJSONObject: data) else { return }
        try? encoded.write(to: path, options: .atomic)
    }

    // MARK: - 年次書類インデックス

    func documentIndexCacheKey(_ year: Int) -> String { "doc_index_\(year).json" }

    func loadDocumentIndex(_ year: Int, requiredThrough: String? = nil, allowStale: Bool = false) -> [[String: Any]]? {
        guard let info = loadDocumentIndexInfo(year, requiredThrough: requiredThrough, allowStale: allowStale)
        else { return nil }
        return info["documents"] as? [[String: Any]]
    }

    func loadDocumentIndexInfo(_ year: Int, requiredThrough: String? = nil, allowStale: Bool = false) -> [String: Any]? {
        let file = documentIndexesDir.appendingPathComponent(documentIndexCacheKey(year))
        guard let payload = documentIndexPayload(year, file: file) else { return nil }
        if !allowStale, let req = requiredThrough {
            guard let built = payload["built_through"] as? String, built >= req else { return nil }
        }
        return payload
    }

    /// 版と年を確かめた年次インデックス（`_cache_version` は除く）。保持中でファイルが同じなら読み直さない。
    private func documentIndexPayload(_ year: Int, file: URL) -> [String: Any]? {
        let stamp = documentIndexMemo == nil ? nil : DocumentIndexMemo.Stamp(path: file.path)
        if let stamp, let memo = documentIndexMemo?.payload(year: year, stamp: stamp) { return memo }
        guard fm.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              var payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        guard (payload["_cache_version"] as? String) == Api.documentIndexVersion,
              (payload["year"] as? Int) == year,
              let documents = payload["documents"] as? [[String: Any]]
        else { return nil }
        payload["_cache_version"] = nil
        // 変換済みの配列で持ち、取り出すたびの型変換を避ける。
        payload["documents"] = documents
        if let stamp { documentIndexMemo?.store(payload, year: year, stamp: stamp) }
        return payload
    }

    func saveDocumentIndex(_ year: Int, documents: [[String: Any]], builtThrough: String) {
        let path = documentIndexesDir.appendingPathComponent(documentIndexCacheKey(year))
        try? fm.createDirectory(at: documentIndexesDir, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "_cache_version": Api.documentIndexVersion,
            "year": year,
            "built_through": builtThrough,
            "documents": documents,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? encoded.write(to: path, options: .atomic)
    }

    func clearDocumentIndex(_ year: Int) {
        let path = documentIndexesDir.appendingPathComponent(documentIndexCacheKey(year))
        try? fm.removeItem(at: path)
    }

    // MARK: - XBRL

    /// EDINET の docID（例: `S100LM4N`）は英数字。テスト用の `_` / `-` も許容し、
    /// `/` `.` 等のパス構成文字は拒否する。
    static func isValidDocID(_ docID: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return !docID.isEmpty && docID.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    func xbrlDir(_ docID: String, saveDir: URL? = nil) -> URL {
        let root = saveDir ?? xbrlRootDir
        let safe = Self.isValidDocID(docID) ? docID : "_"
        return root.appendingPathComponent("\(safe)_xbrl", isDirectory: true)
    }

    /// 展開完了後にのみ書き込む。並列テスト／プロセスが ZIP 展開途中の
    /// 非空ディレクトリを「取得済み」と誤判定する race を防ぐ。
    static let xbrlExtractCompleteMarker = ".extract_complete"

    func hasXbrlDir(_ docID: String, saveDir: URL? = nil) -> Bool {
        let dest = xbrlDir(docID, saveDir: saveDir)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dest.path, isDirectory: &isDir), isDir.boolValue else { return false }
        // 空ディレクトリはキャッシュヒットとみなさない。展開失敗（非 ZIP の混入等）で残った
        // 空ディレクトリを「取得済み」と誤判定すると、再取得されず facts=0 で永続的に失敗するため。
        // 展開途中の非空ディレクトリも同様に除外する（完了マーカーの有無で判定）。
        return fm.fileExists(atPath: dest.appendingPathComponent(Self.xbrlExtractCompleteMarker).path)
    }

    /// 展開済み XBRL ディレクトリがある docID の集合。内訳取り込みの処理順で
    /// 「既にダウンロード済みの書類」を先に回すために使う（EDINET 再取得を減らす）。
    func cachedXbrlDocIDs() -> Set<String> {
        let suffix = "_xbrl"
        let names = (try? fm.contentsOfDirectory(atPath: xbrlRootDir.path)) ?? []
        var ids: Set<String> = []
        for name in names where name.hasSuffix(suffix) {
            let docID = String(name.dropLast(suffix.count))
            if !docID.isEmpty, hasXbrlDir(docID) { ids.insert(docID) }
        }
        return ids
    }

    func touchXbrlDir(_ docID: String, saveDir: URL? = nil) {
        let dest = xbrlDir(docID, saveDir: saveDir)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
    }

    func storeXbrlZip(_ docID: String, content: Data, saveDir: URL? = nil) throws -> URL {
        guard Self.isValidDocID(docID) else { throw XbrlZipError.invalidDocID }
        let root = saveDir ?? xbrlRootDir
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let dest = xbrlDir(docID, saveDir: root)
        // 一時名で書き・展開してから rename で公開する。同じ docID を並行に保存しても
        // ZIP や展開途中のディレクトリを互いに踏まない（dest は常に完成品か不在）。
        let token = UUID().uuidString
        let zipPath = root.appendingPathComponent(".\(docID).\(token).zip")
        let staging = root.appendingPathComponent(".\(docID).\(token).partial", isDirectory: true)
        try content.write(to: zipPath)
        defer {
            try? fm.removeItem(at: zipPath)
            try? fm.removeItem(at: staging)
        }
        try extractZip(at: zipPath, to: staging)
        try Data().write(to: staging.appendingPathComponent(Self.xbrlExtractCompleteMarker))
        if hasXbrlDir(docID, saveDir: root) {
            // 先に別の保存が完了していればそれを使う。
            return dest
        }
        // 完了マーカーの無い残骸（旧方式の展開途中・失敗跡）は置き換える。
        try? fm.removeItem(at: dest)
        do {
            try fm.moveItem(at: staging, to: dest)
        } catch {
            if hasXbrlDir(docID, saveDir: root) { return dest }
            throw error
        }
        evictXbrlIfNeeded(root: root)
        return dest
    }

    // MARK: - ファイルロック（マルチプロセス間）
    // Task.sleep でポーリングするため async。
    // クロージャも async にすることで EdinetAPIClient 側が
    // ロック保持中にセマフォ取得・API 呼び出しを行える。

    func withFileLock<T>(_ name: String, work: @Sendable () async throws -> T) async throws -> sending T {
        let safe = String(name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : Character("_") })
        let lockPath = locksDir.appendingPathComponent("\(safe).lock")
        try? fm.createDirectory(at: locksDir, withIntermediateDirectories: true)

        let start = Date()
        var noticeShown = false

        // 非同期ポーリングでロック取得
        while true {
            let acquired: Bool = {
                guard let fd = try? lockPath.path.withCString({ ptr -> Int32 in
                    let fd = open(ptr, O_CREAT | O_EXCL | O_WRONLY, 0o644)
                    if fd < 0 { throw LockError.busy }
                    return fd
                }) else { return false }
                let payload = "pid=\(ProcessInfo.processInfo.processIdentifier)\n"
                _ = payload.withCString { write(fd, $0, strlen($0)) }
                close(fd)
                return true
            }()

            if acquired { break }

            // ステールロック（プロセスがクラッシュして残ったもの）を rename で除去して即リトライ
            // moveItem は原子的なため、同時に除去しようとしたプロセスの一方のみ成功する（TOCTOU 回避）
            if let mtime = (try? fm.attributesOfItem(atPath: lockPath.path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(mtime) >= Api.cacheLockStaleSeconds {
                let stalePath = locksDir.appendingPathComponent(
                    "\(safe).stale.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)")
                if (try? fm.moveItem(at: lockPath, to: stalePath)) != nil {
                    try? fm.removeItem(at: stalePath)
                }
                continue
            }

            let elapsed = Date().timeIntervalSince(start)
            if !noticeShown && elapsed >= Api.cacheLockNoticeSeconds {
                printError("EDINETキャッシュを準備中です。別のblue-tickerプロセスの完了を待っています...\n")
                noticeShown = true
            }
            if elapsed >= Api.cacheLockTimeoutSeconds {
                throw LockError.timeout(name)
            }
            try await Task.sleep(nanoseconds: UInt64(Api.cacheLockPollSeconds * 1_000_000_000))
        }

        if noticeShown {
            printError("EDINETキャッシュの準備が完了しました。処理を続行します。\n")
        }
        defer { try? fm.removeItem(at: lockPath) }
        return try await work()
    }

    // MARK: - Private helpers

    private var fm: FileManager { .default }

    private func isSearchCacheExpired(_ path: URL, hasResults: Bool, now: Date = Date()) -> Bool {
        guard let mtime = (try? fm.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date
        else { return true }
        let stem = path.deletingPathExtension().lastPathComponent
        let datePart = stem.hasPrefix("search_") ? String(stem.dropFirst("search_".count)) : stem
        if let date = parseDateString(datePart) {
            let today = edinetToday(now)
            // 当日分は EDINET が営業時間中随時更新するため、日単位 TTL（暦日境界でしか経過を
            // 検知できない）では同日内の複数回 sync 実行で再取得されない。時間単位で区切る。
            if date == today {
                return elapsedHoursUTC(since: mtime, now: now) >= Double(searchTodayTTLHours)
            }
            // 過去日でも、その EDINET 日が締まる前（翌日 0:00 JST 前）に書いた分は同日スナップショット。
            // 長期 TTL で確定扱いにすると、その後に提出された書類が永久に欠落する
            // （実例: 2026-09-18 09:02 JST 書き込みの 10 件で確定し、同日の有報が年次インデックスに入らなかった）。
            if date < today && mtime < edinetDayClose(date) { return true }
        }
        let ttl = searchCacheTTL(datePart, hasResults: hasResults, now: now)
        return elapsedDaysUTC(since: mtime, now: now) >= ttl
    }

    private func searchCacheTTL(_ datePart: String, hasResults: Bool, now: Date) -> Int {
        if let date = parseDateString(datePart), date < edinetToday(now) {
            return searchPastTTLDays
        }
        return hasResults ? searchHitTTLDays : searchEmptyTTLDays
    }

    private func extractZip(at zipURL: URL, to destURL: URL) throws {
        // ZIPFoundation を使う
        try fm.createDirectory(at: destURL, withIntermediateDirectories: true)
        // ZIP 爆弾対策（非圧縮サイズ・エントリ数の上限）は展開前に自前で検査する。
        // パストラバーサル防止チェックは ZIPFoundation が行う。
        try validateZipSafety(at: zipURL)
        try fm.unzipItem(at: zipURL, to: destURL)
        // 予約ファイル名の内部マニフェストは提出物に由来させない（検査で拒否済みだが多重防御）。
        try? fm.removeItem(at: destURL.appendingPathComponent(xbrlOverlayManifestFileName))
    }

    /// 展開前にエントリ数・非圧縮サイズ合計が上限内か検査する。超過時は `XbrlZipError.tooLarge`。
    private func validateZipSafety(at zipURL: URL) throws {
        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read)
        } catch {
            throw XbrlZipError.invalidArchive
        }
        var totalBytes: Int64 = 0
        var entryCount = 0
        for entry in archive {
            entryCount += 1
            totalBytes += Int64(entry.uncompressedSize)
            // XBRL 提出物にシンボリックリンクは不要。展開先外への参照に使われ得るので拒否する。
            if entry.type == .symlink { throw XbrlZipError.unsafeEntry(path: entry.path) }
            // 内部の訂正 overlay マニフェストと同名のエントリは、任意パスを解析対象にできるため拒否する。
            if (entry.path as NSString).lastPathComponent == xbrlOverlayManifestFileName {
                throw XbrlZipError.unsafeEntry(path: entry.path)
            }
            if entryCount > Api.xbrlZipMaxEntryCount || totalBytes > Api.xbrlZipMaxUncompressedBytes {
                throw XbrlZipError.tooLarge(entries: entryCount, uncompressedBytes: totalBytes)
            }
        }
    }

    private func evictXbrlIfNeeded(root: URL) {
        guard let maxBytes = maxXbrlBytes else { return }
        guard let dirs = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }
        let xbrlDirs = dirs
            .filter { $0.lastPathComponent.hasSuffix("_xbrl") }
            .sorted {
                let m0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let m1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return m0 < m1
            }
        var total = xbrlDirs.reduce(Int64(0)) { $0 + directorySize($1) }
        for dir in xbrlDirs {
            if total <= maxBytes { break }
            let size = directorySize(dir)
            try? fm.removeItem(at: dir)
            total -= size
        }
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return enumerator.compactMap { $0 as? URL }
            .compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
            .reduce(Int64(0)) { $0 + Int64($1) }
    }
}

enum LockError: Error {
    case busy
    case timeout(String)
}

/// XBRL ZIP の安全性検査エラー（展開前の事前チェック。ZIP 爆弾対策）。
enum XbrlZipError: Error, Equatable {
    /// ZIP として開けない（中央ディレクトリが読めない等）。
    case invalidArchive
    /// エントリ数または非圧縮サイズ合計が上限超過。
    case tooLarge(entries: Int, uncompressedBytes: Int64)
    /// docID がパス構成に使えない文字を含む。
    case invalidDocID
    /// シンボリックリンクや内部予約ファイル名など、展開してはならないエントリを含む。
    case unsafeEntry(path: String)
}

/// 解析済みの年次書類インデックスを年ごとに1つ持つ。ファイルが置き換わったら使わない。
private final class DocumentIndexMemo: @unchecked Sendable {
    struct Stamp: Equatable {
        let modified: Date
        let size: Int
        let fileNumber: Int

        init?(path: String) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? Int,
                  let fileNumber = attributes[.systemFileNumber] as? Int
            else { return nil }
            self.modified = modified
            self.size = size
            self.fileNumber = fileNumber
        }
    }

    private let lock = NSLock()
    private var entries: [Int: (stamp: Stamp, payload: [String: Any])] = [:]

    func payload(year: Int, stamp: Stamp) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[year], entry.stamp == stamp else { return nil }
        return entry.payload
    }

    func store(_ payload: [String: Any], year: Int, stamp: Stamp) {
        lock.lock()
        defer { lock.unlock() }
        entries[year] = (stamp, payload)
    }
}
