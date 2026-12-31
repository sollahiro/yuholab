import Foundation

private let edinetCsvFilename = "EdinetcodeDlInfo.csv"
/// EDINET「提出者種別」のうち、国内上場企業の取り込み対象から除外する値。
private let foreignFilerType = "外国法人・組合"
private let searchAliasesFilename = "search/aliases.tsv"

/// `code<TAB>alias` の行を読む（1行目は見出し）。
func parseSearchAliases(_ content: String) -> [String: [String]] {
    var aliases: [String: [String]] = [:]
    for line in content.split(whereSeparator: \.isNewline).dropFirst() {
        let fields = line.split(separator: "\t").map(String.init)
        guard fields.count == 2 else { continue }
        aliases[fields[0], default: []].append(fields[1])
    }
    return aliases
}

func resolveEdinetCSVURL(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
    executableURL: URL? = Bundle.main.executableURL,
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
) -> URL? {
    resolveAssetFileURL(
        filename: edinetCsvFilename, environment: environment,
        currentDirectoryPath: currentDirectoryPath, executableURL: executableURL,
        fileExists: fileExists)
}

/// Neon スナップショット適用など、CSV を書き込む先を解決する。
/// `BLUE_TICKER_ASSETS_PATH` が設定されていればファイル未存在でもそのパスを返す（ブートストラップ用）。
/// env 未設定時は既存ファイルがある読み取りパスへフォールバックする。
func resolveEdinetCSVWriteURL(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
    executableURL: URL? = Bundle.main.executableURL,
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
) -> URL? {
    if let dir = environment[assetsPathEnv], !dir.isEmpty {
        return URL(fileURLWithPath: dir).appendingPathComponent(edinetCsvFilename)
    }
    return resolveEdinetCSVURL(
        environment: environment,
        currentDirectoryPath: currentDirectoryPath,
        executableURL: executableURL,
        fileExists: fileExists
    )
}

// MARK: - MasterDataManager

