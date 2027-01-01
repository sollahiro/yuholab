//
// 移植対象外:
// - test_file_lock_prints_wait_notice（time.sleep / monotonic のモックが前提で実時間依存になるため）

import Testing
import Foundation
import ZIPFoundation
@testable import BlueTickerCore

/// 指定エントリ数の最小 ZIP を生成する（ZIP 爆弾対策の上限検査テスト用）。
private func makeZipWithEntryCount(_ count: Int) throws -> Data {
    let fm = FileManager.default
    let workDir = try ServiceTestSupport.makeTempDir()
    defer { try? fm.removeItem(at: workDir) }
    let zipURL = workDir.appendingPathComponent("many.zip")
    let archive = try Archive(url: zipURL, accessMode: .create)
    // provider のオーバーロード（Int / Int64）のあいまいさを型注釈で解決する
    let provider: (Int, Int) throws -> Data = { _, _ in Data("x".utf8) }
    for i in 0..<count {
        try archive.addEntry(
            with: "f\(i).txt", type: .file, uncompressedSize: 1,
            provider: provider)
    }
    return try Data(contentsOf: zipURL)
}

@Suite final class EdinetCacheStoreTests {
    private let tmpDir: URL

    init() throws {
        tmpDir = try ServiceTestSupport.makeTempDir()
    }

