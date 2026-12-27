# iOS クライアント

ネイティブ iOS の IA・画面対応。実装は `Apps/BlueTicker`（`open Apps/BlueTicker/BlueTicker.xcodeproj`）。REST `/v1` の HTTP クライアント。サーバー契約の正本は REST（`architecture.md`）。見た目は iOS SDK 標準コンポーネント。Figma の長方形はプレースホルダ。

ポンチ絵: [BLUE_TICKER / iOS](https://www.figma.com/design/sSGBrNMRkBLEgJOA43yIYc/BLUE_TICKER?node-id=67-30)。変動する進捗はGitHub Issues（置き場は `docs/process/tracker-placement.md`）。いまの床は Summary / Statement-Notes / Breakdown。条件面（Screen）は実装済み。

`BlueTickerCore` をリンクしない。iOS 専用の非公開エンドポイントを足さない。DTO は公開 JSON の手書き。Core の内部型をコピーしない。

## 名称（アプリと API）

アプリのユーザー向け名称は **有報LAB**、英語（ラテン文字）表記は **YUHO LAB**（大文字・スペースあり）。1.2.0 から。旧作業名「有報ラボ（YuhoLab）」は使わない。アプリが使うサーバー（REST・MCP）の外向き名称も **有報LAB API**（YuhoLAB API）に揃える（2026-10-27）。旧名「ブルーティッカーAPI（Blue Ticker API）」は使わない。内部の抽出・解析ロジックは **BLT**（Business Line Terminal）と呼び、`blt-server`・`blt-ingest`・`BLT_*` などの `blt` 接頭辞はこの略として残す。

| 対象 | 名称 |
|---|---|
| ホーム画面の表示名・App Store のアプリ名・法務ページ上のアプリ名 | 有報LAB / YUHO LAB |
| REST `/v1`・HAPIS・MCP の製品名・ドキュメント上の API 名 | 有報LAB API / YuhoLAB API |
| 抽出・解析ロジック、`blt-server`・`blt-ingest`・`BLT_*` 環境変数などの内部名 | BLT（Business Line Terminal） |

表示名の定義は `INFOPLIST_KEY_CFBundleDisplayName`（pbxproj。ja の `有報LAB`）と `InfoPlist.xcstrings`（ja `有報LAB` / en `YUHO LAB`）だけに置く。1.1.x の表示名は `Blue Ticker`。

改名しても変えない内部識別子（ストアの同一アプリ・iCloud データ・Keychain の引き継ぎに効くので触らない）:

- Bundle ID `com.sollahiro.BlueTicker`、アプリ ID `6807425773`、Team `BM744XMK6M`
- CloudKit コンテナ `iCloud.com.sollahiro.BlueTicker`
- Keychain service `com.sollahiro.BlueTicker.hapisConsumer` / `com.sollahiro.BlueTicker.hapisAttestKey`
- ターゲット／スキーム `BlueTicker`、`PRODUCT_NAME`、型名 `BlueTickerApp`、置き場 `Apps/BlueTicker`
- Xcode Cloud ワークフロー（下の「配布」）

文書やコードの文言でアプリを指すときは有報LAB、外向きの API を指すときは有報LAB API、内部の抽出・解析ロジックを指すときは BLT と書き分ける。Swift モジュール `BlueTicker` / `BlueTickerCore`・R2 バケットなど「blue-ticker」と綴った識別子は、移行を決めるまで旧名のまま残る（`docs/decisions/yuholab-rebrand.md`）。

## 置き場

`Apps/BlueTicker`。`Package.swift` の platforms は macOS のまま。Xcode プロジェクトは `Apps/` に閉じる。シミュレータ不要の計算は `HAPISConsumer` / `ZeroAxisFill` / `FeedRSS` / `ScreenSnapshot` / `SegmentBreakdown` を `swift test` する。非 macOS 環境では `xcodebuild` が無い。型検査は GitHub Actions の `ios` ジョブ。

マージ品質と配布は分け、同じ検証を二箇所で走らせない。

| 経路 | 役割 |
|---|---|
| GitHub Actions `.github/workflows/ci.yml` | マージ品質。`ios` ジョブは `xcode-27`（Xcode 27 イメージ。iOS 27.1 SDK 限定 API のため）、シミュレータ SDK 向け `xcodebuild build`、署名なし。`changes` ジョブが `Apps/BlueTicker/`・`ci.yml`・`Package.swift`/`Package.resolved` の差分を見たとき（と main への push）だけ走る。サーバーの `swift test` とはジョブを分けて並列 |
| App Store Connect の Archive（現在の実装は Xcode Cloud） | 配布のみ。Release Archive → TestFlight Internal。ワークフローは App Store Connect が正本 |

Xcode Cloud を GitHub の required check にしない。PR Changes も、Archive ワークフローへの Test / Analyze も足さない。GHA に Archive や TestFlight アップロードを足さない。証明書と ASC API キーは GitHub secrets に置かない。

品質ゲートを Xcode Cloud に寄せるのは、アプリに XCTest が載ってシミュレータ実行がマージ条件になるとき、または署名なし compile では entitlements 差を捉えられなくなったときに限る。そのときは GHA `ios` を消して **PR + Test 専用の別ワークフロー**に置き換える（並走させない。Archive ワークフローに Test を足さない）。

別リポジトリ化は、Xcode Cloud が署名を隔離しているあいだはしない。

## 配布（TestFlight）

導入範囲は Internal TestFlight まで。External と App Store Submit は公開範囲の拡張なので別判断。`v*` サーバー tag とは連動しない。配布手順の正本はこの節。

### ワークフロー（ASC に 1 本）

- Project: `Apps/BlueTicker/BlueTicker.xcodeproj`、Scheme `BlueTicker`、configuration `Release`
- Action: Archive のみ。Deployment Preparation は TestFlight (Internal Testing Only)
- Post-action: TestFlight Internal（グループ 1 つ）
- スタート条件: Branch Changes（ブランチ `main`。Files and Folders は Custom Conditions、`Apps/BlueTicker` 配下の Any File。Auto-cancel Builds）。手動再実行用に Manual Start - Branch を残す。タグ `ios-tf-*` は日常切らない
- Environment: Xcode を GHA `macos-26` にピン（現行コメントは 26.6）。Clean
- `ci_scripts` は `Apps/BlueTicker/ci_scripts/ci_pre_xcodebuild.sh` のみ。Archive 時に `CURRENT_PROJECT_VERSION` を `CI_BUILD_NUMBER` へ。`MARKETING_VERSION`（今 `1.3.0`）は Git のユーザー向け版で、`blueTickerVersion` とは独立。初回アップロードが ASC 上の既存 build と衝突したら番号を上げて再実行する。App Store で承認された版はトレインが閉じ、同じ版の build は TestFlight にも上がらない（ASC 90062 / 90186。Xcode Cloud の Archive は「Preparing build for App Store Connect failed」で落ちる）。承認後に `main` へ iOS 差分を入れる前に `MARKETING_VERSION` を上げる（機能追加はマイナー、修正のみはパッチ）

### ASC 手順（人が一度だけ）

1. Xcode Cloud を有効化し、この GitHub リポジトリを接続する（Account Holder）
2. 証明書作成を Xcode Cloud に許可する。手元の Development 証明書は触らない・失効しない。`.p12` を書き出さない。Fastlane match は使わない。`CODE_SIGN_STYLE = Automatic` のまま
3. ワークフローを 1 本作る。ウィザードが付けがちな Test / Analyze は削除する
4. Internal テスターグループを 1 つ作り、自分を入れる
5. App Privacy と暗号申告は既存のまま（`ITSAppUsesNonExemptEncryption = NO`、文面は `ios-privacy.md`）。未入力なら埋めるだけ
6. Team `BM744XMK6M`、Bundle `com.sollahiro.BlueTicker`、アプリ ID `6807425773` は新規発行しない。Release entitlements（App Attest production、CloudKit `iCloud.com.sollahiro.BlueTicker`、Push）もこの導入で足したり外したりしない

Release Archive は HAPIS 本番 + App Attest production。Internal TestFlight でも TestFlight 配信なら Attest は production。初回で HAPIS `enforce` が拒否したら、そのときだけ Deployment Preparation を TestFlight and App Store に上げ、Submit は足さない。

### 運用

1. iOS 変更は PR → GHA `ios` 緑 → `main`（マージ品質は GHA。Xcode Cloud はマージゲートにしない）
2. `main` に `Apps/BlueTicker` の差分が入ると Xcode Cloud が Archive → Internal TestFlight。同じ `main` に続く iOS push は Auto-cancel
3. Internal で実機確認（Release は開発ラボ無し、HAPIS ゲートウェイ固定）。同じコミットの再実行や `main` 以外を載せるときだけ Manual Start - Branch

## 決めたこと

| 項目 | 方針 |
|---|---|
| 画面構成 | iPhone（compact 幅）はタブバーの無い 1 画面（`StoryHomeView`）。上に「最近、有報・半期報が出た会社」のレール、その下にリスト（ウォッチリスト）、画面下に検索ボタン。会社のアイコンを押すとその会社のストーリー（`StoryViewer`）を開く。銘柄面への push（`NavigationStack`）と社名ピルは廃止（2026-12）。大画面（regular 幅。iPad・iPhone Duo の内側など）は従来どおり `ホーム` / `リスト` のタブ（`RegularHomeView` / `RegularListView`）。条件検索・ファンド・保有資産管理・設定タブは置かない |
| ホーム上部 | ナビゲーションバーもロゴも置かず、「最近、有報・半期報が出た会社」の見出しから始める（白抜きロゴは 2026-12 に廃止。アセット `YuhoLabLogo` は残してある） |
| レールの出し入れ | 上からレール（「最近、有報・半期報が出た会社」の見出しごと）、「リスト」の見出し、リストの順に置き、スクロールするのはリストだけ（見出しは動かない。リストは見出しの下で切れ、見出しの上に裏は見えない）。レールが出ている間はリストをスクロールさせない（VoiceOver のときだけは動かせる）。リストの上で 36pt（遊び）上へ動かすと Haptic（中）を鳴らし、指を離すのを待たずにレールを隠し切ってリストだけにする（レールの高さを 0 へ縮める。リストは先頭の行が見えたまま）。リストがスクロールするのは隠したあとから。隠したあとはリストの先頭で 36pt 引き下げると同じく Haptic を鳴らして出し切り、リストを先頭へ戻す。先頭で引き下げている間（弾んでいる間も）は引き下げた量だけ中身を戻し、リストの行は動かさない。出したあとも、弾んで先頭へ戻り切るまではスクロールを止めず、止まった時点でリストを先頭に置き、引き下げた量の戻しも 0 に戻す（途中で止めると、行が上へずれたまま固まることがあった）。リストが短くても引き下げられるよう、リストはいつも弾ませる（`scrollBounceBehavior(.always)`） |
| キーワード検索 | 画面下の検索ボタン（Liquid Glass のカプセル「会社名・銘柄コードで検索」）を押すと全面の検索を開き、すぐ入力できる。入力欄は画面下（欄内 `xmark.circle.fill` でクリア、右にバツ（`xmark`、ガラスの丸）で検索を閉じる）。未入力なら「最近見た会社」、入力中は「検索候補」（`GET /v1/companies?q=`、280ms debounce）。0 件は「該当する会社はありません」。候補を選ぶと検索候補の並びでストーリーを開き、左右のスワイプで前後の候補へ移れる（「最近見た会社」は選んだ 1 社だけ）。リストのスクロールでキーボードを閉じる |
| ストーリー | 上から、カードの位置を示す細いバー、見出し（丸いアイコン・社名・「コード · 業種」、右にブックマークと閉じる。有報の提出日は出さない）、Overview（`売上高・純利益`〜`利益率` のカードだけ（セグメント・地域を含む）。`資本効率` から後ろのカードでは出さない。最大 5 行）、分析カード 1 枚（財務のカードは既定ではグラフだけ。数値の表は上へのスワイプで下から出す。下の「ストーリーの数値の表」）、カードの下の案内 1 行（最後の会社の最後のカードの「右をタップで閉じる」だけ。数値の表の出し方（「上へスライドで数値の表」）は案内に出さない（2026-12-16 に外した）。株主構成カードを外したので、株主構成から会社を開く経路と「…に戻る」の案内・ボタン・スライドも 2026-12-16 に消した。次の会社へ進むときは何も出さない）。カードは `売上高・純利益`・`利益率`・`セグメント別売上高`・`地域別売上高`・`資本効率とEPS`・`キャッシュ創出力`・`財務の健全性`・`従業員数` の順（`キャッシュ創出力` は銀行・保険・証券では出さない。2026-12-25 に `設備投資とフリーCF` から替えた）（2026-12-24 に `利益率` を 2 枚目へ移し、`EPSと純利益` を `EPS` に改名。以下は経緯（2026-12 に名前を見直し、EPS を独立カードにした。2026-12-13 に `EPSとROE` を `EPSと純利益` に替え、`設備投資と減価償却` を足した。2026-12-16 に 8 枚へ組み直し、`セグメント別売上高`・`地域別売上高` を `利益率` の前へ、`設備投資と減価償却` を `設備投資とフリーCF` へ替え、`従業員数` を外した。区分の見出しは付けない）。セグメント・地域は内訳を読み終えて中身が無いと分かった会社では飛ばす（位置のバーからも外す）。タップは左 1/3 で前のカード、それ以外で次のカード。触らなければ 45 秒で次のカードへ自動で送る（上の位置のバーのうち今のカードの 1 本が、送るまでの時間に合わせて満ちていく。タップ・スワイプでカードや会社が変わると数え直す。指で動かしている間・説明のシートを開いている間・数値の表を出している間・アプリが裏にある間・VoiceOver を使っている間は止める。最後の会社の最後のカード、株主構成から開いた会社の最後のカードでは送らず、閉じもしない）。カードの下に続きがあるときは、下端を、下ほど強くぼける（すりガラス）表示にする（2026-12-16。最初は背景色へのグラデーション）。カードのスクロール領域は画面の一番下（ホームインジケータの下）まで伸ばし、下端の案内の 1 行とぼかしはその上に重ねる（下に黒い帯を残さない。後ろを縮めるための切り抜きは `clipShape` だと View の枠（safe area の内側）で切れて帯が残るので、画面の端まで広げた `mask` にした。ぼかしは背景色で塗らず、下の内容が透ける。下の 96pt ほどに、軽いぼかしとうっすら暗いグラデーション（黒の 35% まで）を重ねる。2026-12-16）。ぼかしはカードを開いた瞬間から出す（スクロール位置が分かるのを待たない）。出すか消すかは、同じ会社・カードを前に開いたときの判定（中身が収まる・末尾にいる）で決め、まだ測っていない初回は続きがあるものとして出す（収まる短いカードの初回だけ、一瞬出てすぐ消える）。消えるときだけ 0.2 秒で薄くする。カードの中身がホームインジケータの上に収まるときは、カードをスクロールさせない（下の余白の分だけ動いて、上へ引き上げて数値の表を出すときにカードが一緒に動いてカクつくため。2026-12-16）。左右のスワイプで別の会社へ移ってから戻ったときは、その会社で最後に見ていたカードを開く（タップで次の会社へ進むときは最初のカードから）。最初のカードで左をタップすると前の会社、最後のカードで右をタップすると次の会社（最後の会社なら閉じる）。左右のスワイプで会社ごと送り、下へのスワイプ（カードのスクロールが先頭のとき）で閉じる。開閉はストーリー全体を画面と同じ縦横比の角丸の枠として動かす（`StoryCardFrame`）。開くときは押したアイコンの位置から枠が広がって全画面になり、同時に透明から不透明になる（広がりきるより先、広がる時間の 4 割ほどで不透明になる）（検索から開いたときは少し小さい枠から広がる）。レール・リストから開いたときは、押した会社の丸いアイコンが縁から抜け出して、ストーリーの見出しの会社アイコンの位置と大きさへ移る（`StoryHeroIcon`。移っている間は見出しのアイコンを隠し、ストーリーを開いている間はレール・リストの縁の中を空ける）。下へスワイプしている間は枠が指に付いて動き、下げるほど小さく（最小 0.5 倍）角が丸くなる。下げている間ストーリーは透けず、後ろは黒い幕のままでホームは見せない（指を離して閉じ始めると、ストーリーが丸へ縮み始めるのと同時に幕が薄くなってホームが見えてくる。真っ黒のまま縮むコマは作らない）。開く途中は後ろのホームを暗くしない。130pt まで下ろすと指を離さなくてもそのまま閉じ始め、110pt 以上下げるか勢いよく払って離しても閉じる。閉じるときは、その位置から見ていた会社のアイコン（開いたレールかリスト）へ縮みながら消え（縮み始めは透けず、枠が画面幅の半分ほどまで縮んだら透け始め、アイコンの大きさに近づく頃にはほぼ消えている。透け方は時間ではなく枠の大きさで決める）、見出しのアイコンは下へスワイプしている間もストーリーの見出しに付いたまま動き、閉じるときはストーリーから離れず、縮んでいくストーリーと同じ動きで同時にレール・リストのアイコンの位置へ入る（アイコンは透けない。見ている会社のロゴは先に読み込んでおき、移るアイコンに最初から出す）でストーリーから離れて、レール・リストのアイコンの位置へ移る（アイコンは透けない）。開く動きは約 0.15 秒、閉じる動きは約 0.12 秒（滑らかさより速さを取る）。足りなければ全画面へ戻る。閉じるボタン・最後の会社の最後のカードで右タップも同じ縮み方（全画面から）。アイコンが画面に無い・検索から開いたときは画面の中央へ縮む。開く並びは、レールからはレールの並び、リストからはリストの並び、検索候補からは候補の並び、「最近見た会社」からはその 1 社だけ。操作の説明は重ねて出さない（初回の説明は 2026-12 に廃止）。カードは銘柄ページと同じ部品（`AnalysisView.swift` の各 Section、`SegmentSection` / `RegionSection`、`MajorShareholdersCard`）を 1 枚ずつ縦スクロールの中に置く。1 画面に 1 枚なので、カードの角丸の背景は付けない（`analysisCardChrome = false`）。次の会社のデータは先に取り始める。レール・リストに出た会社は、開く前に最初のカードの分（財務と Overview）を読み込んでおき（`StoryPrefetcher`）、開いた瞬間から中身を出す |
| ストーリーの数値の表 | 財務のカード（`売上高・純利益`・`利益率`・`資本効率`・`EPS`・`設備投資とフリーCF`・`財務の健全性`・`従業員数`）は既定ではグラフだけを出す（2026-12-14）。カードのスクロールが末尾（中身が画面に収まっているときを含む）で上へ 60pt 引き上げると、指を離すのを待たずに数値の表を OS のシート（`sheet`。高さは中身に合わせた `presentationDetents(.height)`、取っ手あり）で下から出し、Haptic（UIKit の衝撃フィードバック、medium）を鳴らす。iOS 26 のシートは画面の左右と下端から少し離れた、角の大きく丸い Liquid Glass のカードになり、下端は画面の下端の近くまで下りる（株価アプリのニュースのシートと同じ。カードの下の案内は隠す）。2026-12-15 に自前のカード（`overlay` に置き、safe area やウィンドウの大きさから測って下げる形）から OS のシートに替えた。自前のカードは実機で下に隙間が残った。表を出している間は、後ろの画面を少し奥へ小さく（0.94 倍、角を丸める）する。表は指に付けて下げる・外をタップするなどの OS の操作で隠し、隠すときも引き上げたときと同じ Haptic（medium）を、シートが下がり始めた時点（指で引き下げ始めた・外をタップした）で鳴らす（2026-12-15）。後ろの画面はシートが下がり始めた時点で元の大きさへ戻し始める（OS が `isPresented` を戻すのはシートが消えきった後なので、それを待つと戻りが遅れる。2026-12-15。シートの中の `SheetDismissObserver` が `viewWillDisappear` で知らせる）。指で引き下げてやめたときは縮め直し、次の引き下げでまた鳴らす。カード・会社が変わると表は隠す。表を出している間は自動送りを止める。VoiceOver はアクション「数値の表を出す／隠す」。表の中身は `YearValueTable`（表の見出し「数値」は出さない。ストーリーのカードでは `yearValueTableLarge` で文字を一段大きくする：値は title3、項目名は body、単位と「上期」は subheadline。全画面の数値表などほかの場所は値が body、項目名が subheadline、単位と「上期」が footnote）。年を行（新しい年が上、直近 5 期。`売上高・純利益` は上期だけの年度があればその 1 行を足す）、項目を列にし、最新年は太字、マイナスは赤。金額は列ごとに全年度で共通の単位（単位は項目名の下）。項目は `売上高・純利益` が売上高・純利益・純利益率、`利益率` が事業利益・利益率・前年差（銀行は業務純益・業務粗利益÷経常収益・業務純益÷経常収益と読み替える。2026-12-25）、`資本効率とEPS` がカードのグラフと同じ率の指標（ROIC か ROE。銀行は ROE）・EPS・純利益、`キャッシュ創出力` が営業CF・減価償却費・設備投資・リース返済・フリーCF・ネットキャッシュ（同じ単位。リース返済の行が無い会社は 0）、`財務の健全性` が事業会社は自己資本比率・有利子負債÷純利益・ネットキャッシュ、銀行は CET1 比率か国内基準の比率と有利子負債÷純利益、保険は ESR と有利子負債÷純利益。項目は全画面の数値表と共通（`AnalysisTableRows`） |
| ブックマーク | ストーリー見出しの右。未追加 `bookmark` / 追加済み `bookmark.fill`（青）。押すと上端に「この銘柄をリストに追加しました／リストから削除しました」をガラスの帯で約 2 秒出す（VoiceOver は読み上げ）。追加はリストの先頭。株価チャートのボタンは置かない |
| 銘柄ページ（分析結果） | 大画面の右ペイン（`RegularTickerPane` → `AnalysisView`）。1 枚の縦スクロールに上の分析カードを並べる。入力は `GET /v1/companies/{code}/waterfall` 1 本。グラフは Swift Charts、年度は古い順に左から右、目盛り線は破線。`レポート` は廃止 |
| 会社アイコン | iPhone のホーム・ストーリー・検索（検索候補・最近見た会社）は丸（`StoryCompanyIcon`）。ロゴは白地に余白（一辺の 16%）を付けて丸に収め、端まで色がある画像は丸で切り抜くだけ。ロゴが無い会社は水色の丸に社名の頭文字（紺）。レール・リストのアイコンは縁で囲う：その会社に未読の有報がフィードにあれば青から水色のグラデーション、無ければグレー。大画面の一覧と見出しは角丸四角・白背景（画像の周りに一辺の 8% の余白。端まで色がある正方形の画像は敷き詰める） |
| App Icon | Icon Composer の `Apps/BlueTicker/BlueTicker/AppIcon.icon` をターゲットのリソースに直接載せる（`ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`。`Assets.xcassets` に `AppIcon.appiconset` は置かない）。ライト・ダーク・ティントは `.icon` 側で指定する。差し替えは Icon Composer で開いて保存し直す。`assets/blt-icon/` は旧アイコンの原本。アプリ内の B マーク（`BrandMark` / `BBMark`、`bb_mark.png`）は廃止 |
| 社名表示 | 検索結果・銘柄ヘッダから「株式会社」を除く。「ホールディングス」で言い切るときだけ HD（直前の「・」も付けない）。途中の「ホールディングス・アンド…」は触らない |
| 最低対応 OS | iOS 26.0。`IPHONEOS_DEPLOYMENT_TARGET` はプロジェクト側だけに置き、ターゲットは継承させる。iOS 26 の UI 作法（透過タブバー、ツールバー操作の Liquid Glass、`safeAreaBar` 等）をそのまま使い、`if #available` で古い OS に分岐させない。CI の `macos-26` 既定 Xcode 26.6 に iOS 27 SDK は無いので、27 へ上げるのは 27 専用 API が要るときだけ |
| 背景 | 株価アプリ風のダーク。シェルはほぼ黒、カードは背景から浮かぶ濃いグレー、リスト行・コントロールはカードより黒寄り（`Theme.shell` / `Theme.card` / `Theme.control`）。紺の `#16446F` は使わない |
| 履歴 | ストーリーで開いた会社をクライアントローカル（`UserDefaults`、最大 30 件）に残す（`CompanyHistory`）。iPhone は検索の未入力時に「最近見た会社」として出す |
| 条件 | Screen。ホームの検索（未入力）に 6 プリセットの条件一覧。押すと条件検索結果一覧。結果一覧の上部に 17 業種のタブ（アイコン＋業種名）を横スライドで置き、複数選択・全解除できる。選んだ業種はアイコンだけに縮む。業種を変えるとその場で引き直す。業種の選択は条件一覧の件数にも効く（見出しに選択中の業種アイコン）。DualRangeSlider は出さない |
| インタビュー | 構想。銘柄カードからは外し、ロードマップに残す |
| 画面の文言 | 平易な言葉にし、説明は最低限にする（2026-12-27）。画面では「会社」と呼ぶ（「銘柄コード」はそのまま）。売上高・純利益、利益率、従業員数は、値が 1 つも無い会社ではカードごと出さない。エラーは、404 はサーバーの文、429 は混雑の文、圏外は通信の確認、ほかは「読み込めませんでした。少し待ってから、もう一度お試しください」にそろえる |
| 分析の各区分 | `売上高・純利益`（旧 業績）は売上高と純利益を別々のグラフにし（それぞれ見出しの右に単位、年度の文字は下に 1 段）、通期 5 年度の棒を上期（塗り）と下期（斜線。下期 = 通期 − 上期）に分けて積む（2026-12、`/waterfall` の `h1_sales` / `h1_net_profit`）。最新年度が上期だけの会社は右に上期の棒を足し、年度の下に「上期」と添える（`latest_h1`）。通期と半期の切り替えは置かない。上期と下期で黒字・赤字が違う年（日産 25/03 の純利益など）は、上期を細めの塗り、下期を上期の上端から通期まで積んだ太枠にし、枠を上期の端より少し先まで伸ばして上期を包む（斜線は、通期が下期と同じ側にあるときは 0 を越えた側、通期が上期と同じ側に残るとき（東京海上 HD 26/03 の純利益のように下期の赤字が上期の一部を打ち消す年）は上期の端から通期までの下期の区間に、上期の棒に重ねて引く。2026-12-15）。上期の値が無い年度は通期の塗りの棒 1 本。隣の年の棒の間は、上期どうし・下期どうしを半透明の帯でつなぐ（2026-12-14。セグメント別売上高の年の間の帯と同じ曲線。上期は濃いめ、下期は薄め。上期だけの年度へは上期の帯だけ。黒字どうし・赤字どうしをつなぎ、赤字の帯は赤。黒字と赤字はつながない。黒字・赤字が違う年の下期は上期を包む太枠の端から帯を出す。上期の値が無い年度にはつながない）。縦軸の目盛りの文字が目盛りの幅に入らないとき（「-10,000」など）は縮めて入れる。赤字は赤。凡例は上期・下期の 2 つだけ（赤字と太枠の下期は凡例の項目にしない。赤字の説明文は 2026-12-27 に外した）。数値の表は通期の値で、上期だけの年度は上期の値に「上期」と添える（純利益率も上期の純利益 ÷ 上期の売上高）。`利益率`（2026-12-17 に `利益率`（旧 収益構造）から替えた）は、売上高に対する粗利率・事業利益率・純利益率（`gross_profit_margin`・`business_profit_margin`・純利益 ÷ 売上高）の重ね合わせ面グラフ。面は積み上げず 0 からそれぞれ重ね（奥から粗利率 → 事業利益率 → 純利益率。半透明の面に上辺の線）、横軸の年の下は年度だけ（売上高は 2026-12-24 に外した）。年をタップするとその年を選び（既定は最新。縦の点線と各層の点）、凡例の右にその年の値を出す。赤字は 0 の下に描き、点を赤にする。売上原価・販管費を開示しない会社（NTT など）は事業利益を作れないので、営業利益率と純利益率の 2 層にする。値のある層だけ出し、1 層も無ければグラフを出さない。0 の基準線は、全グラフで共通の実線（`ChartStyle.zeroLine` / `zeroLineStroke`）にして、点線の目盛り線より目立たせる（2026-12-17）。凡例は項目ごとに改行して縦に並べる（名前が切れないように。2026-12-17）。数値の表は事業利益（営業利益）・粗利率・事業利益率（営業利益率）・純利益率で、全画面の表も同じ。API の要因分解のフィールド（`sales_change_impact` など）は残すが、アプリでは使わない。`資本効率とEPS`（2026-12-25 に `資本効率` と `EPS` を 1 枚にまとめた。上に率の折れ線と右軸の％、下に EPS の棒と左軸、年の軸は共通で、線と棒は重ねない。横の点線は引かず、右軸は上の段、左軸は下の段の範囲だけに縦の軸線と内向きの短い目盛りを引く（新聞の形。2026-12-25）。率の軸は 0 を含め、率がマイナスの会社だけ 0 の位置に細い実線を引く。マイナスの年の点は赤で、そこにつながる線は指標の色から赤へのグラデーション。潜在株式調整後 EPS・継続 EPS は出さない。以下の 2 段落は指標の決め方と経緯）。`資本効率`（旧 経営効率）は推移の折れ線。ROIC がある会社は ROIC だけ、無い会社は ROE、銀行は ROE（銀行は 2026-12-25 に RORA を外した。2026-12-24。ROIC が一部の年だけ欠ける会社は ROIC のままで、欠けた年は空ける）（銀行は `sector` が銀行業のとき ROIC を「RORA」と表示する。API キーは `roic` のまま）（マイナスも描く。未算出の年は点も線も描かない。値は凡例に直近値を添える）。`EPS`（旧 EPSと純利益。2026-12 に資本効率から独立。2026-12-13 に線を ROE から純利益に替え、ROE は `資本効率` だけに出す）は EPS の棒（赤字は赤）だけのグラフ（2026-12-24 に、純利益の前年比と株数の減少率の折れ線を外した）。潜在株式調整後 EPS・継続 EPS の最新値の表示は 2026-12-25 に外した。有報の推移表で一部の年度の分割・併合の遡及修正が抜けている銘柄（富士通 22/03 のEPS 924円など）は、純利益 ÷ EPS の比が分割倍率（2・3・4・5・6・8・10・20・25・50・100 とその逆数）に近く、BPS が同じ向きに動き、発行済株式数の比が 1 か倍率と同じときだけ、古い年度の EPS を倍率で直し、補正した年度のラベルの下に小さな「補正」の印を付ける（文章の注記は出さない）（`SplitAdjust`。純利益が無い年度、1.5 分割など小さい倍率、増資・株式交換は補正しない。上場前の純利益が届かない新規上場直後の銘柄は注記だけ）。旧「ROE のデュポン分解」（純利益率・総資産回転率・財務レバレッジ）を置き換えた。材料は `/waterfall` の `net_profit` と、`/shares` の `history` の EPS（`/waterfall` の `eps` は使わない。`/shares` が取れない会社や history に無い年度は EPS を出さない）。history の EPS は有報の推移表の値で（上の補正を除き）、年度の対応は `years_ago` ではなく最新年度の決算期末から数えた年・月で合わせる。最新年度の書類 ID が history と違うときは EPS を出さない。EPS が無い会社はカードに EPS の開示が無い旨だけを出す。分析の各グラフは、データが無いとき「未集計」「未算出」「未取得」などの文言を出さず、そのグラフ自体を出さない（内訳の棒の中の「未取得」の文字も出さない。地域別が取得できないときの「未取得」カードは出す）。ROE・ROIC の前年差の要因分解は出さない。`キャッシュ創出力`（2026-12-25 に `設備投資とフリーCF` から替えた）は年ごとに営業CFとフリーCFの棒を 2 本並べ（フリーCF＝営業CF−設備投資−リース返済（財務CF）。`lease_repayment`。財務CFにリース返済の行があれば会計基準を問わず引き、無い会社は 0。旧 `cfc` は使わない。赤字のフリーCFは 0 の下）、期末のネットキャッシュ（`net_cash`）の折れ線を同じ目盛りで重ねる。内訳の切り替えは無い。目安の線は引かない。営業CF÷総資産は出さない（2026-12-25）。銀行・保険・証券はカードごと出さない。`財務の健全性`（旧 資金配分）は折れ線 2 枚。1 枚目は比率の推移（事業会社は自己資本比率 `equity_ratio`、銀行は `cet1_ratio` か `domestic_capital_ratio`（値が入っている側）、保険は `esr`）。銀行・保険は取り込み前は開示が無い旨を出す。銀行は規制の最低（CET1 4.5%、国内基準 4%）を点線で引き、ほかに目安の線は引かない。2 枚目（2026-12-24）は有利子負債 ÷ 純利益（有利子負債が純利益の何年分か）の折れ線で、赤字の年は点を描かず、薄い赤の縦帯と「赤字」の文字を出し、前後の黒字の年の点を点線で結ぶ（値の欠けた年は帯も点線も出さない。2026-12-25）。直近値が赤字なら「赤字」と出す。ネットキャッシュは `キャッシュ創出力` で出すので、このカードには出さない（2026-12-25）。`資本効率とEPS` の指標の説明文（ROE・ROIC・EPS。その指標が出ている銘柄にだけ出す）は両端揃え（最終行は左揃え。`JustifiedText`）。数値の表のネットキャッシュ `net_cash`（現金 − 有利子負債）は事業会社だけ。全画面の数値表の項目はストーリーの数値の表と同じ（`売上高・純利益` は営業利益に代えて純利益率。`利益率` だけ売上・利益率・販管費の要因の行を足す。営業利益だけの会社は足さない）。金額はカード内で共通の単位にそろえる（同じ表の金額の行は、行ごとではなく表全体で 1 つの単位にする。例: 営業利益と前年差をどちらも億円）。単位は万・億・兆の 4 桁ごと（1 億円未満は万円、1 兆円未満は億円、1 兆円以上は兆円。2026-12-24。判定は `Apps/BlueTicker/AmountScale`）。丸めて桁が溢れるときは上の単位にする（9,999.5 万円 → 1.0 億円）。小数は 1 桁まで（兆は 10 未満、万・億は 100 未満のときだけ）。共通の単位は最大値で決め、最小の年が 1 未満になるときは 1 つ小さい単位にする（下げた単位の最大値が 5 桁以内のときだけ）。負の値は絶対値で単位を決め、0 は「0」。米ドル・ユーロも同じ梯子（億ドル）。1 株あたり金額は対象外。`従業員数`（労働生産性）は 2026-12-16 に結果画面から外し、2026-12-20 に復活した（最後の 9 枚目。2026-12-25 から `資本効率とEPS` と同じ 2 段の形で、上に従業員あたり売上高（売上高 ÷ `employees`）の折れ線（右軸）、下に従業員数の棒（左軸））。

説明文は 2026-12 に減らした。銀行の `sales` は経常収益なので、`売上高・純利益`・地域別（報告セグメントが地域の会社を除く）・`従業員数` の見出し・凡例・表は「経常収益」と出す（2026-12-25）。折れ線は実際の値を超えない曲線（単調な補間）でつなぎ、赤字の年をまたぐ点線だけ直線にする（2026-12-25）。従業員数のグラフの軸と凡例も、軸の一番上が10万人以上のときは「万人」（未満は「人」。小数1桁まで。数値の表は「390,927人」のまま）。金額は5桁にせず単位を上げて小数1桁で書く（表も同じ。上げると0でない値が「0.0」になる表だけ下の単位。2026-12-25）。グラフの金額の単位は軸の最大の目盛りで決め（下の単位に下げない。10,000万円は1.0億円）、凡例も軸と同じ単位で書く（軸の単位で「0.0」になる値だけ値ごとの単位）。グラフの単位は軸のすべての目盛りに付け（例「1.5兆円」「0億円」「200円」。2026-12-25）、表は見出しに付け、グラフの凡例は全カードで同じ形（項目ごとに改行し、印・名前・「値（年度）」。値は最新の年度（`売上高・純利益` は上期の棒があっても最新の通期。2026-12-26）、利益率だけはタップで選んだ年度。名前は灰色、値は白で、マイナスと赤字は赤。2026-12-25）にし、軸の説明・小見出し（「事業利益の推移」など）・操作の説明は出さない。事業利益の i ボタンのシート（`ProfitBridgeExplainer`）は文章ではなく、その会社の最新の年の数字で図にする（売上を原価・販管費・事業利益に分けた帯、粗利＝売上×粗利率の面積図で売上要因と利益率要因、販管費の前期・当期の棒、前期→3要因→当期のウォーターフォール）。銀行（`sector` が銀行業）は `ProfitTerms` で呼び名を変える（売上高→経常収益、売上総利益→業務粗利益、販管費→営業経費。要因名は経常収益要因・粗利益率要因・営業経費要因。カード名の事業利益はそのまま）。シートには銀行の呼び名の対応表を足す |
| セグメント・地域カード | 銘柄ページの縦スクロールで `利益率` の次に置く 2 枚。どちらも棒は `積み上げ`（金額）と `100%`（各年の合計を 100% にそろえた構成比。縦軸は %、棒の上の数字は合計金額）をカード右上（見出しと同じ行）のアイコンのセグメントコントロール（`chart.bar.fill` と `percent`）で切り替える（既定は積み上げ。マイナスの区分がある会社は 100% が定まらないので切り替えを出さない）。切り替えてもカードの高さは変えない（注記は出さない。マイナスの区分がある会社だけ「0から下向きに積む」の一行）。年の棒をタップするとその年を選び（選んでいない年の棒は薄く、年ラベルは太字。既定は最新期。VoiceOver は上下スワイプで年を選ぶ）、棒の下の表をその年の内訳にする。表は年ごとに重ねて置き、いちばん行の多い年の高さにそろえるので、年を変えても高さは変わらない。（2026-12-20 から、報告セグメントが地域の会社の地域グラフは `GET /waterfall/geography` の読み替えた年（`segment_rows` / `geo_links`）で、地理タグのつなぎの帯つき多年度にする。取れないときは最新年度の1列。）（2026-12-20 から事業別は最新年度の `GET /breakdown?axis=segment` だけで組み、`/waterfall/segment` は使わない。次の年次積み上げ棒・年ごとの表の記述は旧仕様。）`セグメント別売上高` は `GET /waterfall/segment`（`metric=external_sales`、直近 5 期。取れた分だけ）の外部売上の年次積み上げ棒と、選んだ年の表（セグメント・売上高・構成比・利益と合計。合計の行に構成比は出さない。利益は `GET /breakdown?axis=segment` を各期の `doc_id` で並列に引いた値、消去・全社を除く。取れない年・区分は「—」。売上高・利益の単位は全年度で共通。名前は折り返して全部見せ、数字の列は右に揃える）。`地域` は `GET /breakdown?axis=geography` を各期の `doc_id` で並列に引いた年次積み上げ棒と、選んだ年の表（地域・売上高・構成比と合計。合計の行に構成比は出さない。地域の分け方はその年のまま出す）。棒は 0 の線を太く明るく引く。年の間の帯はセグメントだけで、サーバーが `reorg_flows[]` で返した組にだけ行き先の色の薄い面を引く（無いサーバーでは引かない。`restated` はより薄く、`split` は棒の中央どうしを同じ太さの細い帯にする。太さは移った金額を表さない。同じ棒に帯が複数あれば端を相手の棒の値の比で分ける）。`reorg_ends[]` の区分は棒に「終了」、`reorg_splits[]` の区分は「分割」、`reorg_basis_changed` の年は年ラベルの下を「分け方変更」にする。地域は帯を引かない。再編で複数の旧区分が 1 つの新区分に統合されたときは、過去の年の旧区分を 1 本に合算する（旧区分のどれかが同じキーで新しい年にも続くときは合算しない。続く区分を、新設の区分にまとめて色・名前を取り違えないため）（統合元は `reorgs[]` の `merge`。無いサーバーでは、前年のどの行ともつながっていない行を統合元とみなす。分割は集約しない。帯はまとめた棒に付け替える）。split / regroup / replace（`reorgs[]` の組）は、旧区分どうし・新区分どうしを隣り合わせに積む（組の棒に「再編」は出さない）。`reorg_links[]` がある年は、旧区分を移り先（いちばん大きい移り先）の位置に積んで同じ色にし、移り先の分からない旧区分は上に積んで最新期の凡例に無い色にする。`reorgs[]` が無いサーバーでつなげない行（`prior.decision=reorg`）は棒の中に「再編」、前年に対応する行が無い行は「新規」、消えた行は「終了」。地域のつなぎはラベルが前年と同じときだけ。範囲内で地域別が無い年（`missing_years[]`）は、その年の連結売上高の灰色の棒 1 本にする（前後の年の積み順はその年を飛ばして合わせ、棒の中の印は出さない。表の下に灰色の印と「内訳なし（全体の売上高）」の凡例を出す）。銀行（`sales_basis=bank`）はセグメントの表の見出しを「業務粗利益」にし、表の下に「銀行のため、一般企業の売上高に代えて業務粗利益を表示しています。」の一行を出す。表の列見出しは縮めずに同じ大きさ（caption）でそろえ、単位は名前の下の行に置く（例「業務粗利益」「（十億円）」）。単一セグメント・地域別の開示なしのカードは理由を一行で出す。区分が 1 つだけ・未算出（404）・地域がセグメントそのもの（`segment_basis=geographic`）の会社ではカードを出さない。取得は棒 → 利益 → 地域の順に、取れたところから出す（全部そろうのを待たない）。資産・設備投資は開示が揃わないので出さない。配置・つなぎ・集約・表の計算は `Apps/BlueTicker/SegmentBreakdown`（`swift test`）、描画は `BreakdownCards.swift`（`Canvas`） |
| 株主構成カード（旧 大株主） | 2026-12-15 に外した（大株主データ `relations` の廃止に伴う。作り直す予定は無い）。ストーリーの `shareholders` カードも外した。株主構成から別の会社を開く入口（`openCompany`）も無くなり、ストーリーの戻り先の積み上げ（`stack`）は常に空（残りの戻り操作は未整理） |
| 事業利益 | 売上総利益 − 販管費。分解の下部に「開示されている営業利益と一致しない場合がございます。」 |
| 既読 | ストーリーで会社を開いた時点で、その会社のフィード上の書類（`docId`。有報か半期報告書）を既読にする（`StoryReadState`、`UserDefaults` に最大 1,000 件）。新しい有報・半期報告書が出れば `docId` が変わるのでまた未読になる。レールは 1 社 1 つ（いちばん新しい書類）にして未読を前・既読を後ろに並べ、並べ替えはストーリーを閉じたとき（とフィードが更新されたとき）だけ行う。リストの並びは既読で変えない |
| 近くの本社 | v1 から外す（位置情報も HQ API も無い） |
| ウォッチリスト | クライアントの SwiftData。同じ Apple ID の端末へ iCloud（CloudKit、コンテナ `iCloud.com.sollahiro.BlueTicker`）で同期する。有報LAB API（HAPIS / blt-server）へは送らない。1 本のリスト。iPhone はホームのレールの下に見出し「リスト」（右には何も出さない）。丸いアイコン（縁つき）・社名・銘柄コードを 4 列（横向きは 8 列）で並べ、ホームと一緒に縦にスクロールする。空なら「まだリストに追加された会社はありません」。押すとリストの並びでストーリーを開く。同じ銘柄は 1 件（旧版の口座別の行はリスト表示時に並びが上の 1 行へ畳む）。保有（株数・取得単価・証券会社・口座）は持たない。編集モードは置かない。タイルを長押し（0.3 秒）してドラッグすると並べ替え。システムのドラッグ＆ドロップや SwiftUI のジェスチャをタイルに付けると、終了が通知されない・スクロールを妨げる・ボタンに長押しが取られる、の問題が出たため、`UIScrollView` に `UILongPressGestureRecognizer`（`LongPressDragBridge`。スクロールと同時認識。動かさずに離しても終わりが届く）を直接付けている。タイルはボタンにせず、タップで開く。持ち上げたカードは不透明 100% で指に付いてきて、元の場所は空白（半透明の仮表示は出さない）。離すとカードが空いた場所へ滑り込む（ゴミ箱の上なら縮んで消える）。カードが他のタイルに重なると入れ替わり（アニメーション）、`sortOrder` を振り直す（iCloud 同期）。持ち上げ・入れ替わり・ゴミ箱へ入る・削除で Haptic（UIKit のフィードバック生成器）。ドラッグ中はスクロールを止め、画面下の検索ボタンの代わりに丸いゴミ箱のアイコン（文字なし）を出す。そこへ離すと削除（VoiceOver はタイルのアクション「リストから外す」）。iPhone の業種プルダウンは 2026-12 のストーリー型ホームで廃止（大画面のリストは従来どおり）。起動時に概要・分解・Overview を先読みし、解析キャッシュを 7 日持つ |
| 解析キャッシュ | 概要・分解・Overview の REST 応答を端末 Caches に保存（標準 6 時間。ウォッチリスト銘柄は 7 日）。期限切れでも通信失敗時は最後の成功応答を出す。サーバーが 404 を返したら捨てる。応答の単位・形が変わったら置き場所の版（`ResponseCache.formatVersion`、現行 v2＝金額が円）を上げ、旧版は起動時に捨てる。検索はキャッシュしない。Feed は下の「Top feed」の端末保存を使う。会社アイコンは取れた画像を端末 Caches に 7 日持つ（配信に `Cache-Control` が無いため）。iOS は Core をリンクしないので `CacheManager` は使わない |
| バージョン・開発ラボ | iPhone は Debug だけホームのスクロール末尾に「バージョン x.y.z (ビルド n)」（アーカイブ・Release では出さない。2026-12）。免責・プライバシー・利用規約はアプリ内に出さず、App Store 用の公開ページ（Cloudflare Worker `workers/legal/`、URL は `ios-privacy.md`）。サーバー切替・発行者 URL は出さない。Debug だけその上に開発ラボ（ローカル / HAPIS 本番）。開発ラボの会社（キヤノン、トヨタ自動車、守谷輸送機工業、ファーストリテイリング、ジャパンエレベーターサービスHD）は通信なしで開ける（リストには入れない）。設定タブは復活させない |
| 会社行 | 社名と銘柄コード。業種は銘柄コードの横にアイコン＋業種名（TOPIX-17）をコードと同じグレーで出す（色分けしない）。社名は最大3行 |
| 業種タグ | `search_companies` の `sector`（例: 富士フイルムは `化学`）。Feed からの遷移は `CompanyRef.sector` が空なので、銘柄面は `GET /v1/companies/{code}/financials` の `sector` で補う |

## 要因の ±（分解）

投資に詳しくない人向け。棒の色と符号は「その要因が前年差をどちらへ動かしたか」だけを示す。行を選ぶと、緑ならプラス、赤ならマイナスの一文を出す。計算式は現行どおりその下に置く。売上・回転・レバレッジは、開示粗利率が無くてもサーバーが事業利益+販管費からマージンを出すことがある。逆転は報告マージンではなく、ドライバー増減と寄与の符号が食い違うときだけ判定し、「変化が押し上げ／押し下げ」と逆転の一文を出す。

| 要因 | 説明 | + | − |
|---|---|---|---|
| 売上要因 | 売上が増えたか減ったかが、利益にどれだけ効いたかです。 | 前年に比べて、売上が増えて利益を押し上げました。 | 前年に比べて、売上が減って利益を押し下げました。 |
| 利益率要因（事業利益） | 同じ売上でも、原価のあとに残る利益の割合が変わった分です。 | 前年に比べて、仕入れや製造の効率が良くなり、同じ売上から残る利益が増えました。 | 前年に比べて、原価がかさみ、同じ売上から残る利益が減りました。 |
| 販管費要因 | 人件費・家賃・広告費などの経費の増減が、利益に効いた分です。経費は増えると利益が減ります。 | 前年に比べて、経費が減り、利益が増えました。 | 前年に比べて、経費が増え、利益が減りました。 |
| 利益率要因（ROIC） | 事業に使っているお金に対して、どれだけ利益を出せるかが変わった分です。 | 前年に比べて、同じお金でもより多く稼げるようになりました。 | 前年に比べて、同じお金でも稼げる額が減りました。 |
| 回転率要因（ROIC） | 事業に使っているお金を、どれだけ効率よく売上に変えられたかが変わった分です。 | 前年に比べて、同じ資金でより多くの売り上げを出せました。 | 前年に比べて、資金を効率よく活用できませんでした。 |
| 純利益率要因 | 売上のうち、最終的に株主の手元に残る利益の割合が変わった分です。 | 前年に比べて、売上に対して残る利益の割合が上がりました。 | 前年に比べて、売上に対して残る利益の割合が下がりました。 |
| 回転率要因（ROE） | 会社の資産全体を使って、どれだけ売上を出せるかが変わった分です。 | 前年に比べて、資産の使い方が良くなり、同じ資産でも売上が増えました。 | 前年に比べて、資産の使い方が悪くなり、同じ資産でも売上が減りました。 |
| レバレッジ要因 | 借入などを使って、自分たちのお金（自己資本）に対する収益をどれだけ膨らませたかの変化です。プラスが必ずしも良いとは限りません。 | 前年に比べて、借入などの比率が上がり、自己資本あたりの収益を押し上げました。 | 前年に比べて、借入などの比率が下がり、自己資本あたりの収益を押し下げました。 |

## 画面と既存 Feature

| 画面 | Feature | 備考 |
|---|---|---|
| ホーム | Feed Update / Search | iPhone は「最近、有報・半期報が出た会社」のレール（丸いアイコンを横に並べる。社名と提出日 M/D）＋リスト＋画面下の検索ボタン。Feed は公開 RSS（下の「Top feed」）から取り、直近 2 週間（JST の今日を含む 14 暦日）の有報（120）・半期報告書（160）と、期間に関係ない直近 10 件を出す（RSS も有報と半期報告書だけで、直近 14 日の窓＋期間に関係ない直近 10 件。上限 200 件）。保存の無い初回の取得中だけ見出し右端に `ProgressView`。保存も取得結果も無い・0件なら一文だけ出す。大画面は左に検索、右にフィード |
| 条件検索 | Screen | ホームの検索から。6 プリセットの条件一覧 → 17 業種タブ付きの結果一覧。件数・結果は `GET /v1/screen/snapshot`（`screen_index` 全行）を端末内で絞る。取れないときだけ `GET /v1/screen`。全社 `financials` はクライアントで絞らない |
| リスト | （クライアント） | ウォッチリスト 1 本。iPhone はホームのレールの下に 4 列の丸いアイコン。長押しドラッグで並べ替え、下のゴミ箱へドラッグで削除。大画面はリストタブ。Debug だけ末尾に開発ラボとバージョン |
| 概要 | Summary | 年次の水準値。未集計は 404 |
| 分解 | Waterfall | 行タップで要因分解。事業利益は売上差 / 粗利率差 / 販管費差。資本効率は ROIC・ROE の重ね折れ線、EPSと純利益は EPS の棒と純利益の折れ線、設備投資と減価償却は 2 本の棒。事業利益の要因を選ぶと、緑／赤に応じた一文と計算式（と可能な範囲で計算に使った数値）を出す |
| インタビュー | Report（構想） | ロードマップ。本来クライアント責務 |

## 条件（Screen）

> **廃止（2026-11-15）**: サーバーの `GET /v1/screen` / `/v1/screen/snapshot` と、アプリの条件検索（`ScreenView`・`ScreenSnapshotStore`・`ScreenSnapshot` パッケージ）は撤去した。以下は経緯の記録で、現行の仕様ではない。

ポンチ絵の業種チップは Screen の一部だけ。完成形のレイアウト再現は求めない。

アプリ側の制約（サーバー許可リストは `ScreenMetric`。BLT-49）:

- 業種は横スクロール 3 段のチップで複数選択。セクション見出しは「業種を選ぶ」。各段は自然幅で敷き詰める。楕円。選択時は緑枠・薄緑地・緑文字、非選択は一律グレー地の白抜き。見切れマスクの半径はセクション枠の半径から内側オフセットを引く（outer r = inner r + padding）。リスト行の業種タグも選択時と同じ緑枠スタイル。市場チップは出さない。未選択と全選択は `sector` を送らない。1 業種は `sector=` 完全一致。2 業種以上は AND にせず、カンマ区切りの `sector=` 1 リクエストでサーバーの IN 検索（OR）に任せる（ソート・件数もサーバー側）
- DualRangeSlider・指標の詳細トグル・`ScreenMetricFilter` 組み立て UI は出さない。フローは業種（任意）→ プリセットタップ → 結果 → 銘柄
- プリセットは 6 つ。セクション見出しは「こんな企業を探す」（件数の読み込み中は見出し右端に `ProgressView`）。行はラベル（優良=青 / 成長=橙 / 安定=緑 / 高CF=ティール / 改善=ゴールド / 高還元=パープル。業種タグと同形の枠）+ 1 行の説明文（「高収益で財務が健全な企業」など 15 字前後、1 行に収める）。右端に該当件数（スナップショットを端末内で数える。下の「スナップショット」。取れないときだけ `GET /v1/screen` の `matched`（`limit=1`。業種変更から 400ms debounce。6 件揃ったらタブ往復では取り直さない（欠けたら次の表示で再試行）。未選択・全選択は 6 リクエスト。9 業種以上の部分選択は件数を出さない））。クライアントが `GET /v1/screen` の min/max + `sort` desc に写す（閾値は整数、ネット D/E は 1 桁。ソートはプリセットごとにフィルタで必ず非 null になる指標を選ぶ — 高還元は `payout_ratio`、それ以外（改善を含む）は `roic`。ソート指標が null の行はサーバーが落とすため。改善を `roic_cagr_3y` で並べると上位 10 件中 9 件が 3 期前 ROIC < 0 の赤字回復銘柄になる（2026-09 本番相当データ。`roic` 順では上位 50 件中 9 件）ため、変化幅は条件だけに使う）:
  - **優良**: `roic_min=10`、`operating_margin_min=8`、`net_de_max=0.5`。成長フィルタなし
  - **成長**: `sales_cagr_3y_min=10`、`operating_margin_min=5`、`roic_min=8`。CAGR 上限なし
  - **安定**（旧 健全成長）: `sales_cagr_3y_min=5`、`roic_min=12`、`net_de_max=0.3`
  - **高CF**: `cfo_margin_min=10`、`fcf_min=0`（`min` は包含比較なので「FCF > 0」の近似）、`roic_min=8`
  - **改善**: `operating_margin_cagr_3y_min=3`、`roic_cagr_3y_min=2`、`roic_min=8`。3 期年平均変化幅（pp/年。前年差は 1 年のブレを拾いすぎるため不採用）。変化幅だけだと該当の約 6 割が 3 期前 ROIC < 0 の赤字回復銘柄になるため、到達水準を `roic_min=8` で縛る（2026-09 本番 financials で 277 → 136 社、赤字回復は 162 → 30 社）
  - **高還元**: `payout_ratio_min=40`、`payout_ratio_max=60`。`payout_ratio` は直近 3 期の年次性向の算術平均（screen-v4。最新 FY 単年は残さない）。高効率案は優良と重複するため採用しない
- 結果行の指標は会社アイコンの左端から業種タグの右端まで使う（社名左端には揃えない）。短い 4 指標（優良・成長）は 1 行。項目名・数値が大きい安定・高CF・改善は 2×2 のまま。高還元は上段に配当性向3年平均と 3年推移（項目名と数値は同一行）、下段に営業利益率 / ROIC / ネットD/E。欠測は `—`（CAGR が null でも YoY に落とさない）:
  - **優良**: ROIC / 営業利益率 / ネットD/E / 売上CAGR（1 行）
  - **成長**: 売上CAGR / 営業利益率 / ROIC / ネットD/E（1 行）
  - **安定**: 売上CAGR / ROIC / ネットD/E / 営業利益率（2 行）
  - **高CF**: 営業CFマージン / FCF（`autoYen`、符号で色分け）/ ROIC / ネットD/E（2 行）
  - **改善**: 営業利益率 年変化 / ROIC 年変化（`+1.2pp/年`）/ ROIC / 営業利益率（2 行）
  - **高還元**: 上段は項目名グレー・数値色付きの 2 行（同一行に `配当性向3年平均` `XX%` / `3年推移` `XX%→XX%→XX%`。高低の優劣は付けないため色帯なし、数値は accent。項目名・数値とも縮小しない。1 行に入らなければ数値だけ次行）/ 下段 営業利益率 / ROIC / ネットD/E
- 理由はプリセット条件の短い言い換え（ブラックボックスのスコアではない）。プリセット行の脚注と結果セクションの footer に出す。チップは出さない
- `APIClient.screen` とサーバー許可リストの配線は残す。UI がスライダーを出さないだけ
- サーバー許可リスト（12 指標。screen-v3 で 6 → 12。screen-v4 は `payout_ratio` の意味を最新 FY 単年から直近 3 期算術平均へ差し替えるだけでキーは増やさない。旧 `operating_margin_yoy` / `roic_yoy` は物理列だけ nullable で残し、許可リスト・書き込み・応答から外す）: `sales`（サイズ。UI プリセットでは使わない）/ `operating_margin` / `roic` / `roe`（API は残す。UI では絞らない）/ `net_de` / `sales_cagr_3y` / `cfo` / `cfo_margin` / `fcf` / `operating_margin_cagr_3y` / `roic_cagr_3y` / `payout_ratio`
- 銀行業（Summary の銀行判定。`DepositsLiabilitiesBNK` または EDINET 提出者業種＝銀行業）は `roic` / `net_de` / `roic_cagr_3y` が null（2026-10-12）。null 行はソート・フィルタで落ちるため、ROIC 順の既定ソートと `net_de_max` 条件の結果に銀行は載らない
- 3 期売上 CAGR `sales_cagr_3y` は `screen_index` の派生列。最新 Summary 年から売上 > 0 の直近 3 期を取り、`((latest/oldest)^(1/2) - 1) * 100`。3 期に満たなければ null。Summary の `years[]` には CAGR / YoY キーを足さない
- screen-v3 の派生列（いずれも ingest 時に Summary から派生。Summary の同義語と単位・符号は揃える）: `cfo` = 営業 CF（格納は百万円、応答は円）。`cfo_margin` = cfo ÷ sales × 100（%）で sales ≤ 0 は null。`fcf` = cfo − capex（格納は百万円、応答は円。営業CF＋投資CFとは別物）。`operating_margin_cagr_3y` / `roic_cagr_3y` = 3 期年平均変化幅（pp/年、直近の非欠測 3 期で（最新 − 最古）÷ 2。利益率・ROIC は負やゼロ跨ぎがあり得るため幾何 CAGR ではなく pp の年率変化。期の選定は `sales_cagr_3y` と同じで 3 期に満たなければ null）
- screen-v4: `payout_ratio` は最新 FY 単年を残さず、直近 3 期の年次性向（各期 `dividend_ss` ÷ `net_profit` × 100）の算術平均に置き換える。3 期とも定義できるときだけ。欠ける・赤字（net_profit ≤ 0）・配当行無しはその期を null とし平均も null（無配と未抽出を区別しない。特別配当も区別しない。SS 当期帰属を採り CF 実払いは使わない）。表示用の年次系列 `payout_ratio_3y`（古→新、不足は先頭 null、許可リスト外）は `payout_ratio` を投影するときだけ `items[]` に載せる
- 対象は最新 FY の Summary 水準値だけ。YoY / Waterfall / Breakdown / Notes は混ぜない
- 業種チップの候補はクライアント側の表示用カタログ。`GET /v1/companies?sector=` は足さない

Screen REST は `GET /v1/screen`（`screen_index` 読み取り。`sector` 完全一致 + `<metric>_min` / `<metric>_max` の AND + `sort` / `order` / `limit`（既定 `roic` / `desc` / 50、上限 200））。許可リストは上の 12 指標。応答は `items[]`（メタ + core4 + フィルタ / ソートに使った指標。`payout_ratio` 投影時は `payout_ratio_3y` も）と `returned` / `matched` / `sort`。索引未生成（0 行）は 404、フィルタ 0 件は 200 で空配列。iOS 条件検索はスナップショットが取れないときだけこれを呼ぶ。`screen_index` は財務 ingest 直後に 1 社ずつ派生更新し、公開床（servable）の `company_financials` は現行 fin-vN 一致を問わず次回 ingest で投影する（列定義変更後の手動一発は `blt-ingest screen-rebuild`。`screenIndexVersion` = `screen-v4`。`fin-vN` は上げない）。skills カタログには載せない。

### スナップショット（`GET /v1/screen/snapshot`）

- 中身：`screen_index` 全行（約 3,700 社）を列形式で返す。`schema_version`（形の版、`screenSnapshotSchemaVersion` = 1）/ `screen_version`（`screenIndexVersion`）/ `count` / `code` / `name` / `market` / `sector` / `period_end` / `metrics`（許可リスト 12 指標すべて。指標名 → 行と同じ長さの配列、null は null）/ `payout_ratio_3y`（行ごとに長さ 3、古→新）。code 昇順。数値は小数 4 桁に丸める（閾値との比較で境界がずれるのは 0.00005 未満の行だけ）。索引未生成は 404、DB 非接続は 503。skills カタログ・MCP には載せない
- 検証子：本文の SHA-256 を強い `ETag`。`If-None-Match` 一致は 304（本文なし）。`Cache-Control: private, no-cache`
- 端末内検索（`Apps/BlueTicker/ScreenSnapshot`）は `GET /v1/screen` と同じ規則：業種は完全一致の OR（空は全業種）、範囲は両端含む AND、フィルタ・ソート対象が null の行は落とす、同値はコード昇順、結果は 50 件
- サーバー：本文と ETag は起動時と 1 時間ごと（`Api.screenSnapshotRebuildIntervalSeconds`）に裏で作り置きし、リクエストはそれを返すだけ（作り置きが無いときだけそのリクエストで作る）。手元から ingest した直後に反映したいときはサーバーを再起動する
- 表示：アプリ起動時に先読みする。保存済みがあれば通信せずに件数を出す（業種変更も debounce なし）。表示のたびに条件付き GET（前回の取得から 1 時間以内は送らない）。304 は取得時刻だけ進め、200 は保存を差し替えて数え直す。結果画面も同じ保存から引く。件数と結果画面の同時取得は 1 本にまとめる
- 失敗時：保存済みの分を使い続ける。版違い・列の長さ不一致・途中で切れた本文は失敗扱いで保存を差し替えない。保存も取得もできなければ `GET /v1/screen` に戻す
- 保存：本文と `ETag` / 取得時刻を Caches の `blt-screen/v1/screen-snapshot.json` に 1 ファイル（`ScreenSnapshotStore`）
- 解析・検索・再検証の判定は `Apps/BlueTicker/ScreenSnapshot`（Linux / macOS の `swift test`）。アプリはそのソースを直接コンパイルする

## 認証

iOS は公開 REST のクライアント。privileged にしない。トークン / Service Token は埋め込まない。`HAPIS_API_TOKEN` も consumer JWT として使わない。アプリに Cloudflare Access の JWT / OTP / Service Token は載せない。

| 経路 | 方針 |
|---|---|
| Release | HAPIS ゲートウェイ + App Attest。起動時からゲートウェイ固定。設定操作は不要（トークンはサイレント mint / refresh） |
| Simulator | ローカル stub。既定 `http://127.0.0.1:3000`。同じ Wi-Fi の `http://<MacのIP>:3000` も無認証・Attest なし |
| 開発 / agents | ローカル、または実機の HAPIS 本番（App Attest）。本番の疎通確認はスモークトークン |

**Release** は起動時から HAPIS ゲートウェイ固定。同じ Bundle ID の Debug UserDefaults は読まない。**Debug** のサーバー切替・発行者 URL はホーム末尾の開発ラボ。本番公開扉は HAPIS。MCP は製品認証に使わない。

### HAPIS consumer mint（クライアント）

公開 URL（秘密ではない。ハードコードしてよい）:

| 役割 | URL |
|---|---|
| 発行者（制御面） | `https://hapis.sollahiro.workers.dev` |
| 本番ゲートウェイ（API base） | `https://hapis-yuholab-production.sollahiro.workers.dev` |

- `GET /v1/consumer/challenge` — App Attest の mint / attest / assertion のたびに取る（単回使い切り。stub mint では呼ばない）。応答 `challenge` は 32 バイトの unpadded base64url
- `POST /v1/consumer/sessions` — 201 で `token` / `refresh_at` / `expires_at`
  - **Simulator / Debug ローカル:** ボディ `{}`（stub）。challenge は叩かない。本番制御面は `ATTEST_MODE=enforce` なので stub mint は拒否する（`missing_attest`）
  - **Release および Debug の「HAPIS 本番」:** App Attest 証拠。`attest.key_id` + `challenge` + `client_data` + 初回は `attestation`、以降の remint は `assertion`
- `POST /v1/consumer/token/refresh` — まだ有効な Bearer。期限の約 5 分前（`refresh_at` / `refresh_in`）にサイレント refresh。期限切れは remint（401 `token_expired`）。refresh は JWT のみで Attest しない。blt-server / Vapor には consumer JWT を付けない
- ゲートウェイへの REST だけに Bearer を付ける。発行者以外の上流へ consumer JWT を送らない
- **Release** の API base / 発行者はハードコード（ゲートウェイ + `hapis.sollahiro.workers.dev`）。アプリ内では切り替えない
- **Debug** の「HAPIS 本番」がゲートウェイを API base にし、App Attest を使う（`blt.hapis.attestMode=appAttest`。起動時に読むので切替後は再起動）
- Attest / トークン失敗: 制御面の mint / refresh は一時失敗を 2〜3 回。ゲートウェイの 401 `token_expired` は 1 回 remint。だめならキャッシュ表示 + 柔らかい「一時的に更新できない」。ハードブロックしない。Attest なしの緊急トークンは出さない（Simulator で App Attest 未対応なら失敗する。Simulator 検索はローカル stub で動く）

#### App Attest 証拠（Release / Debug の HAPIS 本番 / `blt.hapis.attestMode=appAttest`）

`DCAppAttestService`。鍵 ID は発行者 origin と App Attest 環境（Debug `development` / Release `production`）ごとに Keychain（JWT とは別）。Apple Team / Bundle はクライアントに秘密として置かず、enforce 時に制御面へ載せる。

`client_data` は常に challenge 埋め込み JSON（UTF-8、sorted keys）`{"challenge":"<GET /v1/consumer/challenge の値>"}`。challenge は attest / assertion のたびに取り直す。**hash は経路で分かれる**（HAPIS サーバーの verify 契約）:

| 経路 | Apple API | `clientDataHash` |
|---|---|---|
| 初回 mint（attestation） | `attestKey` | `SHA256(decoded challenge bytes)`（32 バイト raw。base64url 文字列や `client_data` JSON ではない） |
| 以降の remint（assertion） | `generateAssertion` | `SHA256(UTF-8 client_data JSON)` |

どちらも sessions には同じ `client_data` JSON を載せる。assertion はサーバーも JSON hash。attestation だけ raw challenge bytes。

1. 初回 mint: `GET /v1/consumer/challenge` → decoded challenge bytes の SHA256 で `attestKey` → sessions に `key_id` / `attestation`（base64url CBOR）/ `challenge` / `client_data`
2. 以降の remint: 新しい challenge を取り、`client_data` JSON の SHA256 で `generateAssertion` → sessions に `key_id` / `assertion` / `challenge` / `client_data`
3. 鍵は sessions 受理まで assertion に使わない。`attestKey` 失敗は同じ未登録鍵で再 attest。`attestKey` 成功後に sessions が落ちたら新しい鍵で attest（Apple は同じ鍵を再 attest できない）
4. 制御面の mint 一時失敗は challenge + 証拠を取り直して再送する（同じ attestation / assertion は使いまわさない）。challenge GET は mint の再試行に含め、内側で三重化しない。refresh は同じ JWT リクエストを再送してよい
5. 鍵が無効なら捨て、challenge を取り直して attest
6. 本番 `ATTEST_MODE=enforce` 時の subject は `app_attest:<keyId>`（サーバー）。今は stub なので `stub:<keyId>` になり得る
7. challenge の `expires_at` はサーバーが拒否する。クライアントは毎回取り直すだけで、TTL の事前判定はしない
8. Debug stub で発行したトークンを App Attest 経路（Release、または Debug 上書き再起動）に持ち込んだときは refresh せず取り直す。サーバー `attest_mode` は live stub でも `stub` なので、局所 `clientMintMode` で判定する
9. 鍵レコードは `client_data_hash_contract_version`（現行 `1` = attest が challenge bytes）。欠落や古い版は Keychain から捨て、次の mint で新しい `attestKey` をする。assertion の JSON hash は変えない。hash 契約をまた変えるときはこの版を上げる

Debug 実機で Attest を試す: 開発ラボの「HAPIS 本番」（既定で App Attest）。`APIClient.shared` は起動時に provider を固定するので、切替の反映には再起動。Release は常に App Attest。Entitlements: Debug `development`、Release `production`。

段階 B のトークン: TTL 約 1 時間。期限の約 5 分前にサイレント refresh。残り 60 秒超なら手元のトークンで即リクエストを出し、refresh は裏で 1 本だけ走らせる（リクエスト経路で制御面の往復を待たない）。残り 60 秒以下は refresh を待つ。

### Top feed（公開 RSS）

- 取得元は `https://feed.yuholab.com/blue-ticker/edinet-filings.xml`（`workers/feed-rss`。毎日 19:15 JST 生成）。HAPIS・トークン・オリジン・Neon を通らない。`/v1/feed/updates` へはフォールバックしない。鮮度は 1 日 1 回
- 表示：ホームを開いたら端末に保存済みの RSS を解析してすぐ出す。裏で `If-None-Match` / `If-Modified-Since` 付きの条件付き GET を送り、304 は取得時刻だけ進め、200 は保存を差し替えて画面を更新する
- 間隔：前回の取得から 1 時間（RSS の `max-age`）以内は再検証しない。フォアグラウンド復帰時も同じ条件で再検証する
- 失敗時：保存済みの分を出し続ける。途中で切れた本文（`</rss>` が無い）は失敗扱いで、保存を差し替えない
- 保存：生の XML と `ETag` / `Last-Modified` / 取得時刻を Caches の `blt-feed/v1/edinet-filings.json` に 1 ファイル（`FeedRSSStore`）
- 行：銘柄コードは `<category domain="jp:sec_code">`、社名はタイトルのコード括弧より前、提出日は `pubDate`（JST）。アイコンは `<media:thumbnail url>` を `CompanyRef.iconURL` に渡し、無い会社は `CompanyIconLoader` の拡張子プローブ。業種は銘柄面が `financials` の `sector` で補う
- 対象は直近 2 週間（JST の今日を含む 14 暦日、`FeedRSS.topFeedDays`）の有報（120）・半期報告書（160）と、期間に関係ない直近 10 件（`FeedRSS.topFeedMinimum`）。RSS 自体が有報と半期報告書だけ（訂正・四半期は載らない。半期は 2026-12 に追加）だが、アプリ側も 120・160 以外が混ざれば出さない。RSS 側も 14 日窓＋直近 10 件なので、閑散期も 10 件出る。RSS の窓は UTC 暦日なので、JST の窓より最大 1 日ぶん広く、端はアプリで切る
- アイコンは画面に入った行の `.task` から取る
- 解析と再検証の判定は `Apps/BlueTicker/FeedRSS`（Linux / macOS の `swift test`）。アプリはそのソースを直接コンパイルする

### ゲートウェイの同時実行（`HAPISOriginGate`）

HAPIS の制限は 60/分のレートで同時数ではない。interactive（検索 / 銘柄面）は 3 本まで並列に出し、銘柄面の financials / overview / waterfall を直列にしない。先読み（ウォッチリスト）は 1 本ずつ 4 秒間隔で、interactive が流れている・待っている間と、最後の interactive から 2 秒間は出さない。スロットが空いたら待ちを全員起こして条件を再確認させる（先頭だけ起こすと、その 1 本が間隔待ちで眠っている間に空きが使われない）。mint / refresh はスロットを取る前に済ませる。

### Mac / Simulator 手動スモーク（この PR では必須にしない）

非 macOS 環境と、手元に Mac が無いラウンドではシミュレータ E2E を要求しない。単体は `Apps/BlueTicker/HAPISConsumer` の URLProtocol / HTTP mock（DeviceCheck は mock）。アプリの型検査は GitHub Actions `ios` ジョブ。Mac があるときの確認:

1. Debug → ホーム末尾の開発ラボ → ローカル（`http://127.0.0.1:3000` または LAN `http`）で検索できること（Bearer が付かない）
2. Debug → ホーム末尾の開発ラボ → トヨタ自動車。通信不要。ストーリーが開き、見出しの右にブックマークと閉じるが出ること。隣の社名は見出しの 1 行の確認用（リストには入らない）
3. Simulator では HAPIS 本番を使わない（App Attest 不可）。実機 Debug の HAPIS 本番、または Release で名称検索（`7203` など。200 で BLT JSON）
4. プロキシで確認: ゲートウェイへ `Authorization: Bearer eyJ…`。発行者の mint/refresh（と Attest 時の challenge）以外に JWT が流れないこと
5. プロセスを殺して再起動しても、期限内なら mint せず検索できること。Keychain のトークンを捨てると sessions が再発行されること
6. Release は開発ラボを触らず検索できること（API base は HAPIS ゲートウェイ。Release はアプリ内にバージョンを出さないので、TestFlight で確かめる）。Xcode の Run（Debug）の既定はローカル stub。実機で本番 HAPIS を叩くときは Release、または Debug の「HAPIS 本番」+ 再起動

#### 実機 App Attest（後で。Simulator では不可）

本番 `ATTEST_MODE` は enforce。実機 Release（または Debug の「HAPIS 本番」。ただし Debug の Attest 環境は `development` で、本番 HAPIS の既定 `APP_ATTEST_ENVIRONMENT=production` とは合わない）:

1. Release は開発ラボを触らず検索できること。Debug で試すときはホーム末尾の開発ラボ → HAPIS 本番（切替後は再起動）
2. プロキシ: `GET /v1/consumer/challenge` のあと `POST /v1/consumer/sessions` に `attest.key_id`・`challenge`・`client_data`（`{"challenge":…}`）と、初回は `attestation`、2 回目以降は `assertion`
3. Debug のトークン破棄後の再検索は assertion（同じ key_id）。App Attest 未対応なら「一時的に更新できない」で、空の stub mint には落ちない
4. Simulator / ローカルは Attest も consumer JWT も付けない


## 未決

- `インタビュー` の経営者 / アナリストは有報セクションか LLM か（カードはロードマップ）
- アカウント設定（有料・ウォッチ同期が要るときだけ）。免責・プライバシー・利用規約は App Store 用の公開ページ。開発ラボとアプリ内のバージョン表記は Debug 限定
- ウォッチリストの「新着」を、その銘柄の新規有報としてよいか
- Screen REST を skills カタログに載せるか（BLT-49。listed drain 後でも別判断）

## Figma の途中

Starter の MCP 月次上限で、銘柄ヘッダのコードと分解の一文は未描き。探索の近くの本社削除、名称検索の新着削除、タブ／ヘッダの語、リストのコード、富士フイルム業種は反映済み。条件面は Figma 未完成のまま実装してよい。

## 関連

`architecture.md` · `financials-summary-separation.md` · `api-auth.md` · `public-api.md` · `ios-privacy.md`