actor MasterDataManager {
    private var stocks: [MasterStock] = []
    private var codeIndex: [String: MasterStock] = [:]
    /// 証券コードの無い行も含む全 EDINET 提出者（関係の名前解決用）。
    private var isLoaded = false

    func loadIfNeeded() async {
        if !isLoaded { await reload() }
    }

    func reload() async {
        let path = resolveAssetsPath()
        guard let url = path else {
            printError("[blue-ticker] Warning: \(edinetCsvFilename) が見つかりません。BLUE_TICKER_ASSETS_PATH を設定してください。\n")
            return
        }
        await loadCSV(from: url)
    }

    /// 社名・コードの検索。一致の強い順、同じ強さなら上場会社・短い社名の順。
    func search(_ query: String, limit: Int = 50) async -> [StockSearchResult] {
        await loadIfNeeded()
        let code = query.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let key = CompanySearchText.nameKey(query)
        if code.isEmpty { return [] }

        var hits: [(rank: Int, unlisted: Int, length: Int, stock: MasterStock)] = []
        for stock in stocks {
            guard let rank = stock.code == code ? 0 : stock.searchKeys.rank(of: key) else {
                continue
            }
            hits.append((rank, stock.mktNm == "上場" ? 0 : 1, stock.searchKeys.name.count, stock))
        }
        return hits
            .sorted {
                ($0.rank, $0.unlisted, $0.length, $0.stock.code)
                    < ($1.rank, $1.unlisted, $1.length, $1.stock.code)
            }
            .prefix(limit)
            .map { searchResult($0.stock) }
    }

    /// 指定した code の検索結果（指定順）。CSV に無い code は落とす。
    func searchResults(forCodes codes: [String]) async -> [StockSearchResult] {
        await loadIfNeeded()
        return codes.compactMap { codeIndex[$0].map(searchResult) }
    }

    private func searchResult(_ stock: MasterStock) -> StockSearchResult {
        StockSearchResult(
            code: stock.code,
            name: stock.coName,
            sector: stock.s33nm,
            market: stock.mktNm,
            location: stock.location
        )
    }

    func getByCode(_ code: String) async -> MasterStock? {
        await loadIfNeeded()
        return codeIndex[code]
    }

    /// 上場（EDINET「上場区分」==「上場」）かつ国内法人・組合（外国法人・組合を除く）の
    /// 4 桁証券コード集合。financials 取り込みの対象ユニバース（東証上場の国内企業）を
    /// EDINET 公式 CSV から導出する（TOPIX/日経の構成銘柄リストは編集著作物の懸念があるため使わない）。
    /// 上場廃止で CSV から消えた企業は自然に含まれない（別途の除外処理は不要）。
    func listedCodes() async -> Set<String> {
        await loadIfNeeded()
        return Set(
            stocks.filter { $0.mktNm == "上場" && $0.filerType != foreignFilerType }.map { $0.code }
        )
    }

    /// `listedCodes()` のうち、提出者業種（`s33nm`）が `industry` と一致するもの。
    /// 業種 KPI 取り込みの対象選定（銀行業）に使う。
    func listedCodes(inIndustry industry: String) async -> Set<String> {
        await loadIfNeeded()
        return Set(
            stocks.filter {
                $0.mktNm == "上場" && $0.filerType != foreignFilerType && $0.s33nm == industry
            }.map { $0.code }
        )
    }

    /// 提出者種別が「外国法人・組合」の 4 桁証券コード。書類同期で `edinet_documents` に載せない。
    /// 上場・非上場を問わず CSV 上の当該種別を返す（`listedCodes()` と同じ master 分類）。
    func foreignFilerCodes() async -> Set<String> {
        await loadIfNeeded()
        return Set(stocks.filter { $0.filerType == foreignFilerType }.map { $0.code })
    }

    /// 上場・国内法人の EDINETコード → 5 桁証券コード（末尾 0）。
    /// 書類一覧が `secCode` を欠くときに発行体を特定する。EDINET 側の非空 secCode は上書きしない。
    func listedSecCodeByEdinetCode() async -> [String: String] {
        await loadIfNeeded()
        var map: [String: String] = [:]
        for stock in stocks where stock.mktNm == "上場" && stock.filerType != foreignFilerType {
            guard !stock.edinetCode.isEmpty else { continue }
            map[stock.edinetCode] = stock.code + "0"
        }
        return map
    }

    /// EDINET 提出者コードの提出者業種（例: 銀行業）。未収録・空は nil。
    func industry(forEdinetCode edinetCode: String) async -> String? {
        await loadIfNeeded()
        guard let stock = stocks.first(where: { $0.edinetCode == edinetCode }) else { return nil }
        return stock.s33nm.isEmpty ? nil : stock.s33nm
    }

    /// 4 桁上場コードに対応する EDINET 提出者コード。未収録・空は nil。
    func edinetCode(forListedCode code: String) async -> String? {
        await loadIfNeeded()
        let code4 = String(code.prefix(4))
        let edinet = codeIndex[code4]?.edinetCode.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return edinet.isEmpty ? nil : edinet
    }

    // MARK: - Private

    private func loadCSV(from url: URL) async {
        guard let data = try? Data(contentsOf: url) else {
            printError("[blue-ticker] Warning: \(edinetCsvFilename) の読み込みに失敗しました。\n")
            return
        }
        // EdinetcodeDlInfo.csv は Windows Shift-JIS（CP932）エンコード。
        // .shiftJIS は Linux Foundation 非対応のため iconv に一本化する（decodeCP932 参照）。
        let raw = decodeCP932(data)
            ?? String(data: data, encoding: .utf8)
        guard let content = raw else {
            printError("[blue-ticker] Warning: \(edinetCsvFilename) のエンコード変換に失敗しました。\n")
            return
        }

        var lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        // 1行目: メタデータ行（ダウンロード実行日 ...）をスキップ
        guard lines.count >= 2 else { return }
        lines.removeFirst()

        // 2行目: ヘッダー
        guard let header = lines.first else { return }
        lines.removeFirst()

        let cols = parseCSVRow(header)
        let normalizedCols = cols.map(normalizeHeaderName)
        guard let codeIdx = normalizedCols.firstIndex(of: normalizeHeaderName("証券コード")),
              let nameIdx = normalizedCols.firstIndex(of: normalizeHeaderName("提出者名"))
        else {
            printError("[blue-ticker] Warning: \(edinetCsvFilename) のヘッダー形式が不正です。\n")
            return
        }
        let industryIdx = normalizedCols.firstIndex(of: normalizeHeaderName("提出者業種"))
        let listingIdx = normalizedCols.firstIndex(of: normalizeHeaderName("上場区分"))
        let readingIdx = normalizedCols.firstIndex(of: normalizeHeaderName("提出者名（ヨミ）"))
        let englishIdx = normalizedCols.firstIndex(of: normalizeHeaderName("提出者名（英字）"))
        let locationIdx = normalizedCols.firstIndex(of: normalizeHeaderName("所在地"))
        let filerTypeIdx = normalizedCols.firstIndex(of: normalizeHeaderName("提出者種別"))
        let edinetIdx = normalizedCols.firstIndex(of: normalizeHeaderName("ＥＤＩＮＥＴコード"))

        let aliases = loadSearchAliases()
        var loaded: [MasterStock] = []
        var index: [String: MasterStock] = [:]

        for line in lines {
            let fields = parseCSVRow(line)
            guard fields.count > max(codeIdx, nameIdx) else { continue }
            // EDINET証券コードは5桁（4桁TSEコード + "0"）。ユーザー向けは末尾を除いた4桁。
            // 00000 は未割当なので listedTickerCode が落とす。
            let secCode = normalizeSecurityCode(fields[codeIdx])
            guard let code = listedTickerCode(fromSecCode: secCode) else { continue }
            let rawName = fields[nameIdx].trimmingCharacters(in: CharacterSet.whitespaces)
            guard !rawName.isEmpty else { continue }
            // 表示は括弧書きを整えた名前。検索用の列は元の提出者名から作り、旧表記（「二四」等）でも引ける。
            let name = displayFilerName(rawName)
            let industry: String
            if let idx = industryIdx, idx < fields.count {
                industry = fields[idx].trimmingCharacters(in: CharacterSet.whitespaces)
            } else {
                industry = ""
            }
            let market: String
            if let idx = listingIdx, idx < fields.count {
                market = fields[idx].trimmingCharacters(in: CharacterSet.whitespaces)
            } else {
                market = ""
            }
            let location: String
            if let idx = locationIdx, idx < fields.count {
                location = fields[idx].trimmingCharacters(in: CharacterSet.whitespaces)
            } else {
                location = ""
            }
            let reading = readingIdx.flatMap { $0 < fields.count ? fields[$0] : nil } ?? ""
            let english = englishIdx.flatMap { $0 < fields.count ? fields[$0] : nil } ?? ""
            let filerType: String
            if let idx = filerTypeIdx, idx < fields.count {
                filerType = fields[idx].trimmingCharacters(in: CharacterSet.whitespaces)
            } else {
                filerType = ""
            }
            let edinetCode: String
            if let idx = edinetIdx, idx < fields.count {
                edinetCode = fields[idx]
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    .uppercased()
            } else {
                edinetCode = ""
            }
            let stock = MasterStock(
                code: code,
                coName: name,
                coNameUpper: rawName.uppercased(),
                searchKeys: CompanyNameKeys(
                    name: rawName, reading: reading, english: english,
                    aliases: aliases[code] ?? []),
                s33nm: industry,
                mktNm: market,
                location: location,
                s33: industry,
                filerType: filerType,
                edinetCode: edinetCode
            )
            loaded.append(stock)
            index[code] = stock
        }
        self.stocks = loaded
        self.codeIndex = index
        self.isLoaded = true
    }

    /// 略称・通称の辞書（code → 略称）。無ければ空（社名だけで探す）。
    private func loadSearchAliases() -> [String: [String]] {
        guard let url = resolveAssetFileURL(filename: searchAliasesFilename),
            let content = try? String(contentsOf: url, encoding: .utf8)
        else {
            printError("[blue-ticker] Warning: \(searchAliasesFilename) が見つかりません。略称では検索できません。\n")
            return [:]
        }
        return parseSearchAliases(content)
    }

    private func normalizeHeaderName(_ name: String) -> String {
        name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}\""))
            .precomposedStringWithCompatibilityMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
    }

    private func normalizeSecurityCode(_ code: String) -> String {
        code
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            .precomposedStringWithCompatibilityMapping
            .uppercased()
    }

    private func resolveAssetsPath() -> URL? {
        resolveEdinetCSVURL()
    }
}