    deinit {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeStore(
        searchEmptyTTLDays: Int = 1,
        searchHitTTLDays: Int = 30,
        searchPastTTLDays: Int = 3650,
        searchTodayTTLHours: Int = 4,
        maxXbrlBytes: Int64? = nil
    ) -> EdinetCacheStore {
        EdinetCacheStore(
            cacheDir: tmpDir,
            searchEmptyTTLDays: searchEmptyTTLDays,
            searchHitTTLDays: searchHitTTLDays,
            searchPastTTLDays: searchPastTTLDays,
            searchTodayTTLHours: searchTodayTTLHours,
            maxXbrlBytes: maxXbrlBytes
        )
    }

    private func searchCachePath(_ store: EdinetCacheStore, _ filename: String) -> URL {
        store.documentsByDateDir.appendingPathComponent(filename)
    }

    /// EDINET（JST）の今日。EDINET の日付ラベルは JST の暦日。
    private func todayStr() -> String {
        ServiceTestSupport.iso(ServiceTestSupport.edinetToday())
    }

    private func edinetDayStr(offset: Int) -> String {
        ServiceTestSupport.iso(ServiceTestSupport.addDays(ServiceTestSupport.edinetToday(), offset))
    }

    /// 日付ラベルの EDINET 日が締まる瞬間（翌日 0:00 JST = 当日 15:00 UTC）。
    private func jstClose(_ dateStr: String) -> Date {
        let day = ServiceTestSupport.utcCalendar.date(from: DateComponents(
            year: Int(dateStr.prefix(4))!, month: Int(dateStr.dropFirst(5).prefix(2))!,
            day: Int(dateStr.dropFirst(8).prefix(2))!))!
        return day.addingTimeInterval(15 * 3600)
    }

    // MARK: - 日別検索キャッシュ

    @Test func testLoadSearchCacheReturnsFreshEmptyResult() {
        let store = makeStore()
        let filename = store.searchCacheKey(todayStr())
        store.saveSearchCache(filename, data: [])

        #expect(store.loadSearchCache(filename)?.count == 0)
    }

    @Test func testSaveSearchCacheUsesCompactJSON() throws {
        let store = makeStore()
        let filename = store.searchCacheKey("2024-06-01")
        let documents: [[String: Any]] = [["docID": "S100TEST", "docTypeCode": "120"]]

        store.saveSearchCache(filename, data: documents)

        let content = try String(contentsOf: searchCachePath(store, filename), encoding: .utf8)
        #expect(!(content.contains("\n")))
        #expect(!(content.contains(": ")))
        let loaded = store.loadSearchCache(filename)
        #expect(loaded?.first?["docID"] as? String == "S100TEST")
        #expect(loaded?.first?["docTypeCode"] as? String == "120")
    }

    @Test func testLoadSearchCacheExpiresEmptyResultQuickly() throws {
        let store = makeStore()
        let filename = store.searchCacheKey(todayStr())
        store.saveSearchCache(filename, data: [])
        try ServiceTestSupport.age(searchCachePath(store, filename), days: 1)

        #expect(store.loadSearchCache(filename) == nil)
    }

    @Test func testLoadSearchCacheKeepsHitResultLongerThanEmptyResult() throws {
        let store = makeStore()
        // 当日分は searchTodayTTLHours、過去日は締め後書き込みの確定判定で別扱いになるため、
        // この日単位 TTL の比較（hit が empty より長持ちする）は今日より後の日付で検証する。
        let filename = store.searchCacheKey(edinetDayStr(offset: 1))
        store.saveSearchCache(filename, data: [["docID": "S100TEST", "docTypeCode": "120"]])
        try ServiceTestSupport.age(searchCachePath(store, filename), days: 1)

        #expect(store.loadSearchCache(filename)?.first?["docID"] as? String == "S100TEST")
    }

    @Test func testLoadSearchCacheExpiresTodayHitResultWithinSameDay() throws {
        // 実例: EDINET は当日の書類一覧を営業時間中随時更新するため、朝の sync 実行で
        // 得た非空結果が日単位 TTL（30日）のまま固定されると、同日午後に提出された
        // 書類が同日中の再実行（launchd 6時間間隔）で永久に取りこぼされる
        // （2026-06-29 提出の有報欠落）。当日分は時間単位 TTL で早く失効させる。
        let store = makeStore(searchTodayTTLHours: 4)
        let filename = store.searchCacheKey(todayStr())
        store.saveSearchCache(filename, data: [["docID": "S100TEST", "docTypeCode": "120"]])
        try ServiceTestSupport.setMtime(
            searchCachePath(store, filename), Date().addingTimeInterval(-5 * 3600))

        #expect(store.loadSearchCache(filename) == nil)
    }

    @Test func testLoadSearchCacheExpiresOldHitResult() throws {
        let store = makeStore()
        let filename = store.searchCacheKey(todayStr())
        store.saveSearchCache(filename, data: [["docID": "S100TEST"]])
        try ServiceTestSupport.age(searchCachePath(store, filename), days: 30)

        #expect(store.loadSearchCache(filename) == nil)
    }

    @Test func testLoadSearchCacheCanAllowExpiredResult() throws {
        let store = makeStore()
        let filename = store.searchCacheKey(todayStr())
        store.saveSearchCache(filename, data: [["docID": "S100TEST"]])
        try ServiceTestSupport.age(searchCachePath(store, filename), days: 30)

        let loaded = store.loadSearchCache(filename, allowExpired: true)
        #expect(loaded?.first?["docID"] as? String == "S100TEST")
    }

    @Test func testLoadSearchCacheRejectsNonListPayload() throws {
        let store = makeStore()
        let filename = store.searchCacheKey("2024-06-01")
        let path = searchCachePath(store, filename)
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(#"{"results":[]}"#.utf8).write(to: path)

        #expect(store.loadSearchCache(filename) == nil)
    }

    @Test func testLoadSearchCacheKeepsPastDateResultLonger() throws {
        let store = makeStore(searchPastTTLDays: 3650)
        let filename = store.searchCacheKey("2024-06-01")
        store.saveSearchCache(filename, data: [["docID": "S100TEST", "docTypeCode": "120"]])
        try ServiceTestSupport.age(searchCachePath(store, filename), days: 365)

        #expect(store.loadSearchCache(filename)?.first?["docID"] as? String == "S100TEST")
    }

    // MARK: - 同日スナップショット（過去日でも EDINET 日の締め前に書いた分は確定しない）

    @Test func testSameDaySnapshotOfPastDateIsExpired() throws {
        // 実例: search_2026-09-18.json が 2026-09-18 09:02 JST に 10 件で書かれ、過去日として
        // 3650 日確定扱いになり、同日に後から提出された有報が年次インデックスに入らなかった。
        let store = makeStore(searchPastTTLDays: 3650)
        let day = edinetDayStr(offset: -3)
        let filename = store.searchCacheKey(day)
        store.saveSearchCache(filename, data: [["docID": "S100MORNING", "docTypeCode": "120"]])
        // 当日 09:02 JST（締めの 14 時間 58 分前）に書いた同日スナップショット
        try ServiceTestSupport.setMtime(
            searchCachePath(store, filename), jstClose(day).addingTimeInterval(-(14 * 3600 + 58 * 60)))

        #expect(store.loadSearchCache(filename) == nil)  // 期限切れ → 呼び出し側が再取得する
        #expect(!store.isSearchCacheFinal(day))
        // 取得失敗時のフォールバック（allowExpired）では読める
        #expect(store.loadSearchCache(filename, allowExpired: true)?.first?["docID"] as? String == "S100MORNING")
    }

    @Test func testPastDateWrittenJustBeforeJSTCloseIsStillSnapshot() throws {
        // 当日 23:59 JST（14:59 UTC）に書いた分は締め（翌日 0:00 JST）前なので確定しない。
        let store = makeStore(searchPastTTLDays: 3650)
        let day = edinetDayStr(offset: -3)
        let filename = store.searchCacheKey(day)
        store.saveSearchCache(filename, data: [["docID": "S100LATE"]])
        try ServiceTestSupport.setMtime(searchCachePath(store, filename), jstClose(day).addingTimeInterval(-60))

        #expect(store.loadSearchCache(filename) == nil)
        #expect(!store.isSearchCacheFinal(day))
    }

    @Test func testPastDateWrittenAfterJSTCloseIsFinal() throws {
        // 翌日 0:00 JST 以降（UTC ではまだ同じ日付の 15:00 以降）に書いた分は確定版。
        let store = makeStore(searchPastTTLDays: 3650)
        let day = edinetDayStr(offset: -3)
        let filename = store.searchCacheKey(day)
        store.saveSearchCache(filename, data: [["docID": "S100FINAL"]])
        try ServiceTestSupport.setMtime(searchCachePath(store, filename), jstClose(day).addingTimeInterval(60))

        #expect(store.loadSearchCache(filename)?.first?["docID"] as? String == "S100FINAL")
        #expect(store.isSearchCacheFinal(day))
    }

    @Test func testTodayCacheIsNeverFinal() {
        let store = makeStore()
        let filename = store.searchCacheKey(todayStr())
        store.saveSearchCache(filename, data: [["docID": "S100TODAY"]])

        #expect(store.loadSearchCache(filename)?.first?["docID"] as? String == "S100TODAY")
        #expect(!store.isSearchCacheFinal(todayStr()))
    }

    @Test func testFinalityInJSTEarlyMorningWindow() throws {
        // JST 0:00〜8:59 は UTC ではまだ前日。UTC 判定だと前日分を「今日」と誤認していた窓。
        let store = makeStore()
        let utc = ServiceTestSupport.utcCalendar
        let filename = store.searchCacheKey("2026-09-18")
        store.saveSearchCache(filename, data: [["docID": "S100X"]])
        let now = utc.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 23, minute: 30))!  // 9/19 08:30 JST

        // 9/19 08:00 JST（= 9/18 23:00 UTC）に書いた 9/18 分: 締め後 → 確定
        try ServiceTestSupport.setMtime(
            searchCachePath(store, filename), utc.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 23))!)
        #expect(store.isSearchCacheFinal("2026-09-18", now: now))

        // 9/18 23:00 JST（= 14:00 UTC）に書いた 9/18 分: 締め前 → 未確定
        try ServiceTestSupport.setMtime(
            searchCachePath(store, filename), utc.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 14))!)
        #expect(!store.isSearchCacheFinal("2026-09-18", now: now))

        // 同じ窓で 9/19 分は JST の「今日」→ 確定しない
        #expect(!store.isSearchCacheFinal("2026-09-19", now: now))
    }

    @Test func testEdinetDayBoundaryIsJST() {
        let utc = ServiceTestSupport.utcCalendar
        // 2026-09-18 23:30 UTC = 2026-09-19 08:30 JST → EDINET の今日は 9/19
        let morningJST = utc.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 23, minute: 30))!
        #expect(ServiceTestSupport.iso(edinetToday(morningJST)) == "2026-09-19")
        // 2026-09-18 14:59 UTC = 23:59 JST → まだ 9/18
        let lateJST = utc.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 14, minute: 59))!
        #expect(ServiceTestSupport.iso(edinetToday(lateJST)) == "2026-09-18")
        // 9/18 の締めは 9/19 0:00 JST = 9/18 15:00 UTC
        let day = utc.date(from: DateComponents(year: 2026, month: 9, day: 18))!
        #expect(edinetDayClose(day) == utc.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 15))!)
    }

    // MARK: - 年次書類インデックス

    @Test func testDocumentIndexRoundtripRequiresVersionAndBuiltThrough() {
        let store = makeStore()
        let documents: [[String: Any]] = [["docID": "S100TEST", "docTypeCode": "120"]]
        store.saveDocumentIndex(2024, documents: documents, builtThrough: "2024-12-31")

        let loaded = store.loadDocumentIndex(2024, requiredThrough: "2024-06-30")
        #expect(loaded?.first?["docID"] as? String == "S100TEST")
        #expect(store.loadDocumentIndex(2024, requiredThrough: "2025-01-01") == nil)
    }

    @Test func testSaveDocumentIndexUsesCompactJSON() throws {
        let store = makeStore()
        let documents: [[String: Any]] = [["docID": "S100TEST", "docTypeCode": "120"]]

        store.saveDocumentIndex(2024, documents: documents, builtThrough: "2024-12-31")

        let path = store.documentIndexesDir.appendingPathComponent(store.documentIndexCacheKey(2024))
        let content = try String(contentsOf: path, encoding: .utf8)
        #expect(!(content.contains("\n")))
        #expect(!(content.contains(": ")))
        let loaded = store.loadDocumentIndex(2024, requiredThrough: "2024-06-30")
        #expect(loaded?.first?["docID"] as? String == "S100TEST")
    }

    @Test func testDocumentIndexCanAllowStaleBuiltThrough() {
        let store = makeStore()
        let documents: [[String: Any]] = [["docID": "S100TEST", "docTypeCode": "120"]]
        store.saveDocumentIndex(2024, documents: documents, builtThrough: "2024-06-30")

        let loaded = store.loadDocumentIndex(2024, requiredThrough: "2024-12-31", allowStale: true)
        #expect(loaded?.first?["docID"] as? String == "S100TEST")
    }

    // MARK: - XBRL 展開と容量上限

    @Test func testStoreXbrlZipEvictsOldestDirsWhenOverLimit() throws {
        let store = makeStore(maxXbrlBytes: 100)
        let zip = try ServiceTestSupport.makeXbrlZip(files: ["a.txt": "1234"])
        let baseTs = Date().addingTimeInterval(-100)

        _ = try store.storeXbrlZip("DOC1", content: zip)
        _ = try store.storeXbrlZip("DOC2", content: zip)
        _ = try store.storeXbrlZip("DOC3", content: zip)
        try ServiceTestSupport.setMtime(store.xbrlDir("DOC1"), baseTs)
        try ServiceTestSupport.setMtime(store.xbrlDir("DOC2"), baseTs.addingTimeInterval(1))
        try ServiceTestSupport.setMtime(store.xbrlDir("DOC3"), baseTs.addingTimeInterval(2))

        // Python テストは max_xbrl_bytes を途中で書き換えるが、
        // Swift 版はイミュータブルなので同じディレクトリを指す別インスタンスで代替する
        let smallStore = makeStore(maxXbrlBytes: 10)
        _ = try smallStore.storeXbrlZip("DOC4", content: zip)

        #expect(!(store.hasXbrlDir("DOC1")))
        #expect(!(store.hasXbrlDir("DOC2")))
        #expect(store.hasXbrlDir("DOC3"))
        #expect(store.hasXbrlDir("DOC4"))
    }

    @Test func testStoreXbrlZipKeepsDirsWhenWithinLimit() throws {
        let store = makeStore(maxXbrlBytes: 20)
        let zip = try ServiceTestSupport.makeXbrlZip(files: ["a.txt": "1234"])

        _ = try store.storeXbrlZip("DOC1", content: zip)
        _ = try store.storeXbrlZip("DOC2", content: zip)
        _ = try store.storeXbrlZip("DOC3", content: zip)

        #expect(store.hasXbrlDir("DOC1"))
        #expect(store.hasXbrlDir("DOC2"))
        #expect(store.hasXbrlDir("DOC3"))
    }

    @Test func testStoreXbrlZipDoesNotEvictWhenMaxXbrlBytesIsNil() throws {
        let store = makeStore(maxXbrlBytes: nil)
        let zip = try ServiceTestSupport.makeXbrlZip(files: ["a.txt": "1234"])

        _ = try store.storeXbrlZip("DOC1", content: zip)
        _ = try store.storeXbrlZip("DOC2", content: zip)
        _ = try store.storeXbrlZip("DOC3", content: zip)

        #expect(store.hasXbrlDir("DOC1"))
        #expect(store.hasXbrlDir("DOC2"))
        #expect(store.hasXbrlDir("DOC3"))
    }

    @Test func testStoreXbrlZipRejectsInvalidArchive() throws {
        let store = makeStore()

        #expect(throws: XbrlZipError.self) {
            _ = try store.storeXbrlZip("DOC_BAD", content: Data("not a zip".utf8))
        }
        // 展開失敗の残骸は残さない（キャッシュ汚染防止）
        #expect(!(store.hasXbrlDir("DOC_BAD")))
    }

    @Test func testStoreXbrlZipRejectsExcessiveEntryCount() throws {
        let store = makeStore()
        // エントリ数上限超過の ZIP は展開前に拒否する（ZIP 爆弾対策）
        let zip = try makeZipWithEntryCount(Api.xbrlZipMaxEntryCount + 1)

        #expect(throws: XbrlZipError.self) {
            _ = try store.storeXbrlZip("DOC_MANY", content: zip)
        }
        #expect(!(store.hasXbrlDir("DOC_MANY")))
    }

    @Test func testStoreXbrlZipRejectsOverlayManifestEntry() throws {
        let store = makeStore()
        let fm = FileManager.default
        let workDir = try ServiceTestSupport.makeTempDir()
        defer { try? fm.removeItem(at: workDir) }
        let zipURL = workDir.appendingPathComponent("evil.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        let provider: (Int, Int) throws -> Data = { _, _ in Data("/etc".utf8) }
        try archive.addEntry(
            with: "XBRL/\(xbrlOverlayManifestFileName)", type: .file, uncompressedSize: 4,
            provider: provider)
        let zip = try Data(contentsOf: zipURL)

        #expect(throws: XbrlZipError.self) {
            _ = try store.storeXbrlZip("DOC_EVIL", content: zip)
        }
        #expect(!(store.hasXbrlDir("DOC_EVIL")))
    }

    @Test func testHasXbrlDirRejectsEmptyDirectory() throws {
        let store = makeStore()
        let dir = store.xbrlDir("DOC_EMPTY")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 空ディレクトリ（展開失敗の残骸）はキャッシュヒットにしない
        #expect(!(store.hasXbrlDir("DOC_EMPTY")))
        #expect(!(store.cachedXbrlDocIDs().contains("DOC_EMPTY")))
    }

    @Test func testHasXbrlDirRejectsNonEmptyDirectoryWithoutExtractMarker() throws {
        let store = makeStore()
        let dir = store.xbrlDir("DOC_PARTIAL")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: dir.appendingPathComponent("a.txt"))

        // 展開途中の非空ディレクトリもキャッシュヒットにしない
        #expect(!(store.hasXbrlDir("DOC_PARTIAL")))
        #expect(!(store.cachedXbrlDocIDs().contains("DOC_PARTIAL")))
    }

    @Test func testCachedXbrlDocIDsListsNonEmptyDirsOnly() throws {
        let store = makeStore()
        let zip = try ServiceTestSupport.makeXbrlZip(files: ["a.txt": "1234"])
        _ = try store.storeXbrlZip("DOC1", content: zip)
        try FileManager.default.createDirectory(
            at: store.xbrlDir("DOC_EMPTY"), withIntermediateDirectories: true)

        #expect(store.cachedXbrlDocIDs() == Set(["DOC1"]))
    }

    @Test func testStoreXbrlZipLeavesNoDirectoryWhenContentIsNotZip() {
        let store = makeStore()
        let notZip = Data(#"{"StatusCode":401,"message":"invalid"}"#.utf8)

        #expect(throws: (any Error).self) {
            _ = try store.storeXbrlZip("DOC_BADZIP", content: notZip)
        }
        // 展開失敗時にディレクトリ自体を残さない（残すと以後のキャッシュが汚染される）。
        // hasXbrlDir は空ディレクトリも false にするため、dest の非存在を直接検証する。
        #expect(!(FileManager.default.fileExists(atPath: store.xbrlDir("DOC_BADZIP").path)))
    }

    @Test func testTouchXbrlDirUpdatesMtime() throws {
        let store = makeStore()
        let zip = try ServiceTestSupport.makeXbrlZip(files: ["a.txt": "1234"])
        _ = try store.storeXbrlZip("DOC1", content: zip)
        let dir = store.xbrlDir("DOC1")
        try ServiceTestSupport.setMtime(dir, Date().addingTimeInterval(-100))

        let before = try ServiceTestSupport.mtime(dir)
        store.touchXbrlDir("DOC1")
        let after = try ServiceTestSupport.mtime(dir)

        #expect(after > before)
    }

    // MARK: - ファイルロック

    @Test func testFileLockCreatesAndRemovesLockFile() async throws {
        let store = makeStore()
        let lockPath = store.locksDir.appendingPathComponent("documents_by_date_2024-06-24.lock")

        try await store.withFileLock("documents_by_date_2024-06-24") {
            #expect(FileManager.default.fileExists(atPath: lockPath.path))
        }

        #expect(!(FileManager.default.fileExists(atPath: lockPath.path)))
    }

    @Test func testFileLockRemovesStaleLock() async throws {
        let store = makeStore()
        try FileManager.default.createDirectory(at: store.locksDir, withIntermediateDirectories: true)
        let lockPath = store.locksDir.appendingPathComponent("document_index_2024.lock")
        try Data("stale".utf8).write(to: lockPath)
        // ステール閾値（Api.cacheLockStaleSeconds = 10 分）を超えた古いロック
        try ServiceTestSupport.setMtime(lockPath, Date().addingTimeInterval(-3600))

        try await store.withFileLock("document_index_2024") {
            #expect(FileManager.default.fileExists(atPath: lockPath.path))
        }

        #expect(!(FileManager.default.fileExists(atPath: lockPath.path)))
    }

    @Test func storeXbrlZipRejectsPathTraversalDocID() throws {
        let store = makeStore()
        let zip = try ServiceTestSupport.makeXbrlZip(files: ["a.txt": "x"])
        #expect(throws: XbrlZipError.self) {
            _ = try store.storeXbrlZip("../evil", content: zip)
        }
        #expect(!EdinetCacheStore.isValidDocID("../evil"))
        #expect(!EdinetCacheStore.isValidDocID("S100/LM4"))
        #expect(EdinetCacheStore.isValidDocID("S100LM4N"))
        #expect(!store.hasXbrlDir("../evil"))
        let escaped = tmpDir.deletingLastPathComponent().appendingPathComponent("evil_xbrl")
        #expect(!FileManager.default.fileExists(atPath: escaped.path))
    }
}

