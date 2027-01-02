import BltCore

/// `blt-ingest` CLI 向けの再エクスポート。BltIngest は BltCore を直 import しない。
public func redactSecrets(_ message: String) -> String {
    BltCore.redactSecrets(message)
}
