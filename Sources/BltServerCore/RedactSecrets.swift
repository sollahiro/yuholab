import BltCore

/// `blt-server` CLI 向けの再エクスポート。BltServer は BltCore を直 import しない。
public func redactSecrets(_ message: String) -> String {
    BltCore.redactSecrets(message)
}
