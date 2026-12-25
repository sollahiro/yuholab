// 格納済みの数字を空白で上書きしない守り（財務 company_financials）。
//
// 書き込む直前に、格納行と新しい結果を年度（fy_end）ごと・項目ごとに比べる。
// - 数字 → 空白: 格納済みの値を残し、要確認として記録する（`--allow-blank` で指定した項目は空白にしてよい）。
// - 数字 → 別の数字: 新しい値を書き、前の値を記録する。
// - 空白 → 数字、変わらない: そのまま。
// 記録は構造化ログと、ローカルのJSONL（DBには置かない。公開用の転送量を使わない）。
// 設計と運用は .agents/skills/production-ingest/SKILL.md「空白で上書きしない守り」。

import BlueTickerCore
import Foundation
import Logging

/// `--allow-blank` の値が正しいか（`all`・財務の項目名・別名のカンマ区切り。空は不可）。
public func isValidAllowBlank(_ csv: String?) -> Bool {
    guard let policy = parseBlankGuardPolicy(csv) else { return false }
    return policy != .strict
}

/// 記録の置き場所。`BLT_BLANK_GUARD_LOG_DIR`（未設定なら `~/.blt-ingest/blank-guard`）の日付別JSONL。
func blankGuardLogDirectory() -> URL {
    if let dir = ProcessInfo.processInfo.environment["BLT_BLANK_GUARD_LOG_DIR"], !dir.isEmpty {
        return URL(fileURLWithPath: dir, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".blt-ingest/blank-guard", isDirectory: true)
}

/// 記録を1社1行で追記し、保留があれば警告ログを出す。記録に失敗しても取り込みは止めない。
func recordBlankGuard(
    code: String, table: String = "company_financials", result: BlankGuardResult,
    note: String? = nil, logger: Logger?, now: Date = Date(), directory: URL? = nil
) {
    guard !result.held.isEmpty || !result.allowedBlanks.isEmpty || !result.changed.isEmpty || note != nil
    else { return }
    func rows(_ entries: [BlankGuardEntry]) -> [[String: Any]] {
        entries.map { entry in
            var row: [String: Any] = ["fy_end": entry.fyEnd, "key": entry.key, "previous": entry.previous]
            if let new = entry.new { row["new"] = new }
            return row
        }
    }
    let stamp = ISO8601DateFormatter().string(from: now)
    var line: [String: Any] = ["at": stamp, "table": table, "code": code]
    if !result.held.isEmpty { line["held"] = rows(result.held) }
    if !result.allowedBlanks.isEmpty { line["blanked_allowed"] = rows(result.allowedBlanks) }
    if !result.changed.isEmpty { line["changed"] = rows(result.changed) }
    if let note { line["note"] = note }
    if !result.held.isEmpty {
        let keys = Set(result.held.map(\.key)).sorted().joined(separator: ",")
        logger?.warning(
            "財務取り込み 空白での上書きを止めた: code=\(code) 件数=\(result.held.count) 項目=\(keys)",
            metadata: [
                "event": "financials_blank_held", "code": .string(code),
                "count": "\(result.held.count)", "keys": .string(keys),
            ])
    }
    do {
        let dir = directory ?? blankGuardLogDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(stamp.prefix(10)).jsonl")
        var data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: file)
        }
    } catch {
        logger?.warning("財務取り込み 空白守りの記録を書けなかった: code=\(code) error=\(error)")
    }
}
