import Foundation

struct ResponseCacheRecord: Codable {
    var savedAt: Date
    var data: Data
}

/// 解析 REST（概要・分解・Overview）の端末キャッシュ。
/// 有報は年次なので短時間の再取得を避ける。ウォッチリスト銘柄も含め、全銘柄 6 時間で取り直す
/// （長く持つと再取り込みの修正が届かない）。取り直しに失敗したときだけ、7 日以内の古い応答を返す。
/// iOS は `BlueTickerCore` をリンクしないため、サーバー側の `CacheManager` は使わない。
/// メモリは `memoryLimit` 件まで（参照の古い順に退避）。ディスクは最長 TTL を超えた
/// ファイルを起動時に sweep する。
actor ResponseCache {
    static let shared = ResponseCache()

    /// 解析応答の有効期間。全銘柄 6 時間。
    static let analysisTTL: TimeInterval = 6 * 60 * 60
    /// 取り直しに失敗したときに返してよい古い応答の上限。7 日。ディスク上の最長保持期間でもある（sweep の基準）。
    static let staleFallbackLimit: TimeInterval = 7 * 24 * 60 * 60
    /// メモリキャッシュの保持件数上限。超過分は参照の古いものからメモリのみ退避する。
    static let memoryLimit = 200
    /// ディスクの置き場所の版。応答の単位・形が変わったら上げ、旧版のディレクトリは起動時に捨てる。
    /// v2（2026-10-29）: financials / waterfall の金額が百万円から円になった（#564）。v1 の百万円応答を
    /// 円として読むと「1.4 百万円」のように桁が 6 つずれるので、v1 は読まない。
    static let formatVersion = 2

    private var memory: [String: ResponseCacheRecord] = [:]
    /// 参照順のキー列（末尾が直近。`memory` と同じキー集合を保つ）。
    private var order: [String] = []
    private let directory: URL
    private let fileDecoder: JSONDecoder
    private let fileEncoder: JSONEncoder

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let root = caches.appendingPathComponent("blt-analysis", isDirectory: true)
            self.directory = root.appendingPathComponent("v\(Self.formatVersion)", isDirectory: true)
            Self.removeOldVersions(in: root)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        fileDecoder = decoder
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        fileEncoder = encoder
        // 最長 TTL を超えたキャッシュは二度とヒットしないので起動時に捨てる（完了は待たない）。
        Task { await self.purgeExpired(maxAge: Self.staleFallbackLimit) }
    }

    static func key(for url: URL) -> String {
        let scheme = url.scheme ?? "unknown"
        let host = url.host ?? "local"
        let port = url.port.map { "_\($0)" } ?? ""
        let path = url.path.replacingOccurrences(of: "/", with: "_")
        let query = url.query.map { "_\($0)" } ?? ""
        return sanitize("\(scheme)_\(host)\(port)\(path)\(query)")
    }

    func load(key: String, maxAge: TimeInterval?) -> Data? {
        guard let record = record(for: key) else { return nil }
        if let maxAge, Date().timeIntervalSince(record.savedAt) > maxAge {
            return nil
        }
        return record.data
    }

    func store(key: String, data: Data, savedAt: Date = Date()) {
        let record = ResponseCacheRecord(savedAt: savedAt, data: data)
        memory[key] = record
        touch(key)
        evictMemoryIfNeeded()
        persist(key: key, record: record)
    }

    func remove(key: String) {
        memory.removeValue(forKey: key)
        order.removeAll { $0 == key }
        try? FileManager.default.removeItem(at: fileURL(for: key))
    }

    /// キー（`key(for:)` の形）に `fragment` を含む応答を「古い」扱いにする（消さない）。
    /// 会社ごとの手動更新で、その会社の応答を取り直させるために使う。TTL は切れるので次の取得は通信するが、
    /// 通信に失敗したときは、消さずに残した応答を（`staleFallbackLimit` まで）返せる。
    func markStale(containing fragment: String) {
        let staleDate = Date().addingTimeInterval(-(Self.analysisTTL + 1))
        for (key, record) in memory where key.contains(fragment) && record.savedAt > staleDate {
            memory[key] = ResponseCacheRecord(savedAt: staleDate, data: record.data)
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            let key = String(name.dropLast(".json".count))
            guard key.contains(fragment) else { continue }
            let url = fileURL(for: key)
            guard let raw = try? Data(contentsOf: url),
                let record = try? fileDecoder.decode(ResponseCacheRecord.self, from: raw),
                record.savedAt > staleDate
            else { continue }
            persist(key: key, record: ResponseCacheRecord(savedAt: staleDate, data: record.data))
        }
    }

    /// `maxAge` を超えたディスクキャッシュを削除し、メモリ上の該当レコードも落とす。
    /// デコード不能なファイルは復元できないため削除対象に含める。
    func purgeExpired(maxAge: TimeInterval) {
        let now = Date()
        let names =
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            let key = String(name.dropLast(".json".count))
            let url = fileURL(for: key)
            let expired: Bool
            if let raw = try? Data(contentsOf: url),
                let record = try? fileDecoder.decode(ResponseCacheRecord.self, from: raw)
            {
                expired = now.timeIntervalSince(record.savedAt) > maxAge
            } else {
                expired = true
            }
            guard expired else { continue }
            memory.removeValue(forKey: key)
            order.removeAll { $0 == key }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func record(for key: String) -> ResponseCacheRecord? {
        if let memory = memory[key] {
            touch(key)
            return memory
        }
        let url = fileURL(for: key)
        guard let raw = try? Data(contentsOf: url),
            let record = try? fileDecoder.decode(ResponseCacheRecord.self, from: raw)
        else {
            return nil
        }
        memory[key] = record
        touch(key)
        evictMemoryIfNeeded()
        return record
    }

    private func touch(_ key: String) {
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
    }

    private func evictMemoryIfNeeded() {
        while memory.count > Self.memoryLimit, !order.isEmpty {
            let oldest = order.removeFirst()
            memory.removeValue(forKey: oldest)
        }
    }

    private func persist(key: String, record: ResponseCacheRecord) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let raw = try fileEncoder.encode(record)
            try raw.write(to: fileURL(for: key), options: .atomic)
        } catch {
            return
        }
    }

    /// `root` 直下の旧版ディレクトリ（`v1` など、現行の `formatVersion` 未満）を消す。
    private static func removeOldVersions(in root: URL) {
        for version in 1..<formatVersion {
            try? FileManager.default.removeItem(
                at: root.appendingPathComponent("v\(version)", isDirectory: true))
        }
    }

    private func fileURL(for key: String) -> URL {
        directory.appendingPathComponent("\(key).json")
    }

    private static func sanitize(_ raw: String) -> String {
        String(
            raw.map { character in
                character.isLetter || character.isNumber || character == "-" || character == "_"
                    || character == "." ? character : "_"
            }
        )
    }
}
