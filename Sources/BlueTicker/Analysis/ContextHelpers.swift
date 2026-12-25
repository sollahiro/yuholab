// XBRL コンテキスト判定ユーティリティ

enum ContextHelpers {

    /// 連結の当期損益コンテキストかどうか。セグメント軸メンバー（Member末尾）は除外する。
    static func isConsolidatedDuration(_ ctx: String) -> Bool {
        isConsolidatedCurrentDuration(ctx, memberAxis: false)
    }

    /// 連結の当期損益で、セグメント等の Member 軸が付いているかどうか。
    /// `isConsolidatedDuration` は Member を除外するので、内訳 fact の照合にはこちらを使う。
    static func isConsolidatedDurationMember(_ ctx: String) -> Bool {
        isConsolidatedCurrentDuration(ctx, memberAxis: true)
    }

    private static func isConsolidatedCurrentDuration(_ ctx: String, memberAxis: Bool) -> Bool {
        Xbrl.durationContextPatterns.contains(where: { ctx.contains($0) })
            && !ctx.contains("_NonConsolidated")
            && ctx.hasSuffix("Member") == memberAxis
    }

    /// 連結の前期損益コンテキストかどうか。
    static func isConsolidatedPriorDuration(_ ctx: String) -> Bool {
        Xbrl.priorDurationContextPatterns.contains(where: { ctx.contains($0) })
            && !ctx.contains("_NonConsolidated")
            && !ctx.hasSuffix("Member")
    }

    /// 個別の当期損益コンテキストかどうか。
    static func isNonConsolidatedDuration(_ ctx: String) -> Bool {
        Xbrl.durationContextPatterns.contains(where: { ctx.contains($0) })
            && ctx.contains("_NonConsolidated")
    }

    /// 個別の前期損益コンテキストかどうか。
    static func isNonConsolidatedPriorDuration(_ ctx: String) -> Bool {
        Xbrl.priorDurationContextPatterns.contains(where: { ctx.contains($0) })
            && ctx.contains("_NonConsolidated")
    }

    /// 個別財務諸表のセグメント修飾なしコンテキストかどうか。
    static func isPureNonConsolidatedContext(_ ctx: String, patterns: [String]) -> Bool {
        patterns.contains(where: {
            ctx == "\($0)_NonConsolidatedMember" || ctx == "\($0)_NonConsolidated"
        })
    }

    /// 連結の期末残高コンテキストかどうか。
    static func isConsolidatedInstant(_ ctx: String) -> Bool {
        Xbrl.instantContextPatterns.contains(where: { ctx.contains($0) })
            && !ctx.contains("_NonConsolidated")
            && !ctx.hasSuffix("Member")
    }

    /// 連結の前期末残高コンテキストかどうか。
    static func isConsolidatedPriorInstant(_ ctx: String) -> Bool {
        Xbrl.priorInstantContextPatterns.contains(where: { ctx.contains($0) })
            && !ctx.contains("_NonConsolidated")
            && !ctx.hasSuffix("Member")
    }

    /// 個別の期末残高コンテキストかどうか。
    static func isNonConsolidatedInstant(_ ctx: String) -> Bool {
        Xbrl.instantContextPatterns.contains(where: { ctx.contains($0) })
            && ctx.contains("_NonConsolidated")
    }

    /// 個別の前期末残高コンテキストかどうか。
    static func isNonConsolidatedPriorInstant(_ ctx: String) -> Bool {
        Xbrl.priorInstantContextPatterns.contains(where: { ctx.contains($0) })
            && ctx.contains("_NonConsolidated")
    }

    /// 連結財務諸表ありの書類かどうかを返す。
    ///
    /// True の場合、この書類は連結グループを持つため、単体フォールバックを抑止すべき。
    ///
    /// `ifrsReferenceFilerFallback` は Summary 組立専用。連結を作成せず単体の財務諸表に IFRS 参考値を
    /// 付ける提出者（6532 の FY2022〜24）は、IFRS タグが全部 `_NonConsolidatedMember` で連結の数値 fact が
    /// 1つも無い。このとき条件2を無効にし、単体フォールバックを止めない。notes / breakdown は false のまま。
    static func hasNonConsolidatedContexts(
        _ tagElements: XbrlTagElements, ifrsReferenceFilerFallback: Bool = false
    ) -> Bool {
        let allPureConsolidated = Set(Xbrl.durationContextPatterns + Xbrl.instantContextPatterns)

        // 条件1: 同一タグに連結+NonConsolidated
        for ctxMap in tagElements.values {
            let hasCons = ctxMap.keys.contains(where: { allPureConsolidated.contains($0) })
            let hasNC = ctxMap.keys.contains(where: { $0.contains("_NonConsolidated") })
            if hasCons && hasNC { return true }
        }

        // 条件2: IFRS/US-GAAP タグが存在し、かつ任意タグに NonConsolidated がある
        let hasIfrsUsgaap = tagElements.keys.contains(where: { $0.contains("IFRS") || $0.contains("USGAAP") })
        let hasConsolidatedIfrsUsgaapFact = tagElements.contains { tag, ctxMap in
            (tag.contains("IFRS") || tag.contains("USGAAP"))
                && ctxMap.keys.contains(where: { allPureConsolidated.contains($0) })
        }
        if hasIfrsUsgaap && !(ifrsReferenceFilerFallback && !hasConsolidatedIfrsUsgaapFact) {
            return tagElements.values.contains(where: {
                $0.keys.contains(where: { $0.contains("_NonConsolidated") })
            })
        }
        return false
    }
}
