# レーンG 作業記録（RSSearch / RKBooks / notectl）

設計の正本は DESIGN.md 版3.2。ここには、やったこと、設計との食い違い（要判断）、設計に無くて補った点、未実装と未検証を書く。

## 1. やったこと

| 置き場所 | 中身 | 試験 |
|---|---|---|
| `Packages/RSSearch`（Foundation＋SQLite） | 全文索引（FTS5、CJK は 2 文字組）、折り畳み（NFKC・小文字・異体字セレクタ）、一致した範囲、まとめ検索、手書き索引の**継ぎ目** | 22 件＋ベンチ |
| `Packages/RKBooks`（Foundation＋RSFormat＋RSSearch） | 配送の検証（理由を構造化）、取り込み、版の更新と実際の差、`kocr://` の解決、本の中の検索 | 14 件＋ベンチ |
| `Tools/notectl`（Python 3.13、依存なし） | 検証、op の追記（テキスト・問答・画像・undo）、型とスキルの改訂、運び方の差し込み、Markdown の書き出し、配送の検証と目録作り | 130 件 |

### レーンA に委ねたもの: 手書き索引の実体

`RSSearch/Handwriting.swift` にあるのは継ぎ目（`HandwritingRequest`・`HandwritingTranscript`・`HandwritingTranscriber`・`HandwritingIndex`）だけである。
**認識の実体（PKStrokeRecognizer、または LLM による代替）と、いつ認識し直すかの判断は、レーンA が実装する。** 結果を `HandwritingIndex.documents` に渡して
`SearchIndex.replace` すれば、ほかの文と同じように検索できる。

### 2 つの実装を突き合わせた結果

notectl は RSFormat などの規則を Python で書き直しているので、同じ入力を両方に渡して答えを比べた（使った道具は使い捨てで、リポジトリには無い）。

| 比べたもの | 件数 | 差 |
|---|---|---|
| 表示の文字列（SMD）、分数インデックス、9 種の形の検査、op の再生と undo | 無作為に 84,600 | 無し（見つかった 2 つのずれは直した。型の `origin.bbox` は §2 の 4） |
| 配送の検証（理由・場所・期待値・実際の値まで） | 壊した配送 1,500 | 無し |
| notectl が書いたシートと型を Swift で読む | 書き込みのコマンド一通り（`redo` とスキルを除く） | 無し |
| 運び方の差し込みの検査 | 6,000 | notectl が見逃すもの 26、余計に断るもの 26（どちらも §3） |

リポジトリに残る突き合わせは次の 2 つ。どちらかの実装を変えたら、両方の試験を走らせること。
- `Packages/RKBooks/Tests/RKBooksTests/Fixtures/delivery-cases.json`（43 例）を、RKBooks と notectl の両方が試験に使う。
- notectl の試験は、`all20` の全ブロックの表示の文字列が RKTypeset のレイアウトの `text` と一致することを確かめる。

`Tools/notectl/tests/vocab.json` は、RSFlow の `FlowVocab.json` を書き出した写しである。語彙を変えたら取り直す。

### 速さ（この開発機の release。目標の合否は実機で測る）

| 測ったもの | 結果 | 目標 |
|---|---|---|
| 検索（50 冊・893 万字） | 本の中 20〜57 ms、全体 52〜152 ms | 200 ms（P19） |
| 検証（5,100 ブロック・100 MB） | 0.61 秒 | — |
| 取り込み（検証と索引を含む） | 0.71 秒 | 2 秒（P4） |
| 変化が無いときの走査／写しから開く | 0.05 ms／22 ms | — |

## 2. 要判断（設計を決めてほしいもの）

1. **CHANGELOG.md が「生成物」だと、スキルを直した理由が残らない**（§7.0 と §7.11）
   型の理由は `pattern.json` の `changelog` にあるが、スキルの理由は CHANGELOG.md にしか書く場所が無く、作り直すと消える。notectl は型の行だけを作り直し、`〔スキル …〕` の行は残す。
   アプリも同じ作り直し方をしないと、アプリが作り直したときに消える。案: スキルにも `changelog.json` を置く。INDEX.md・CHANGELOG.md の書式も設計に無いので、RSFlow のものにそろえた。
