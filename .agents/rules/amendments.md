# 訂正有報（130）

- sync は 130 を別行で取り込む。`parent_doc_id` に EDINET `parentDocID`（訂正対象）を保持する（同期メタ。overlay 照合には使わない）。
- 通常 ingest の**行の identity**（`company_statement_notes.doc_id` / financials の年度帰属 / 公開 `doc_id`）は原本 120 のまま。
- **overlay**: 同一会社・同一期間（`edinetCode` + 期末。期末は `periodEnd`、無ければ概要文の西暦）の 130 を、提出が古い順に原本の XBRL へ重ねる。キーは element + context（期間/member/dimension）。訂正に無い項目は原本の値を残す。複数あれば後勝ち。パースできない 130 は飛ばす。
- **行メンバー表**（`Row{N}Member`、政策保有株式など。大株主の状況の `No{N}MajorShareholdersMember` も同じ）: 訂正がその表の fact を含めば行ごと置換する（セル混在しない）。
- **回帰ガード**: overlay 後を直前状態と比べ、行メンバー表の大幅減（≥30% かつ ≥5 行）、直前まで一致していた合計の崩壊、130 に無い継承 fact のおよそ 10 倍跳び、または 130 が明示した売上高・純利益・総資産のおよそ 1000 倍跳び（円と千円の取り違え）があれば、**その 130 レイヤ全体を捨て**直前の良い状態を残す。捨てたレイヤ由来の notes / breakdowns だけ `needs_review`（公開面は隠す）。130 が明示置換したその他の項目のスケール変更（およそ 10 倍の訂正を含む）は回帰にしない。`cache_version` は上げない。
- `--doc-ids` は指定原本 120 を cache_version / needs_review に関係なく再計算する。艦隊の skip は変えない。
- **TextBlock**: 訂正に同じ要素があればその本文で置き換える。無ければ原本。HTML 見出し抽出（filing-sections の honbun、US-GAAP 0105010 本表）は原本 HTML を読む。
- 財務 high-water に 130 を含める（再計算トリガ）。読む ZIP は原本＋ overlay。
- 財務 high-water が動いても、格納行の high-water より後に出たのが有報(120) だけで、`fin-vN`・組立指紋・年数が現行なら、新しい有報の年度だけを解いて格納行に足す（古い年度は解き直さず、Jev も呼ばない。窓から外れた年の前年差は全組立と同じく null）。格納行の high-water より後に 130 が出た会社、窓が格納行の書類＋それより新しい有報にならない会社は全組立（`planNewFinancialsYears`）。
- 150 / 170 は対象外。専用キューや自動統合経路は作らない。
- 対象会社-FY の再 ingest は `--doc-ids <原本120>`（`--codes` と併用可）。保持窓外でも指定 doc は残し、他 FY は purge しない。
- ingest の訂正引き当ては in-flight の原本 `doc_id`（keep / `--doc-ids`）または証券コード（`--codes` / 会社単位ステージ）に限定し、その `edinet_code` の 130 だけ読む。全件 120/130 は読まない。回帰の直前値も当該原本パッケージの in-memory 状態だけ。
