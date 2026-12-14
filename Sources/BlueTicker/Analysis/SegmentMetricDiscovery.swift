// セグメント member 付きの fact があるタグかを見る。社名リストは持たない。
// セグメント別の設備投資タグの拾い出しは 2026-12-13 に廃止した。

import Foundation

enum SegmentMetricDiscovery {
    static func hasSegmentMember(_ facts: [BreakdownFact], tag: String) -> Bool {
        facts.contains {
            $0.tag == tag && XBRLUtils.primaryBreakdownMember($0.dimensions) != nil
        }
    }
}