@Suite final class EdinetDocumentIndexRetentionTests {
    private let tmpDir: URL

    init() throws {
        tmpDir = try ServiceTestSupport.makeTempDir()
    }

    deinit {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func documentIDs(_ store: EdinetCacheStore, requiredThrough: String? = nil) -> [String]? {
        store.loadDocumentIndex(2024, requiredThrough: requiredThrough)?.compactMap { $0["docID"] as? String }
    }

    @Test func retainedIndexFollowsFileChanges() throws {
        let store = EdinetCacheStore(cacheDir: tmpDir, retainsDocumentIndexes: true)
        // 別プロセスの書き換えは、保持しない別のストアで再現する。
        let writer = EdinetCacheStore(cacheDir: tmpDir)
        writer.saveDocumentIndex(2024, documents: [["docID": "A"]], builtThrough: "2024-06-30")
        #expect(documentIDs(store) == ["A"])
        #expect(documentIDs(store) == ["A"])
        // 保持中でも built_through の鮮度判定は効く。
        #expect(documentIDs(store, requiredThrough: "2024-12-31") == nil)

        writer.saveDocumentIndex(2024, documents: [["docID": "A"], ["docID": "B"]], builtThrough: "2024-12-31")
        #expect(documentIDs(store, requiredThrough: "2024-12-31") == ["A", "B"])

        writer.clearDocumentIndex(2024)
        #expect(documentIDs(store) == nil)
    }

    @Test func dateRangeFilterMatchesIndexAndDailyPaths() async throws {
        let store = EdinetCacheStore(cacheDir: tmpDir, retainsDocumentIndexes: true)
        let client = EdinetAPIClient(apiKey: nil, cacheStore: store)
        let documents = ["KEEP", "DROP"].map {
            ["docID": $0, "_edinet_list_date": "2024-06-24"]
        }
        store.saveDocumentIndex(2024, documents: documents, builtThrough: "2024-12-31")
        store.saveSearchCache(store.searchCacheKey("2024-06-24"), data: documents)
        let day = try #require(ServiceTestSupport.utcCalendar.date(
            from: DateComponents(year: 2024, month: 6, day: 24)))

        for (end, useIndex) in [(ServiceTestSupport.addDays(day, 100), true), (day, false)] {
            let byDate = await client.getDocumentsForDateRange(start: day, end: end, useIndex: useIndex) {
                $0["docID"] as? String == "KEEP"
            }
            let found = (byDate["2024-06-24"] ?? nil)?.compactMap { $0["docID"] as? String }
            #expect(found == ["KEEP"])
        }
    }
}