2. **配送の「不合格」と「警告」の線引き**（§8.2〜§8.4 は重さを書いていない）
   - 不合格: G5 が `accepted` 以外、知らない `type`、`level` の無い見出し、`f<seq 4 桁>-<順番>` でない fig_id、つながらない参照（章・図・`cont`）、重なったキー、`text` と合わない `sha256`。
   - 警告（取り込む）: G5 の記録が無い、章の範囲の重なりや `capture` の外、本文の順でないブロック、`changes` と実物の不一致、目録に無いファイル、`timing` の誤り。
3. **適用する前の更新でも、図と音声は新しくなる**
   本文（`delivery.json`・`book.json`・`blocks.jsonl`）は取り込んだ時点の写しを使うので、ユーザーが更新を受け入れるまで変わらない。図と音声は大きいので写さず、配送フォルダを直接読む。だから同じ名前で差し替わった図は、受け入れる前から新しい方が見える。
4. **RSFormat の `Schema.validate(.pattern)` は、候補の型にも `origin.bbox` を求める**
   RKBible は、登録した型にだけ求める。矩形の無い候補は RSFormat の検査に落ちる。notectl は RKBible に合わせた。RSFormat 側（レーンC）を緩めるのがよい。
5. **§3.4 の名前のうち、そのまま置けなかったもの**
   Swift ではモジュールと同じ名前の型を置くと参照があいまいになるので、`RKBooks.validateDelivery` は `DeliveryValidator.validate`、`RKBooks.importBook`・`resolve`・`searchBook` は `BookLibrary` にある。`SourceResolver` プロトコルはどのパッケージにも無いので、まだ準拠していない。
6. **形式の決まっていないファイル**: `vault.json`（`vault_id` だけ確かめる）、`_system/devices/<id>.json`、`akapen/marks.json`（JSON として読めるかだけ）、`qa.cites`（URI の配列とした）、`qa.targets` の印刷ブロック（`{"kind":"block","ref":"rs://sheet/…"}` とした）。

## 3. 設計に無くて補った点

### RSSearch
- 2 文字組は `蒸気圧` → `蒸気`・`気圧`・`圧`（最後の 1 文字は単独）。1 文字の検索も前方一致で拾える。英数字は単語のまま。
- 文は自前で切り、FTS5 の分かち書き器は `unicode61` でなく `ascii` にした（`unicode61` は切り終えた組をもう一度切る）。
- ひらがなとカタカナは区別する。全角・半角・大文字・小文字は区別しない。
- 0 件のときに条件を緩める検索（`relaxes`）は、指定したときだけ。
- 索引は作り直せるものなので、版が違えば消して作り直す。壊れた索引は `SearchError.corrupted`。`quick_check` は 0.6 秒かかるので、既定では走らせない。
- Linux の Foundation は NFKC で半角カナの濁点を合成しないことがあり、正準合成をもう一度かけている（Apple の環境では何も変わらない）。

### RKBooks
- 1 つでも届いていないファイルがあれば、ハッシュは調べずに「受信中」とする。目録が先に届いて前の版のファイルと合わないときも、手元に前の版があれば「受信中」。初めての配送の途中で合わなければ、契約どおり不合格になり、次の走査で直る。
- 続きのブロック（`cont`）は、代表のブロックにまとめて 1 つの段落として読む。続きのキーを指す URI も代表に解決する。
- 更新で変わったブロックは、`changes` を信じずに手元の版と比べて求める。
- 目次・巻末索引・図のブロックは、本の検索の索引に入れない。
- `chapter_id` は null でよい（表紙や目次）。
- OS が置くファイル（`.` で始まるもの、`desktop.ini`、`Thumbs.db`）は目録の外にあっても見ない。