let masterDataManager = MasterDataManager()

/// 上場・国内法人の EDINETコード → 5 桁証券コード。BltServerCore の候補選定から使う。
public func listedSecCodeByEdinetCode() async -> [String: String] {
    await masterDataManager.listedSecCodeByEdinetCode()
}

/// 上場企業の 4 桁コード → EDINET 提出者名（応答の `company.name`）。未収録は nil。
public func listedCompanyName(forCode code: String) async -> String? {
    await masterDataManager.getByCode(code)?.coName
}

/// 4 桁上場コードの EDINET 提出者コード。未収録は nil。
public func listedEdinetCode(forCode code: String) async -> String? {
    await masterDataManager.edinetCode(forListedCode: code)
}

/// RFC 4180 の `""` エスケープを含む 1 行をフィールドへ分割する。
func parseCSVRow(_ line: String) -> [String] {
    var fields: [String] = []
    var current = ""
    var inQuotes = false
    var i = line.startIndex
    while i < line.endIndex {
        let ch = line[i]
        let next = line.index(after: i)
        if ch == "\"" {
            if inQuotes, next < line.endIndex, line[next] == "\"" {
                current.append("\"")
                i = line.index(after: next)
                continue
            }
            inQuotes.toggle()
        } else if ch == ",", !inQuotes {
            fields.append(current)
            current = ""
        } else {
            current.append(ch)
        }
        i = next
    }
    fields.append(current)
    return fields
}

/// Neon 等の外部ストアから取得した EDINET コードリスト CSV（生バイト列）を反映する。
/// 書き込み用パスへ保存してから MasterDataManager をリロードする。
/// パス未解決・ディレクトリ作成失敗・書き込み失敗は false（戻り値パターン）。BltServerCore の定期ポーリングから呼ばれる。
public func applyEdinetMasterDataSnapshot(_ data: Data) async -> Bool {
    guard let url = resolveEdinetCSVWriteURL() else { return false }
    let directory = url.deletingLastPathComponent()
    guard (try? FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
    )) != nil else { return false }
    guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
    await masterDataManager.reload()
    return true
}
