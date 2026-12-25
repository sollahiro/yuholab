// blt-ingest エントリポイント（Mac 専用。取り込み・書き込み・マイグレーションと、手元で使う read 系コマンド）。
// Vapor / MCP をリンクしない。配信（REST / MCP）は blt-server。
// 使い方:
//   blt-ingest migrate                                       未適用のマイグレーションを DATABASE_URL へ適用
//                                                            （DDL 権限が要る。sync / ingest 等の書き込みコマンドも
//                                                            冒頭で同じ適用を行う。blt-server のデプロイ前に実行する）
//   blt-ingest sync [--from YYYY-MM-DD] [--to YYYY-MM-DD]    EDINET 書類一覧を DB へ同期
//   blt-ingest ingest [--limit N] [--stages financials,financials-h1,
//                     breakdowns,statements,statement-notes,overviews]
//                     [--codes 7203,6758] [--doc-ids S100W0S7]
//                     [--note-types per_share_information,property_plant_equipment_schedule,...]
//                     [--axes segment,geography]
//                     [--fields capex,depreciation,lease_repayment,equity_ratio,cet1_ratio,domestic_capital_ratio,employees,buyback_ss,buyback_cf,dividend_paid_cf]
//                                                            対象を DB へ取り込み（--stages で選択、既定は overviews 以外の全て）。
//                                                            financials-h1: 半期報告書(160)・第2四半期報告書(140)の上期の売上高・純利益を、
//                                                            まだ読んでいない書類の分だけ company_financials へ足す（通期は組み直さない。--limit は社数）。
//                                                            breakdowns: product_service/geography は上場全体（--limit 適用）、
//                                                            employees 等の決定論指標軸も上場全体
//                                                            （1ジョブ 30。日経225は処理順の優先のみ）。
//                                                            statements は上場全体（日経225は処理順の優先のみ）。
//                                                            statement-notes も上場全体（日経225は処理順の優先のみ）。
//                                                            overviews は定期に載せず --stages overviews の明示指定だけ。OPENROUTER_OVERVIEW_API_KEY 未設定時は
//                                                            スキップされる。上場全体・最新有報1件（日経225は処理順）。
//                                                            --codes で対象を証券コード集合に絞り、--limit を無視して全件処理する。
//                                                            --doc-ids は原本有報(120)の doc_id 単位（会社-FY）。
//                                                            該当書類だけ再計算し、他 FY は purge しない。
//                                                            cache_version / needs_review でも skip しない。
//                                                            statements/statement-notes では --codes を対象母集団にも使う
//                                                            （nikkei225.csv 未配置でも手動再ingest可能）。
//                                                            --axes は breakdowns ステージを指定した軸だけに絞る（未指定は全軸）。
//                                                            segment を含む場合の segment transitions の再計算は、--doc-ids 指定時はその書類の会社だけ。
//                                                            --fields は financials ステージを項目だけの組み直しにする
//                                                            （格納行の high-water・年数・組立指紋が現行の会社だけ、その項目を
//                                                            各年度の書類から読み直す。Jev は呼ばず、全組立・新年度の追加はしない。
//                                                            --stages に financials が要る。--doc-ids とは併用しない）。
//                                                            fin-vN で変わった項目だけの版上げは --fields なしでも定例で項目だけ組み直す
//                                                            （financialsFieldChangesByVersion）。
//                                                            --allow-blank は格納済みの数字を空白にしてよい項目（all か項目名・ibd のカンマ区切り）。
//                                                            未指定なら、空白になる項目は格納値を残して記録する（~/.blt-ingest/blank-guard/*.jsonl）。
//                                                            --note-types は statement-notes ステージで ingest する
//                                                            note_type を絞る（未指定時は公開全4種）。
//                                                            バグ修正確認後の手動・単発再計算向け。定期実行では使わない）
//   blt-ingest master-data-upload <path>                    EDINET コードリスト CSV を Neon へ反映
//                                                            （正本を丸ごと差し替え。稼働中サーバーは定期ポーリングで自動反映）
//   blt-ingest overrides add --file <path.json> [--created-by NAME] [--dry-run]
//                                                            手動 XBRL 上書きを追加する。書き込みは
//                                                            BLT_NEON_WRITE_DATABASE_URL 必須。
//                                                            --dry-run は検証と現行値との diff のみ。
//   blt-ingest overrides list [--edinet-code E03614] [--item capex]
//                             [--include-revoked]
//                                                            上書きの一覧（read。DATABASE_URL）。
//   （書き込みを伴うコマンドは排他ロックで同時に 1 つだけ。BLT_INGEST_LOCK_FILE / BLT_INGEST_LOCK_WAIT_SEC。IngestProcessLock.swift）
//   blt-ingest publish [--dry-run] [--max-deletes N]         ローカルの正本（DATABASE_URL）で変わった行だけを
//                                                            公開用（BLT_NEON_WRITE_DATABASE_URL）へ送る。
//                                                            --dry-run は正本だけを読んで未反映の行数を表示する。
//   blt-ingest publish setup                                 正本に変更の控え（トリガー）を置く。
//   blt-ingest publish verify                                表ごとの件数と要約値を正本と公開用で照合する。
//   blt-ingest solvency import --file <path.tsv> [--created-by NAME] [--replace] [--dry-run]
//   blt-ingest solvency list [--code 8766] [--include-revoked]
//   blt-ingest solvency revoke --code 8766 --period-end YYYY-MM-DD [--dry-run]
//   blt-ingest overrides revoke --id UUID
//   blt-ingest overrides revoke --edinet-code E --period-end YYYY-MM-DD --item capex
//                                                            有効行を revoke。WRITE URL 必須。

