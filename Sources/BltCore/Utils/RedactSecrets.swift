// ログ・CLI エラーに混入しうる秘密情報を 1 箇所でマスクする。
// 呼び出し側ごとの正規表現を増やさず、JsonLogHandler と blt-server の最終エラー出力が共有する。

import Foundation

// 定数パターンのため try!（コンパイル失敗は実装ミスであり、try? で握り潰すと
// マスクが効かないまま秘密情報がログに出る。起動時クラッシュで気づける方が安全）。
private let redactSecretReplacements: [(NSRegularExpression, String)] = [
    (try! NSRegularExpression(pattern: #"(Subscription-Key=)[^&\s"]+"#), "$1***"),
    (try! NSRegularExpression(pattern: #"((?:postgres(?:ql)?://[^:/@\s]+:))[^@\s]+@"#), "$1***@"),
    (try! NSRegularExpression(pattern: #"(Bearer\s+)\S+"#), "$1***"),
    // OpenRouter の API キー形式（`sk-or-v1-...`）。env 由来でなくても素の文字列で混入したら隠す。
    (try! NSRegularExpression(pattern: #"\bsk-or-[A-Za-z0-9_-]{8,}"#), "***"),
]

/// 値そのものをマスクしたい env 名（形式が不定で正規表現では拾えないもの）。
private let redactSecretEnvNames = [
    "OPENROUTER_OVERVIEW_API_KEY", "OPENROUTER_DECISION_API_KEY", "BLT_EDINET_API_KEY",
    "CLOUDFLARE_TUNNEL_TOKEN", "BLT_R2_SECRET_ACCESS_KEY", "BLT_R2_ACCESS_KEY_ID",
]

/// 起動後に変わらない前提で初回に 1 度だけ集める。短すぎる値は通常語の誤マスクを避けて除外。
private let redactSecretEnvValues: [String] = redactSecretEnvNames.compactMap {
    guard let v = ProcessInfo.processInfo.environment[$0], v.count >= 8 else { return nil }
    return v
}

/// EDINET Subscription-Key / Postgres URL の password / Bearer トークン / OpenRouter キー / 既知の秘密 env の値を `***` に置換する。
public func redactSecrets(_ message: String) -> String {
    var result = message
    for value in redactSecretEnvValues {
        result = result.replacingOccurrences(of: value, with: "***")
    }
    for (regex, template) in redactSecretReplacements {
        let range = NSRange(result.startIndex..., in: result)
        result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
    }
    return result
}