### notectl
- **書き込み**: 自分の端末の `ops/<device>/<session>.jsonl` に、1 回の起動で 1 ファイル・1 グループを書く。隣に書いてから名前を変えるので、書きかけは同期されない。知らない op や知らない大版のシートには書かない。`--dry-run` で書く前に op を見られる。
- **端末の ID** は最初に書くときに決め、設定（Windows は `%APPDATA%\notectl\config.json`、ほかは `~/.config/notectl/config.json`）に残す。消すと、前に書いた行為を既定の `undo` では取り消せなくなる（`--grp` を指せばできる）。
- **`add-qa` は答えも必須**。`queued` のカードを書くと、アプリが前面に来たときに費用のかかる送信をするため。
- **流れへの差し込み** は §5.6 どおり対象の直後。場合分けの 1 つなど、要素を指したときは、それを含むブロックの後ろに入れ、アンカーは要素に付ける。版の無いリージョンと、場所を決めない `add-text`・`add-image` は、自由領域の今あるものの下に置く（高さは字数からの見積もり）。
- **`patterns commit`** は、手で直した `pattern.json`・`skeleton.json` を今の版の写しと比べ、違えば版を上げ、理由・写し・一覧をそろえる。`stats` だけの違いは改訂にしない。型の検査は main に入ったレーンH の規則（`uri` に矩形まで含む、`origin.more`）に合わせてあり、レーンH の在庫 20 件も、このブランチの在庫 20 件も通る。
- **`flow patch`** が確かめるのは、形・指す先・名前・担い手と確かめ方まで。引数の型と、事象から決まる `$` 変数はアプリの検証（§15.4.10）に任せるので、まれに書けてもアプリが採用しない差し込みがある（無作為の 6,000 件で 26 件）。逆に、`do` が配列でない編集は、RSFlow は空とみなして受けるが、notectl は断る。
- **`delivery seal`** は R11（手作業の配送）用。受入の記録（G5）は前の目録から引き継ぐだけで、作り出さない。`changes` も載せない。
- **`export-md`** は §4.15 の書式。手書きは文字起こしが無いので本数だけを出す。シートの中（`view/`）には書かない。

使い方（Windows の PowerShell でも同じ）:

```
uv tool install ./Tools/notectl          # または uv run --project Tools/notectl notectl …
notectl validate --vault <ReadingSheet のフォルダ>
notectl info b0042 --blocks              # リージョン・版・bid を見る
notectl add-text b0042 "ここが要点" --region ch03 --quote 飽和蒸気圧 --nth 1 --at 0,11
notectl add-qa b0042 --region ch03 --after b12 --q "なぜ？" --a -      # 答えは標準入力から
notectl patterns commit pt-20261229-0c06 --reason "右の図を L に"
notectl skills add-rule kumihan "結論の式は枠で囲む" --case cs-20270102-0003
notectl flow patch b0042 --file edits.json --reason "章末に絞りたい"
notectl delivery check books/b0042 --json
```

終了コードは、0＝よい（警告はあってよい）、1＝問題があるか失敗した、2＝使い方の誤り。

## 4. 未実装

- `matchScreenshot`（貼った画面の写しを本の箇所に結びつける。Vision が要るので担当外。文字の照合も含めて手つかず）。
- シート（印刷本文・問答・拾い・テキスト）と PDF を索引に入れる側。`SearchDocument` の種類は用意してあるが、作るのは RKSheet／RSApp になる。
- notectl: PDF 文書（`.pdfdoc`）、インクの中身（inkc）の検証、型の `applications`・`proposals`・`cases`、運び方のパターンそのものの改訂（`flow.json` は手で直して `validate` にかける）。
- notectl は起動のたびに小さなログを 1 つ作る。数が増えたときにまとめる仕組みは、設計（F-22）にも実装にも無い。
- 配送の検証は、一覧（`state`）と取り込み（`importBook`）で 1 回ずつ、計 2 回走る。

## 5. 未検証

- **Windows の実機と iCloud for Windows**。notectl を動かしたのは Linux だけである。文字コード・改行・別ドライブへの書き出しには手を打ってあるが、試していない。
- **iOS・macOS・Xcode でのビルド**。Swift のパッケージも Linux でだけ試した。Apple では SDK の `SQLite3` を使う（Linux は `CSQLite`）。iOS の SQLite で FTS5 が使えるか（S11）は実機で確かめる。使えなければ `SearchError.fts5Unavailable` を投げる。
- **本物の配送**。使ったのは手作りの見本（`b0042`、8 ファイル）と、ベンチ用に作った大きな本だけで、kocr の実際の出力はまだ通していない。