import BltIngestCore
import BltStoreCore
import Foundation

/// エントリ専用。Core の `printError` に頼らず stderr へ書く（BltIngest → BlueTickerCore 直リンクを避ける）。
private func printError(_ message: String) {
    FileHandle.standardError.write(Data(message.utf8))
}

/// 名前付きオプション（--key value）を argv から取り出す。
private func optionValue(_ name: String, in argv: [String]) -> String? {
    guard let i = argv.firstIndex(of: name), i + 1 < argv.count else { return nil }
    return argv[i + 1]
}

let argv = CommandLine.arguments
bootstrapBltLogging(level: bltLogLevelFromEnvironment())

do {
    // 書き込みを伴うコマンドは同時に 1 つだけ（定例と手動の `--codes` の同時書き込みを防ぐ）。
    // ロックはプロセス終了時に OS が解放する。
    let ingestLock = ingestCommandNeedsLock(argv) ? try acquireIngestLock() : nil
    defer { ingestLock?.release() }
    // 第1引数がサブコマンドなら分岐する（無ければサーバー起動）。
    if argv.count > 1, argv[1] == "migrate" {
        try await runMigrateCommand()
    } else if argv.count > 1, argv[1] == "sync" {
        try await runDocumentSyncCommand(
            from: optionValue("--from", in: argv),
            to: optionValue("--to", in: argv),
            lookbackDays: optionValue("--lookback-days", in: argv).flatMap(Int.init)
                ?? documentSyncDefaultLookbackDays
        )
    } else if argv.count > 1, argv[1] == "ingest" {
        guard let targets = parseIngestTargets(optionValue("--stages", in: argv)) else {
            printError("blt-ingest error: --stages は financials,financials-h1,breakdowns,statements,statement-notes,overviews のカンマ区切りで指定してください\n")
            exit(1)
        }
        // `optionValue` はフラグが argv 末尾（値なし）のとき nil を返し、フラグ未指定と区別できない。
        // 「値なしの裸 --codes」を絞り込みなし（全企業対象）へ誤って縮退させないよう、
        // フラグの有無は argv.contains で別途判定する。
        let codesPresent = argv.contains("--codes")
        let codes = parseIngestCodes(optionValue("--codes", in: argv))
        if codesPresent, codes?.isEmpty ?? true {
            printError("blt-ingest error: --codes は証券コードのカンマ区切りで指定してください\n")
            exit(1)
        }
        let docIDsPresent = argv.contains("--doc-ids")
        let docIDs = parseIngestDocIDs(optionValue("--doc-ids", in: argv))
        if docIDsPresent, docIDs?.isEmpty ?? true {
            printError("blt-ingest error: --doc-ids は原本有報 doc_id のカンマ区切りで指定してください\n")
            exit(1)
        }
        let noteTypesPresent = argv.contains("--note-types")
        let noteTypes = parseStatementNoteTypes(optionValue("--note-types", in: argv))
        if noteTypesPresent, noteTypes?.isEmpty ?? true {
            printError(
                "blt-ingest error: --note-types は note_type のカンマ区切りで指定してください（例: per_share_information,issued_shares_and_capital）\n")
            exit(1)
        }
        let axesPresent = argv.contains("--axes")
        let axes = parseIngestAxes(optionValue("--axes", in: argv))
        if axesPresent, axes == nil {
            printError(
                "blt-ingest error: --axes は内訳の軸のカンマ区切りで指定してください（例: segment,geography）\n")
            exit(1)
        }
        let fieldsPresent = argv.contains("--fields")
        let fields = parseIngestFields(optionValue("--fields", in: argv))
        if fieldsPresent {
            guard fields != nil else {
                printError(
                    "blt-ingest error: --fields は financials の項目のカンマ区切りで指定してください（使える項目: \(supportedIngestFields.joined(separator: ","))）\n")
                exit(1)
            }
            guard targets.contains(.financials) else {
                printError("blt-ingest error: --fields は --stages に financials を含めて指定してください\n")
                exit(1)
            }
            guard !docIDsPresent else {
                printError("blt-ingest error: --fields と --doc-ids は併用できません（--doc-ids は書類を全部組み直します）\n")
                exit(1)
            }
        }
        let allowBlankPresent = argv.contains("--allow-blank")
        let blankGuard = parseBlankGuardPolicy(optionValue("--allow-blank", in: argv))
        if allowBlankPresent, blankGuard == nil || blankGuard == .strict {
            printError(
                "blt-ingest error: --allow-blank は all か、financials の項目名（または ibd）のカンマ区切りで指定してください（例: --allow-blank interest_bearing_debt,net_de）\n")
            exit(1)
        }
        try await runFactsIngestCommand(
            limit: optionValue("--limit", in: argv).flatMap(Int.init),
            targets: targets,
            codes: codes,
            docIDs: docIDs,
            noteTypes: noteTypes,
            axes: axes,
            fields: fields,
            blankGuard: blankGuard ?? .strict
        )
    } else if argv.count > 1, argv[1] == "master-data-upload" {
        guard argv.count > 2 else {
            printError("blt-ingest error: master-data-upload には CSV ファイルパスを指定してください\n")
            exit(1)
        }
        try await runMasterDataUploadCommand(path: argv[2])
    } else if argv.count > 1, argv[1] == "overrides" {
        guard argv.count > 2 else {
            printError("blt-ingest error: overrides のサブコマンドは add / list / revoke です\n")
            exit(1)
        }
        try await runManualXbrlOverrideCommand(
            ManualXbrlOverrideCLIArgs(
                subcommand: argv[2],
                file: optionValue("--file", in: argv),
                createdBy: optionValue("--created-by", in: argv),
                dryRun: argv.contains("--dry-run"),
                edinetCode: optionValue("--edinet-code", in: argv),
                item: optionValue("--item", in: argv),
                includeRevoked: argv.contains("--include-revoked"),
                id: optionValue("--id", in: argv),
                periodEnd: optionValue("--period-end", in: argv)
            )
        )
    } else if argv.count > 1, argv[1] == "publish" {
        let subcommand = argv.count > 2 && !argv[2].hasPrefix("--") ? argv[2] : nil
        guard subcommand == nil || subcommand == "setup" || subcommand == "verify" else {
            printError("blt-ingest error: publish のサブコマンドは setup / verify です（指定なしで反映）\n")
            exit(1)
        }
        let maxDeletes = optionValue("--max-deletes", in: argv).flatMap(Int.init)
        if argv.contains("--max-deletes"), maxDeletes == nil {
            printError("blt-ingest error: --max-deletes は行数で指定してください\n")
            exit(1)
        }
        try await runPublishCommand(
            PublishCLIArgs(
                subcommand: subcommand, dryRun: argv.contains("--dry-run"), maxDeletes: maxDeletes))
    } else if argv.count > 1, argv[1] == "solvency" {
        guard argv.count > 2 else {
            printError("blt-ingest error: solvency のサブコマンドは import / list / revoke です\n")
            exit(1)
        }
        try await runSolvencyRatioCommand(
            SolvencyRatioCLIArgs(
                subcommand: argv[2],
                file: optionValue("--file", in: argv),
                createdBy: optionValue("--created-by", in: argv),
                dryRun: argv.contains("--dry-run"),
                replace: argv.contains("--replace"),
                code: optionValue("--code", in: argv),
                periodEnd: optionValue("--period-end", in: argv),
                includeRevoked: argv.contains("--include-revoked")
            )
        )
    } else {
        printError("blt-ingest error: サブコマンドを指定してください（migrate / sync / ingest / master-data-upload / overrides / solvency / publish）。配信サーバーは blt-server です\n")
        exit(1)
    }
} catch {
    printError("blt-ingest error: \(redactSecrets(String(reflecting: error)))\n")
    exit(1)
}
