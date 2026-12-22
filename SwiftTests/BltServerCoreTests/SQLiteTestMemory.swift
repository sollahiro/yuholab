// sqlite-kit の `.memory` は実際には `$TMPDIR/sqlite-kit_memorydb-<pid>-<id>.sqlite3` を作り、
// 接続を閉じても消さない。テストでは `.memory` の代わりに `.testMemory` を使い、終了時に片付ける。

import FluentSQLiteDriver
import Foundation

extension SQLiteConfiguration {
    /// `.memory` と同じ。このプロセスが作った一時 DB をテスト終了時に消す。
    static var testMemory: Self {
        _ = removeOwnMemoryDatabasesAtExit
        return .memory
    }
}

/// 初回参照で一度だけ登録する。名前の PID で自プロセスの分に限る（並行する別の test は触らない）。
private let removeOwnMemoryDatabasesAtExit: Void = {
    atexit {
        let fm = FileManager.default
        let prefix = "sqlite-kit_memorydb-\(ProcessInfo.processInfo.processIdentifier)-"
        let dir = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix(prefix) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}()
