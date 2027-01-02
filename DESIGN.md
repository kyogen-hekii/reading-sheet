# DESIGN.md — LLM 内蔵・手書き読書ノート（iPad mini / Swift / PencilKit）設計書

- 版: 3.3（Issue #1 での U-1 の再決定を反映し、iCloud を外して、本は Samba・ノートはアプリ内 git に変えた。変更点は下の「版 3.3 の改訂記録」。版 3.2・3.1 の変更点はその次）
- 日付: 2027-01-01（版 3.2・3.1 は 2026-12-29。版 3.0 は 2026-12-28）
- 作成: 設計担当（版 3.0: Claude Opus 5.5。版 3.1・3.2 の改訂: Claude Opus 5.6。版 3.3 の改訂: Devin）
- 位置づけ: 設計のみ。実装コードは含まない（データ形式を示す短いスキーマ例だけを載せる）。要件の正本は BRIEF.md、追加要件は ADDENDUM-1〜10。
- アプリ名は仮称「ReadingSheet」（以下 RS）とする。名前と Bundle ID は未決事項 U-22。
- 版 2.0 からの変更: ADDENDUM-8〜10 を反映した。主な箇所は次のとおり。
  - §0.2: 読了証跡に ADDENDUM-8〜10 を加えた。
  - §12・§14.2・§14.7: 実装する場所の線引き（実装はユーザー側の環境で行い、VM 上で完結するのは本書の作成まで）。
  - 新設の §15: ワークフロー層（読書の運び方を独立した設計対象とし、データで持つ）。
  - §1〜§13: 関連する追記（モジュール、データモデル、画面、LLM の役割、費用、性能目標、未決事項）。
  - 未反映だった ADDENDUM はもう無い。U-23 は反映済みとして閉じた。

### 版 3.3 の改訂記録

Issue #1 でのユーザー決定（2027-01-01）を反映した。U-1 の旧決定（iCloud Drive の通常フォルダを同期の正本にする）を置き換え、本の正本は MACBOOK-12 の Samba ライブラリ `/srv/data/books`、ノートの正本は iPad 上のサンドボックス外の見えるフォルダとする。ノートの履歴・バックアップと Windows との受け渡しは、アプリ自身が回す git（GitHub private リポジトリ）に移す。

| 決定 | 変えたこと | 節 |
|---|---|---|
| U-1 の再決定 | iCloud Drive を配送・同期の経路から外した。本は Files／フォルダピッカー越しの SMB 共有から読み、取り込みとシート変換は iPad アプリ内で行う。図は取り込み時に端末内へ写し、音声とページ画像は配送フォルダ側に残す | §1、§3.1〜§3.4、§4.2、§8、§11〜§13、§14 |
| U-1 の再決定 | ノート Vault は iPad 上の見えるフォルダに置き、`.git` を持つ。書き込みの切れ目でアプリが commit + push し、GitHub private リポジトリを履歴・バックアップと Windows／notectl との受け渡しに使う。トークンは Keychain、オフライン時は次回に回す。追記ログの競合は op id で重複を除いてマージする | §1、§3.3〜§3.4、§4.19〜§4.20、§5.3、§11〜§14 |
| pdfdoc の上限 | 原文 PDF は 95MiB 未満まで取り込む。超える PDF は理由を明示して断る。分割や外部保管が必要になったら別課題とする | §4.12、§4.20 |

### 版 3.2 の改訂記録

agy レビューの総評が着工前の条件に挙げた残りの 2 件（どちらも重大度 A）に対応した。提案の引用、採った対応、提案と違えた点は PATCH-NOTES.md にある。

| 指摘 | 変えたこと | 節 |
|---|---|---|
| F-08（A） | 書き込みを二層に分けた。500ms ごとの追記と fsync は端末内のジャーナル（`RSJournal/`）に行い、iCloud Drive の Vault へは、書き込みの切れ目（20 秒のアイドル、章の移動、裏に回るとき、書き続けていれば 5 分ごと）にまとめて協調書き込みする。退避箱（`RSOutbox`）はジャーナルに吸収した。セグメントは 1MB で区切る。「iCloud が送るのは差分だけ」という断言をやめた。取り寄せは、`startDownloadingUbiquitousItem` が効かない場合の手順を加えた | §1、§3.3〜§3.6、§4.1〜§4.3、§4.15、§4.16、**§4.20**、§5.3、§10.1（P23a・P23b）、§11（V-2・V-9、§11.3）、§13（U-1・U-2・U-30・R3）、§14.4 |
| F-18（A） | M0 のスパイクを、外れると複数のレーンが作り直しになる 5 件に絞り、残りの 9 件を、使うマイルストーンの直前か途中に移した。M0 のレーン A は 3.25 → 1.25 エージェント日。音声・再生・問いの画面を A から B へ、RSLLM・RKBooks を C から D へ移した。モジュールごとに縦串と残りの工数を分けて示し、日程表をレーンごとの工数から計算し直した | §1、**§12.1〜§12.6**、§13（U-20・R13）、§15.11 |

- **工数**: 合計 52.0 → 52.75 エージェント日（どちらも F-08 の分。RSStore ＋0.5、S3 ＋0.25）。縦串は 30.25 → 30.0（スパイク 1.0 が M4 以降に移り、0.75 が増えた）。
- **日程の見込みが変わった**: 縦串が通る日は 1/7 頃 → **1/8 頃**、全体の終わりは「約 9 日の延び」→ **約 14 日の延び（1/18 頃）**。主な理由は作業の増加（＋0.75）ではなく、数え方である。版 3.1 は「4 レーンに均等に割れる」前提だったが、いちばん遅いレーンで数えるように改めた。版 3.1 の割り当てのまま同じ数え方をすると、縦串は 1/13 頃になる。
- F-08・F-18 以外の指摘には手を付けていない。`view/` の周期（F-12 の残り）は U-30 に送った。
- **決定の追記**（2026-12-29）: ユーザーの判断を §13 に書き足した。閉じたのは U-20・U-29・U-30・U-32・U-33。U-6 は値の確定を見送った。あわせて、初版の提案が消える抜け道をふさいだ（§15.5 の T1、§15.6）。

### 版 3.1 の改訂記録

agy レビュー（REVIEW-AGY.md、全 28 件）のうち、重大度 S の 3 件（F-13・F-07・F-14）と、それに直結する 7 件（F-15・F-23・F-10・F-21・F-16・F-01・F-02）に対応した。指摘ごとの判定・提案の引用と、採った対応・採らなかった理由は REVISION-NOTES.md にある。ほかの 18 件には手を付けていない（F-12 のうち WS1 の L2 に関わる部分だけは、L2 を直すときに一緒に直した）。

| 指摘 | 変えたこと | 節 |
|---|---|---|
| F-13（S） | インクの点列をストロークのローカル座標にし、シート上の位置は**アンカーだけ**から計算する。`ink.xform` は回転・拡縮だけの絶対値（後勝ち）にし、合成をやめた。アンカーは版（`eid`）ごとに持つ。これで版の採用が並行しても二重に動かず、途中のグループだけを undo しても後の操作が狂わない | §3.4、§4.5、§4.6、§4.8、§4.16、§4.17、§7.7 |
| F-15（A） | `ink.add` の位置連番 `idx` を廃止し、`sid` で引く。書く順序は inkc → ops。書き先を切り替えたら新しい `session_id` を切る | §4.3、§4.5、§4.20 |
| F-23（A）の一部 | `snapshots/` を、ログを消さない派生のチェックポイントとして定義した。起動直後にキャッシュの上で書いた分と、裏の再生との合流の手順を定めた。残りの提案（`_system/` の競合コピーと世代バックアップ）は U-29 | §4.4、§4.15、§4.16、§4.17、§13 |
| F-07（S） | 描画を 5 層にした。マーカーだけを文字の下、ペンは文字の上に置く。シート全体で 1 枚の PKCanvasView をやめ、章リージョン単位で仮想化する。PKCanvasView の内部の階層には何も差し込まない | §1、§3.3〜§3.6、§4.7、§5.9、§10.1、§12.2、§13.1 |
| F-10（A） | 起動用の軽いキャッシュで先に書けるようにし、残りを後から読む二段の起動にした。コールド起動の実測を S10 に、フィルタ付き消去の実測を S1 に加えた。ペンの破線・点線は U-28 | §3.6、§4.15、§5.4、§10、§12.2、§13 |
| F-14（S） | 事象 `step.ended` と `next_chapter_id` を加え、`done_on` に複数の条件を書けるようにした。再送の待ち行列と採用率の集計はツール側に移した。初期在庫 WS1〜WS7 を、語彙にある名前だけで書き直した | §6.9、§7.5、§7.9、§15.4、§15.5、§15.7、§15.9 |
| F-21（B） | フックテーブル案と比べ、事象駆動の rs-flow/1 を残すと決めた。提案のうち、`after` の廃止と、声で足したステップを待ち時間なしのチェックリストにする案は採った | §15.4.7、§15.4.11 |
| F-16（A） | rs-print-wire/1 の全 20 種類の `slot`・`attrs` の表、変換の手順、`quote` の位置と原文一致の正規化を定めた | §4.9、§6.7、§6.8 |
| F-01（A） | `per_job` を `per_region_job`（$3）と `per_sheet_job`（$15）に分け、`per_day` を $20 にした。確認を二重に出さない規則を加えた | §4.14、§6.10、§13 U-6、§15.5 |
| F-02（A） | `reason` は「版の作り方」の 5 値に統一した。初版か再収穫かは `parent` と `lap_kind` で表す。`typeset.run` の `scope` を形式化した | §4.9、§15.4.4、§15.5 |

- 上の変更に伴う工数の増分（RSCanvas ＋1.0、スパイク ＋0.5 エージェント日）を §12.5 に反映した。
- まだ実装もデータも無いので、定義を変えた形式（ops、`rs-inkc/1`、`rs-print-wire/1`、`rs-flow/1`、`rs-flow-vocab/1`、`rs-budget/1`）の版は /1 のままにした。

### 凡例（出典と確度の表記）

| 表記 | 意味 |
|---|---|
| 【実物 H1 p.3】 | 塾プリント実物 `handout1-juku.pdf`（蒸気圧）の 3 ページ目から取った要素。H2 は `handout2-juku.pdf`（気体の溶解度）。 |
| 【要件 BRIEF-5】【要件 A5】 | BRIEF.md の製品要件 5、ADDENDUM-5 など、要件文書から直接出てくる要素。 |
| 【新規提案】 | 実物にも要件にも無く、設計側が提案するもの。必ず根拠を添える（ADDENDUM-6 の区別ルール）。 |
| 【要確認】 | 一次情報で裏付けが取れていない事実。Phase 0 のスパイク（§12.2）で確かめる。 |
| 【承認事項 U-nn】 | ユーザーの判断が要るもの。§13 にまとめる。 |

---

## 0. 読了証跡

入力ごとに、短い逐語引用と出典（ファイル名・行、PDF はページ）を示す。読めなかったものは §0.9 に挙げる。

### 0.1 BRIEF.md（要件の正本）

- 「実装コードは書かないでください。成果物は設計書 `DESIGN.md` 1点です。」（BRIEF.md L3）
- 「機能を「作りやすいから」という発想で落とさない。簡略化のためのスコープ縮小は禁止。」（L16）
- 「デフォルトは網羅。絞る場合は実測コストと根拠を示し、ユーザーの承認事項として未決事項に挙げること（設計書の中で勝手に絞らない）。」（L18）
- 「インクは PencilKit（Flutter や WebView のインクは書き味の天井になるため不採用が確定）」（L22）
- 「答えがその場でシートに固定される対話が、アプリを切り替えずに完結すること」（L25）
- 「ノートの準備（ノートブック作成・選択・保存先指定）がゼロであることがマスト」（L26）
- 「正本はファイル側で持てること（プログラマブルであることが本質的な要件。アプリ内バイナリに閉じない）」（L27）
- 「署名（Apple Developer Program）と保守のコストは設計の前提条件として明示すること」（L29）

### 0.2 ADDENDUM-1〜10

**ADDENDUM-1（主対象は iPad mini）**
- 「設計の主対象デバイスは iPad mini（8.3インチ）とし、「画面の狭さが苦にならない UI」を明示的な設計要件に加えること。」（ADDENDUM-1.md L3）
- 「組版が LLM の生成物であることを活かせるなら、その旨も設計に含めること（固定レイアウト前提にしない）」（L12）
- 「iPad mini を主対象とすることは、大きな iPad を対象外にすることではない。」（L16）
- 「性能目標・インタラクションの数値目標がある箇所では、対象を mini（8.3インチ）として明記すること。」（L20）

**ADDENDUM-2（スコープの歯止め）**
- 「ちょっと待って。まだそこまでは。そんな何でもにするとブレる恐れある」（ADDENDUM-2.md L3）
- 「汎用化は「継ぎ目を設計に含める」まで。」（L10）
- 「大きな iPad（13インチ等）向けの専用設計や、複数デバイスでの役割分担の設計はしない。」（L11）
- 「これは機能削減ではない。書く機能一式（BRIEF 要件4）は従来通り落とさない。」（L15）

**ADDENDUM-3（年末年始で作りきる）**
- 「ユーザーはこのアプリを「この年末年始で作りきる」意向である。」（ADDENDUM-3.md L3）
- 「設計書は「実装にすぐ移れる粒度」で書くこと。」（L6）
- 「落とす判断はユーザーだけが行う。」（L9）

**ADDENDUM-4（iPadOS だけで端末側が完結するか）**
- 「macOS の処理を持ち込まなくても、iPadOS だけでこのワークフローの端末側が完結するかを、設計の検証項目に入れること。」（ADDENDUM-4.md L3）
- 「端末側に常駐前提の処理を持ち込まないこと。」（L8）
- 「黙って macOS の常駐処理や Mac 前提の仕組みを紛れ込ませないこと。」（L12）

**ADDENDUM-5（聖書はパターン集、読書は螺旋、出発点はワークフロー）**
- 「「フォーマットの聖書」は単一の固定形式ではなく、複数のフォーマットパターンの集合（パターン集）として設計すること。」（ADDENDUM-5.md L4）
- 「1周目は用語を拾って止まらず通す → 後半の具体論を詰める → 冒頭に戻って再収穫する、という複数周・螺旋が前提。」（L9）
- 「清書（組み直し）は何度でも行われるものとして設計すること。」（L10）
- 「設計の出発点はノートの形式ではなく、読書自体のワークフローに置くこと。」（L15）

**ADDENDUM-6（型は実物から抽出する）**
- 「LLM が発明した浅い型を持ち込まないこと。型は実物から抽出すること。」（ADDENDUM-6.md L3）
- 「その要素が「どの実物の、どこから来たのか」を辿れるように出典を明示すること。」（L20）
- 「「実物由来」ではなく「新規提案」であることを区別して書き」（L21）

**ADDENDUM-7（型はユーザーが指名して昇格させる）**
- 「ユーザーが「これを型にしよう」と指名して昇格させる仕組みを設計すること。」（ADDENDUM-7.md L3）
- 「型には出所が付くこと: どの本の、どの周回で生まれた型か」（L7）
- 「初期在庫も、昇格した型と同じデータ構造・出所の持ち方で扱えるように設計すること（初期在庫の出所は塾プリント2点）。」（L11）

**ADDENDUM-8（実装は VM ではやらない）**
- 「作るのは VM でやらない」（ADDENDUM-8.md L3）
- 「実装（アプリを作る作業）は VM では行わない。前提として、実装はユーザー側の環境・パイプラインで行われる。」（L7）
- 「VM 側の都合（セッションの持続性など）を実装計画の制約として持ち込まないこと。」（L8）
- 「設計書の成果物はファイル（DESIGN.md）であり、VM 側で完結するのはそこまで、という線引きを前提条件の章に明記すること。」（L9）

**ADDENDUM-9（ワークフローも設計対象）**
- 「ワークフローをどう実現するかは別の設計対象であり、アプリ側に作り込む必要がある。」（ADDENDUM-9.md L3）
- 「ツールの機能仕様に従属させず、独立の章・設計として立てること」（L6）
- 「ワークフローの自動化・半自動化はアプリの責務であり、ユーザーの手作業前提で設計しないこと。」（L13）
- 「発動条件（何が起きたら始まるか）、担い手（アプリ／LLM／ユーザー）の分担、ユーザーの手数が何手で済むか、失敗・中断時にどうなるか」（L16）
- 「ユーザーが能動的に管理画面を開いて操作する形を既定にしないこと」（L17）

**ADDENDUM-10（ワークフローもデータとして持つ）**
- 「作り込むのは「ワークフローを実行・支援する仕組み」であって、ワークフローの中身そのものを固定することではない。」（ADDENDUM-10.md L3）
- 「「今度はこれで試す」とパターンを差し替えられること（本ごと／周回ごと／期間ごとに選べる粒度を含む）。」（L7）
- 「実行中のワークフローへのステップ追加・変更が、データの編集として可能なこと」（L8）
- 「実行状態とパターン改訂の関係＝改訂が進行中の周回にどう影響するか」（L12）
- 「固定フローとして直書きする設計にしないこと。」（L13）

### 0.3 kindle-ocr-topic.md（構想の経緯。「Reading-note vision」節）

- `ask aloud "what was this figure again" and have the LLM answer — basically no typing`（kindle-ocr-topic.md L29）
- `NOT one note per chapter (Muse's first mock got the unit wrong and was corrected).`（L30）
- `("ノートの準備めんどくて使わなかったのが大きい")`（L31）
- `Kindle app copy/paste is restricted, so book text likely has to be supplied from the OCR side keyed by figure/page, with the iPad side reduced to pointing (screenshot) + speaking.`（L32）
- `into something that is not yet a note or even a memo — a draft layer.` / `He wants to prototype this on his current iPad mini`（L33）
- `No workflow decided yet; the user said he cannot yet picture it vividly ("バチバチにイメージできない").`（L32。運び方をデータで持ち、やりながら決める設計〔§15〕の根拠）
- `listened through once (= "read once"). Right after listening he wants to start building`（L33。運び方の初期在庫 WS2 の根拠。§15.5）
- `Implied seam: canvas/ink/LLM-linkage = general core; book/chapter structure and the typesetting bible = note-app layer.`（L34）
- `remaining real difficulties are large-PDF + ink scroll performance, the undo model, and sync conflicts` / `a custom Metal ink engine (Goodnotes' last 10%) is not needed.`（L34）
- `He states this density cannot be made in Markdown, and wants LLM commentary layered on top of such a sheet as the ideal.`（L35）
- `downgrading is allowed only after a golden set of 40–60 pages shows no quality difference by CER measurement, with numbers shown to and approved by the user.`（L16。モデル既定の規則として本設計の LLM 割当にも適用する）
- `model independence because the future model is unknown.`（L8）

### 0.4 kindle-design-v3.md（供給側の契約の根拠）

- 「状態の正本を **ページ単位 JSON + book.json** に一本化（SQLite も、分散した JSON 群もやめる）。」（kindle-design-v3.md L14）
- 「Claude Code 等の例外処理エージェントも Windows ネイティブで動かし、撮影中は起動しない。」（L33）
- 「`@fig` はキャプション＋大まかな矩形＋`internal_text`（図中ラベルの退避先）。」（L46）
- 「ページ識別子はキャプチャ連番に統一（「PDFページ」は使わない）。」（L62）
- 「読まない（設定で cue / caption に変更可）」（L69。TTS 契約表の figure 行）
- 「`｜漢字《かんじ》` で保持し、TTS では読みを使う」（L73。ルビの行）
- 「`book.json`（書誌・章・図）」（L81）
- 「`book/*.md` は生成物として直接編集しない。」（L83）
- 「ディレクトリは短い ASCII の `book_id`、書名は book.json に保持。」（L93）
- 「代替として **agent_session（サブスク型 CLI エージェントをページ単位で呼ぶ）** を正式なバックエンドに置く。」（L111）
- 「4. 専用機の解像度確保と、成果物をメイン PC へ届ける方法」（L118。v3 の未決 4。本設計の配送経路はこれに接続する）

### 0.5 handout-notes.md（塾プリントの構造記述）

- 元ファイル名は「`000_____1_bul9.pdf`: 蒸気圧（飽和蒸気圧、蒸気圧降下ほか）」「`002______0_o3bk.pdf`: 気体の溶解度（Henry's law）」（handout-notes.md L4–5）。このフォルダでは `handout1-juku.pdf` / `handout2-juku.pdf`（ADDENDUM-6 L7–8）。
- 「本文は「0. what」の問いから始まる構造。本文中の重要語はその場で四角囲み（限界、飽和蒸気圧、圧力、体積）」（L11）
- 「余白と行間にユーザーの手書き注釈が重なる（赤・青ペン、矢印、補足語）。」（L15）
- 「陰イオンの水和状態の図（δ+/δ- の極性表示付き）が本文の右半分を占め、本文はその左を流れる回り込みレイアウト」（L22）
- 「解説（口頭）レイヤーが印刷レイヤーに織り込まれ、さらに手書きレイヤーが上に乗る三層構造」（L30）
- 「この密度は Markdown の線形文書では再現できない、というのがユーザーの明示判断」（L32）

### 0.6 塾プリント実物 PDF（全ページを読んだ）

画像として全ページを目視した。印字の逐語は「」で示す（下付き文字は `_` で表記。例: p_v）。手書きの判読は確度が低いので「と読める」と書く。

**handout1-juku.pdf（蒸気圧）** — 8 ページ、ページ寸法 693×1000pt、PDF の Producer は `mlkit`、作成 2026-11-29（pdfinfo）。偶数ページの右上に枠付きの番号「16」「17」「18」「19」がある。

| ページ | 印字の内容 | 手書き層 |
|---|---|---|
| p.1 | 枠で囲んだ見出し「蒸気圧(p_v: vapor pressure)」、枠数字の節「1 （飽和）蒸気圧」、「⓪ what」。本文「…液体が蒸発できる圧力には限界がある。」で「限界」が四角囲み。「➡ この限界圧力を飽和蒸気圧と言う。」「（観察）鍋に水を少し入れて蓋をすると…」、枠で囲んだ式 p_v = n_vRT/V、「⇨ …その圧力が（飽和）蒸気圧。」。右側に「液体の一部が蒸発」→「n_vモル蒸発 飽和状態に」の 2 コマ図。「① なぜ、蒸発できる限界値を物質量（モル）ではなく、圧力で考えるのか？」の下に小・中・大の容器図と表（行は「容器の大きさ」「蒸発できる物質量」n_1mol < n_2mol < n_3mol、「（温度一定で）蒸発できる圧力」p_vkPa = p_vkPa = p_vkPa）。下部に「（参考:平衡定数を用いた証明）」。 | 左上に枠付きの「4」。式の横と右余白に縦書きのメモ。表の圧力行の下に波線と「温度一定ならこれ！」。 |
| p.2 | 「(1)式を変形すると…」の続きで「⇨ 上記の説明には、容器の体積(V)は関与していない。」。「② 状態図と（飽和）蒸気圧」。水の状態図（S/L/G）から大矢印「左図の点線の部分を取り出したのが蒸気圧曲線」で拡大図へ。注記「状態図における液体・気体の境界線も、蒸気圧曲線と言う」。「…飽和蒸気圧の値は容器の体積は無関係。」（「無関係」が囲み）。「2 （飽和）蒸気圧と状態判定」「① 状態判定」と 2 コマ図。 | 左余白にメモ。右にも書き込み。 |
| p.3 | 右に状態図（(1)(2)(3) の点）、左に (1)(2)(3) の場合分け。各ケースの右に容器図「蒸気は不飽和」「蒸気は飽和」。「状態図の"余裕の"G:gasの領域なので」。「（ツボ!）液体が蒸発できる空間があるかないかに注目、場合分けする。」。「❶ 容器に液体が蒸発できる空間があるとき」、図に「頑丈な容器！」。 | ツボの行の下に赤い手書きの線。右下の余白にスケッチ。 |
| p.4 | 「※ (3)-❶の場合…」、枠で囲んだ式（液体として残った物質量）、「液体の体積はごく僅かなので無視する！」。「❷ 容器に液体が蒸発できる空間がないとき」とピストン図、「（気体は有りませんから…）」。「② 混合気体と蒸気圧」「必ず分圧の応用問題と判断せよ！」と「分圧」「蒸気圧」の同心円図。「V・T一定で、A、Bを仮想的に分ける」3 コマ図。「➡ ドルトンの分圧の法則を用いて…全圧を計算せよ。」 | 容器図に赤ペンで枠をなぞり、注記を添える。余白のスケッチ。下部の手書きは「Aがスペース作ってるから」と読める。 |
| p.5 | 「結果、先の①同様、右記の状態図中の(1)、(2)、(3)のケースが考えられる。」。(1)(2) の各ケースに仮想分割の 3 コマ図（「Bは不飽和」「Bは飽和」）と「➡ 全圧p全 = p_A + p_B」。 | 書き込み無し。 |
| p.6 | 「(3) … 気体A（このAは、液体に成り難いものしか試験に出ない！）が容器中を飛び回って…」。見出し「p−T graph と p−Vgraph」、「☞ 難関大では…出題される事がある。気体粒子まで図に記して理解しよう。」。❶❷❸ の容器図と各コマ下の状態説明、大矢印「体積一定で温度が低下」、その下に ☞ のまとめ 2 行。 | 見出しの下に小さな手書きの注記。 |
| p.7 | 「☞ （V一定条件における）p−T graphは、縦軸、横軸が状態図と一致するので、Xの圧力変化を状態図に上書きする。… （覚えられたら覚えておきましょう）」と、状態図に経路を重ねた図。「② （T一定条件における）p−V graph」、ピストン図 ❶〜❹ と大矢印「温度一定で体積が低下」。 | 目立つ書き込み無し。 |
| p.8 | 状態図と p−V グラフを横に並べ、p_v の破線で 2 つをつなぐ。枠付きの注記「温度一定の変化は、気体と液体が共存できるのは、一定値の飽和蒸気圧p_vkPa」が引出線で状態図の円を指す。下半分は印刷が無い。 | 下半分の余白に手書きのグラフのスケッチ（裏写りもある）。 |

**handout2-juku.pdf（気体の溶解度）** — 6 ページ、ページ寸法 685×1000pt、Producer `mlkit`、作成 2026-11-29。偶数ページの右上に「20」「21」「22」がある。

| ページ | 印字の内容 | 手書き層 |
|---|---|---|
| p.1 | 枠で囲んだ見出し「気体の溶解度(Henry 's Low)」（印字のまま）。「0 化学溶解と物理溶解」「⓪ （再確認）水に溶解するということ」。本文に織り込まれた語り「…ファンデルワールス力だけで水和するというのは物理的と言えますわねぇ…」。「① 化学溶解」「➡ NH3・HClが該当する。」「…極性分子であるH2Oと"似たもの同士"で溶けやすい！」「② 物理溶解」。右カラムに模式図が 3 つ（溶質のまわりの H2O、δ+/δ− 付きの「陰イオンの水和状態」、「ファンデルワールス力（―――）による水和状態」）が縦に並び、本文は左を流れる。「1 Henry's law（ヘンリーの法則）」「1801年にイギリスの科学者ウイリアム ヘンリー(William Henry)が見出した法則。」「…2倍押すと2倍溶けるということ。」、右下に「p_Aで押す」図「気体は水に溶ける！」。 | 左上に枠付きの「5」。「NH3・HClが該当する。」と「…気体の分圧に比例。」の行に赤い下線。式の上に小さな書き込み。 |
| p.2 | (I)〜(V) の式変形と、右上の溶解平衡の図。「② Henry's law と水の温度の関係」。「（例） 金魚の水槽を日のあたるところに置くとO2の水への溶解度は減少し、金魚はパクパクし始める。」と、溶解度と水温のグラフ。「③ Henry's lawの問題点」「➡ "押すと溶ける"の通りである。」。2 つの図（p_Aで押す／2p_Aで押す）の下に括弧で「気体分圧が2倍になると、溶解量も2倍！」。 | 左上に小さな書き込みだけ。 |
| p.3 | 「(2) 気体の溶解量を（溶解前の）気体の体積で表す」「Henryは（法則を見出した1801年の段階では）モル（物質量）と言う概念を知らなかった。」「…溶解した気体を水の外に取り出してみた図を描くようにしよう。」（下線付き）。「❶ 標準状態（=定温、定圧）で体積を測定」。大きな 2 図（Aの分圧 p_A／2p_A → 標準状態で取り出す → 体積 V_A／2V_A）と「溶解した気体を"標準状態"で取り出すのであれば、その体積は分圧に比例する！」。 | 右余白と図の横に式変形のメモ（「T(水)一定」「V水一定」と読める）。 |
| p.4 | 「❷ 溶解した気体を取り出した状態と水を押していた圧力を同じ条件にして体積を測定」。(proof) で V_1 = V_2 を導き、「…kが相殺されるので定数に見える。」。2 図の下に「…その体積は一定に」。 | p_A を丸で囲む。右余白に式のメモ。最下部に手書きが 1 行。 |
| p.5 | 「2 Tokoro's equation（"Tokoro"の公式）」「⓪ 背景」「⇨ しかし、受験生である諸君は物質量（モル）を知っているわけで…」。枠で囲んだ式 n_A = kp_AV水。「② …の利点」と「（V水のかけ忘れがHenryの法則に関する問題では多い！）」。「③ Henry's law に関する問題の解き方」「(1) 問題文を図示する」。 | 書き込み無し。 |
| p.6 | 「(2) Henry定数を自ら求めること」「⇨ 十中八九、入試問題では…kは与えてこない！」「…1.0×10^5Pa=100kPaでしたね。」。【例題】（「O2は、水温20℃の水1.0Lに100kPaの圧力下で…」）。「❶ "Tokoro"の公式で解く方法」では計算の数値を枠で囲み、「どうせ割り切れないので計算途中ではこのままに！」。「❷ O2の溶解量を標準状態で取り出した体積で解く方法」で「3×3=9倍！」。右に条件の図が 2 つ。 | 書き込み無し。 |

**handout-notes.md との差分（実物で確かめたこと）**
- notes は「各 8 ページ前後」と書くが、実物は H1 が 8 ページ、H2 が 6 ページ。
- notes は見出しを「気体の溶解度（Henry's Law）」と書くが、印字は「気体の溶解度(Henry 's Low)」。
- notes に無い要素が実物にはある。場合分けと各ケースの右図（H1 p.3〜6）、状態遷移の連続図と大矢印（H1 p.6〜7）、2 つのグラフを破線でつなぐ図（H1 p.8）、2 図の対照と括弧の結論（H2 p.2〜4）、問題点から由来を経て公式化に至る流れ（H2 p.2〜5）、解き方の手順（H2 p.5）、例題を 2 通りに解く構成（H2 p.6）、行頭記号（➡ ⇨ ☞ … ○ ※）で論理の段を示す書き方（全ページ）、4 段の番号体系（全ページ）。
- 手書きの密度はページごとに違う。H1 p.5、H2 p.5〜6 には書き込みが無い。

### 0.7 Saber（GPLv3。参考資料であり移植元ではない）

- 取得方法: `git clone https://github.com/saber-notes/saber`。成果物フォルダの外（/tmp/saber-ref）に置いた。commit `1dd4da6b92f423112669c820e3e1d0395f15722c`（2026-12-21）。コードは実行していない。
- 逐語で確認したファイルと行:
  - 「/// - 19: Assets are now stored in separate files, and added the `sba` file format.」（lib/data/editor/editor_core_info.dart:33）、「static const sbnVersion = 19;」（同:52）、`if (fileVersion > sbnVersion) {` → `readOnlyReason ??= .versionTooNew;`（同:132–133）、「In the archive, the main bson file is named `main.sbn2`,」（同:494）
  - 「static const maxHistoryLength = 100;」（lib/data/editor/editor_history.dart:10）
  - 「/// - Highlighter strokes, because PDFs don't support transparency」（lib/data/editor/editor_exporter.dart:25）
  - 「static const minPercentInside = 0.7;」（lib/data/tools/select.dart:15）
  - 「/// e.g. so that the highlighter is always below the rest.」（packages/sbn/lib/tool_id.dart:7）
  - 「const Duration(milliseconds: 500)) {」（lib/data/nextcloud/saber_syncer.dart:498。更新日時の比較による勝者決定）
  - 「static const filePath = '/_whiteboard';」（lib/pages/home/whiteboard.dart:8）
  - 「final point = Float32List.fromList([x, y, ?pressure]);」（lib/data/extensions/point_extensions.dart:29）
  - 「static const double defaultWidth = 1000;」「static const double defaultHeight = defaultWidth * 1.4;」（lib/data/editor/page.dart:20–21）
  - 「autoStraightenLines: Straightens long lines without having to use the shape pen」（lib/i18n/en.i18n.yaml:146）
  - 「It utilizes canvas compositing to render the highlighter in a way that is consistent with/better than traditional paper, where it handles overlaps and maintains color consistency.」（README.md:48）
  - 依存: perfect_freehand（pubspec.yaml:52）、bson（:120）、one_dollar_unistroke_recognizer（:132）、pdfrx（:146）
- 内容を参照したファイル（要旨だけ使った）: lib/components/canvas/_stroke.dart（ストロークの直列化キー）、lib/data/tools/shape_pen.dart（$1 認識器の利用）、lib/data/tools/eraser.dart、lib/data/tools/laser_pointer.dart、lib/components/canvas/_canvas_background_painter.dart（背景パターン。cornell の「35% width reserved for cues column」など）、lib/components/canvas/image/pdf_editor_image.dart、lib/components/canvas/canvas_gesture_detector.dart、lib/data/prefs.dart、lib/data/file_manager/file_manager.dart、GitHub Discussion #1（機能一覧）。
- 読んでいない部分: wiki（install / build / Maintainer notes）、lib/pages/editor/editor.dart の大半、ios/ 配下、テスト、他言語の README。Discussion #1 はチェック状態を読み取れなかった。
- 本設計に取り込んだ教訓（コードは写さない）: 形式バージョンが新しすぎるファイルは読み取り専用で開く。アセットは別ファイルに分ける。プレビューを別ファイルに置く。逆に、採らなかったもの: BSON バイナリの正本、メモリ内だけで 100 段の履歴、PDF 書き出しでのマーカーのラスタ化、ファイル単位の更新日時による同期の勝者決定（理由は §4.1）。

### 0.8 外部の一次資料（事実として使ったもの）

URL と取得日は付録 B に挙げる。主なもの:
- Apple: WWDC26「Read between the strokes with PencilKit」（iOS 27 の安定ストローク ID・選択 API・PKStrokeRecognizer）、PencilKit の API 可用性（dotnet/macios の pencilkit.cs と iOS 27 SDK 差分）、WWDC22「What's new in PDFKit」（PDFPageOverlayViewProvider）、WWDC25「Finish tasks in the background」（BGContinuedProcessingTask）、Xcode のシステム要件ページ（Xcode 27 は macOS Tahoe 26.6 以降）、Speech フレームワーク（SpeechAnalyzer）。
- Anthropic: 料金表（2026-12-28 取得）、サブスク加入者向け API クレジット、画像入力のトークン算定。
- Goodnotes 公式サポート（ペン、消しゴムの 3 モード・Erase Filter・Auto-Deselect）。
- CBOR（RFC 8949 / 8742 / 8746）、JSON Canvas 1.0。

### 0.9 読めなかった・確かめられなかったもの（一般論で埋めていない）

| 対象 | 状況 | 本書での扱い |
|---|---|---|
| 塾プリント原本の紙と物理寸法 | スキャン PDF しか無い | 組版スタイルの寸法は実物との見比べで較正する（§7.10、M6）。絶対寸法は書かない。 |
| Xcode 27 リリースノート本文 | 取得がタイムアウトした | Apple の要件ページ（macOS 26.6 以降）と、リリースノートを引用した第三者記事（Apple silicon のみ）で代替し、【要確認】を付ける。 |
| iCloud for Windows でアプリ専用コンテナが見えるか | 資料が無い | 版 3.3 で iCloud を外したため、検証しない。 |
| PKStrokeRecognizer の日本語対応 | Apple 資料で確認できない（Simulator はラテン文字のみとの情報） | 実機で `supportedLanguages` を確かめる（S4）。非対応なら LLM による文字起こしで代替。 |
| Goodnotes の一部機能（ペンの補正、投げ縄の細部） | 第三者資料のみ | §9 の確度欄で区別する。 |
| ユーザーのビルド用 Mac、ADP 加入、iPad mini の世代、Pencil の種類 | どの入力にも書かれていない | §14 で前提条件とし、U-12 / U-14 で確認する。作業環境に「OMARCHY-M1」という機体名があるが、macOS が動いているかは不明。 |

---

## 1. 要約 — この設計が決めたこと

1. **対象と範囲**: 読書ノート専用（Kindle OCR → TTS → 1 冊 1 枚のシート）。基準機は iPad mini（8.3 インチ）、iPadOS 27 以上、Swift ＋ PencilKit。汎用化はコア層とノート固有層の継ぎ目（4 つのプロトコル）を置くところまでとし、汎用キャンバスとしての機能や画面は設計しない（A2）。書く機能は一つも落とさない。
2. **正本**: ノートは iPad 上のサンドボックス外の見えるフォルダ `ReadingSheet/`（初回に一度だけ選び、ブックマークで保持）に置く。中身は 1 冊 1 シートのパッケージで、追記専用の操作ログ（JSON Lines）、インク（CBOR）、内容アドレスのアセット、清書のたびに作る不変の「版」（JSON）からなる。PencilKit のバイナリはローカルの派生キャッシュでしかない。書き込みは二層で、まず端末内のジャーナルに 1 秒以内に残し、見えるフォルダへは書き込みの切れ目にまとめて移す（§4.20）。フォルダは `.git` を持ち、アプリが commit + push する GitHub private リポジトリが履歴・バックアップと Windows／notectl との受け渡しになる。Windows では git clone した作業 copy で `view/sheet.pdf`・`sheet.md` を閲覧し、編集は `notectl` で自分専用のログに追記して push する。本の正本は MACBOOK-12 の Samba ライブラリで、アプリは読み込む側の 1 つである。
3. **準備ゼロ**: 本の配送を検出すると、決まった場所にシートを自動で作る。起動すると前回のシート・位置・道具のまま **1.0 秒以内に書ける**。アプリ内で聞き終わると **0.5 秒以内に**その章のリージョン・図トレイ・マイクが揃う。ノートブックの作成・選択・保存先指定という操作は存在しない（初回にフォルダを 1 回選ぶだけ）。
4. **面**: 1 冊 1 枚の縦に伸びるシート（幅は A4 の 595pt、章ごとにリージョン）。描画は 5 層を重ねる。下から「図・カードの地」「マーカーのインク」「文字（グリフ）と罫線」「ペンのインク」「操作の表示」の順なので、マーカーは文字の下に入って文字を薄めず、ペンの書き込みは印刷の文字や枠線に隠れない。インクのキャンバスは章リージョン単位で持ち、見えているリージョンにだけ割り当てる（§3.6）。
5. **問う**: マイクを 1 回タップして話し、指さす。指さしになるのは、選択、録音中のタップ、録音中に描いた囲み、直前に貼ったもの、再生中の図。問いのカードは話し終えて 0.6 秒以内に現れ、答えは対象のすぐ後ろに流し込まれて固定される（undo できる）。答えは Sheet Markdown で書き、重要語の囲みと出典を付ける。
6. **周回と清書**: 1 周目（通し、拾う）→ 2 周目（詰め）→ 3 周目以降（再収穫）を lap として記録する。清書は何度でもでき、そのたびに不変の「版」になる。手書きと問答は失われない。アンカーで追従させ、追従先が無いものは余白置き場に移すだけで消さない。
7. **組版の分担**: LLM は意味の構造（印刷層の DSL）だけを返し、位置と寸法は端末の決定論的なレイアウトエンジンが決める。kocr の「大まかな矩形は起こし LLM、正確な切り出し矩形はスクリプト」（v3 L15）と同じ分担である。このおかげで、mini 用の読み幅リフロー、意味ズーム、書き込み余白の挿入が LLM を呼ばずにできる（A1-3）。
8. **フォーマットの聖書＝型コレクション**: 型として扱うのは、実物（塾プリント 2 点）から抽出した初期在庫と、ユーザーが「型にする」で指名して昇格させたものだけ。どちらも同じ構造で出所を持つ（本・周回・範囲・日時・元シートへの参照。初期在庫は PDF・ページ・矩形）。清書のとき LLM は条件に合う型を参照し、どの型を使ったかを記録する。赤ペンスキルは修正を型の改訂と適用条件として蓄える。LLM が型を発明して配る経路は持たない。
9. **LLM**: 役割ごとにモデルを割り当てる（`routing.json`）。既定は最上位（Claude Fable 5.2）で、格下げはゴールデンセットの実測とユーザーの承認の後に限る。経路は API 直結（既定）、agent_session（任意）、端末内処理（STT・TTS・手書き認識）の 3 つ。予算ガードを付ける。費用の目安（思考トークンを含む）は Fable で 1 問 約 $0.08〜0.24、1 冊（問い 60 回・清書 24 回・結論の取り出し 15 回など）で約 $49（清書の思考の量しだいで約 $43〜60）、Opus 5.5 なら約 $25（§6.10）。清書の出力は構造化出力の平坦なスキーマで受け、アプリが検証してから組む。
10. **iPadOS 完結性**: 日常の行為（聞く・拾う・貼る・書く・問う・見る）はすべて iPadOS の中で閉じる。本の取り込みと形式変換、ノートの git 同期もアプリが行う。SMB 共有の走査は前面にいる間だけ行い、常駐する処理は Pro 3 側（kocr、任意のジョブ実行）に置く。Mac が要るのはビルドと署名だけで、実行時には要らない（§11）。
11. **性能目標**: mini（8.3 インチ、下限機は A15 の第 6 世代）で 34 項目を数値化し、測り方を決めた（例: 起動から書けるまで 1.0 秒、インク遅延の上乗せ 4ms 以内、運び方の事象からチップまで 100ms 以内）（§10、§15.10）。
12. **実装計画**: 12/29 から 4 レーン並行で進める（§12）。実装・ビルド・署名・実機確認はすべてユーザー側の環境とパイプラインで行う（A8）。見積もりの合計 約 53 エージェント日（52.75。幅 40〜66。ワークフロー層の 6.25 を含む。§12.5）は、12/29〜1/4 の 7 日間の容量 約 22 エージェント日を超える。機能は落とさず、読書の縦串（受け取る → 聞く → 拾う → 問う → 書く → 初版。30.0）を最初に通す。Mac と実機を使う 2 レーンが律速になるので、4 レーンのままなら、縦串が通るのは 1/8 頃（幅 1/6〜1/11）、全体が終わるのは 1/18 頃（幅 1/13〜1/23）になる。超えた分は、期間を延ばし、Mac レーンを 1 つ追加して進めると決まった（2026-12-29。U-20）。その場合の見立ては、縦串が 1/5 頃、全体が 1/11 頃である。
13. **前提**: Apple silicon の Mac ＋ macOS Tahoe 26.6 以降 ＋ Xcode 27（または Xcode Cloud）。ADP（年 99 USD。日本では税込 ¥12,980 との報告）を推奨。iPad mini 第 6 世代以降と筆圧対応の Pencil。証明書とプロファイルの期限を運用する手順も定めた（§14）。この設計セッションの VM 上で完結するのは本書（DESIGN.md）の作成までで、実装は VM では行わない（§14.7）。
14. **ワークフロー層（読書の運び方）**: 運び方を、ツールとは独立した設計対象として §15 に立てた。
    - アプリに作り込むのは実行の仕組み（事象・操作・条件の語彙、実行、割り当て、記録）だけで、運び方の中身はワークフローパターン（rs-flow/1、データ）として持つ。
    - A9 の 4 つ（周回の運び方、生成・清書の発動とフェーズ遷移、結論の落下、型の昇格の運用）は、外せない保証を実行基盤に、既定の流れを初期在庫のパターン（既定 WS1・WS3・WS5・WS7、候補 WS2・WS4・WS6）に置いた。それぞれに、発動条件・担い手・手数・失敗時の扱いを定めた。
    - パターンは本ごと・周回ごと・期間ごとに差し替えられる。実行中の周回にもステップを足せ（差し込みの op）、良かった運び方は出所付きでパターンに残せる。改訂は進行中の周回を黙って変えない。

---

## 2. 出発点: 読書のワークフロー（ADDENDUM-5 §3）とスコープ境界（ADDENDUM-2）

画面・データモデル・LLM 連携の判断はすべて、ここで定める「読書がどう進むか」から導く。ノートの形式から逆算はしない。

読書の運び方（いつ・誰が・何手で行うか、失敗のときどうなるか）は、ツールの機能とは別の設計対象として §15 で定め、データ（ワークフローパターン）として持つ（A9・A10）。この章に書く流れとチップの場面は、その初期在庫（WS1・WS3 など）の既定値であり、コードには固定しない。

### 2.1 読書の段と、そこから導いた設計判断

| 段 | ユーザーの行為（出典） | mini 上の場面 | アプリが用意すること | 導いた判断（参照） |
|---|---|---|---|---|
| 0 受け取る | kocr が本を仕上げる（v3 の G5 受入） | 意識しない | 配送を検出し、シートを自動生成する | 決まったパスに作る。delivery.json を検証する（§4.2, §8） |
| 1 聞く（1 周目＝通し） | OCR→TTS で聞き通す（BRIEF-6、topic L33 の "listened through once"） | パネル内のプレーヤー。画面オンでもロック中でもよい | 章の音声とキュー、図キューで図トレイを更新、章末の検出 | 端末内 TTS で章の音声を先に作る（既定）。kocr の音声＋timing があればそれを使う（§5.5, §8.4） |
| 2 拾う | 「1周目は用語を拾って止まらず通す」（A5 L9） | 1 タップ。再生は止めない | 今の文・用語・図を、章リージョンの「拾い帯」に置く | pick オブジェクトに lap を記録（§4.7） |
| 3 問う | 図を指して声で「これなんだっけ」（BRIEF-5、topic L29） | マイク 1 タップ＋指さし | 問いカードを出し、答えをその場に固定する | qa オブジェクト、文脈 T0〜T2（§6.4） |
| 4 書く | 「常に手書きできて」（BRIEF-5） | Pencil を置けば書ける | 5 層の描画、ズームの停止点、余白の挿入 | §5.1, §5.9 |
| 5 詰める（2 周目） | 「後半の具体論を詰める」（A5 L9） | シートが中心。図トレイと問いが多い | 章単位の清書（初版・改版）、図の埋め込み | 清書と版（§7.7） |
| 6 戻って再収穫（3 周目以降） | 「冒頭に戻って再収穫する」（A5 L9） | 冒頭章のリージョンへ戻る | 再収穫の拾い、章をまたぐ参照、全体の清書、マインドマップの更新、音声解説 | lap kind = reharvest、link、mindmap（§5.11） |
| 7 清書（何度でも） | 「清書（組み直し）は何度でも行われる」（A5 L10） | 1 タップ＋プレビュー | 版を作り、手書きと問答を保全する | edition とアンカー（§4.9, §7.7） |
| 8 型にする | 良かった部分を「これを型にしよう」（A7 L3） | 投げ縄 →「型にする」 | 出所を付けて型コレクションに入れる | pattern.json（§7.4, §7.5） |
| 9 見る | シートを眺める。Windows で読む（BRIEF-2） | 全体ズーム、意味ズーム | view/ を生成する | §5.1.3, §4.19 |

### 2.2 周回（lap）とシートの状態

周回は本（シート）ごとに数える。周回の開始は `lap.start` 操作として記録し、拾い・問答・インク・版はすべて作られたときの lap を持つ。周回の種類（kind）の既定値は A5 L9 の 3 段に合わせ、ユーザーはいつでも変えられる。

| lap | kind（既定） | 行為の中心 | シートに乗るもの | 版 | LLM の既定の振る舞い | 画面で前に出すもの |
|---|---|---|---|---|---|---|
| 1 | pass（通し） | 聞く・拾う・軽く問う | 拾い帯（用語・文・図）、短い問答、少しの手書き | まだ無し（素材だけ）。周回の終わりに「初版を作る」チップ | 短く答える。用語の定義が中心 | プレーヤーと「拾う」ボタン |
| 2 | deepen（詰め） | 後半の具体論を詰める | 図に結び付いた問答、図の埋め込み、手書き | 章単位の清書（初版または改版） | 図と具体例の説明、「なぜ」の掘り下げ | シート、図トレイ、マイク |
| 3 以降 | reharvest（再収穫） | 冒頭に戻って拾い直す | 再収穫の拾い、章をまたぐ参照、マインドマップ、音声解説 | 全体の清書（改版） | 章をまたいで統合し、what／なぜで構造化する | シート、清書、型 |

- 「初版は「まず1回やりきる」ことが優先」（A5 L12）に合わせ、1 周目の最後の章を聞き終えたところで「初版を作る（全章を一度清書）」チップを出す。費用の見込みを添え、1 タップで実行する。自動では実行しない（費用のガードのため）。
- 2 周目の開始: 最後の章を聞き終えたときと、周回の印（§15.6）をタップしたときにチップを出す。3 周目の開始: 2 周目に入った後で第 1 章のリージョンに戻ったときにチップを出す。どちらも画面を遮らない（ノンモーダル）。
- 上の 2 つの規則は、初期在庫の運び方 WS3 の T1 と WS1 の L7・L8 の既定値である（§15.5）。差し替え・差し込み・改訂ができる（§15.4）。

### 2.3 スコープ境界（ADDENDUM-2）

| 区分 | 内容 |
|---|---|
| 設計の対象 | 読書ノート（Kindle OCR → TTS → 1 冊 1 枚のシート）。PDF の取り込みと注釈は読書資料（塾プリント、配布物、論文など）として扱う。基準機は iPad mini（8.3 インチ）。 |
| 対象外（設計しない） | 仕事用途の手書き、本に紐付かない汎用の白紙ノート、複数デバイスの役割分担、大きな iPad 専用の UI、共同編集、ベンダーのクラウドやアカウント。 |
| 汎用化 | 継ぎ目（§3.2 の 4 つのプロトコル）を置くまで。将来の拡張候補は U-21 で短く触れるだけにし、今の判断には持ち込まない。 |
| 機能 | 書く機能一式（BRIEF 要件 4）は一つも落とさない（A2 L15）。 |

### 2.4 設計原則

1. **準備ゼロ**: 本ごとのシートは決まった場所に自動で作る。開く場所は前回の続き。保存の操作は存在しない。
2. **インクが先**: Pencil が画面に触れた瞬間にインクが出る。どんな処理もインクの描画を待たせない。
3. **正本はファイル**: 操作ログ・インク・版・型はすべて文書化された形式のファイルで持つ。PencilKit のバイナリは派生キャッシュとしてしか持たない。
4. **LLM は同じ面にいる**: 問いと答えはシート上のオブジェクトであり、別の画面や別のアプリには出ない。
5. **意味は LLM、幾何は決定論**: LLM が返すのは構造だけで、配置は端末のエンジンが決める。
6. **消さない**: 清書でも同期でも、手書きと問答を削除しない。追従できないものは移すだけにする。
7. **型を発明しない**: 型は実物かユーザーの指名からしか生まれない（A6・A7）。
8. **モデルに依存しない**: 役割とモデルの対応は設定ファイルに書く（topic L8）。既定は最上位で、格下げは実測と承認の後（topic L16）。
9. **網羅が既定**: 絞り込みは提案しない。超過やリスクは §13 でユーザーの判断に回す。
10. **常駐しない**: iPad 側に常駐を前提とする処理を置かない（A4 L8）。
11. **運び方はデータ**: 周回の運び、清書の発動、結論の落とし方、型の昇格の運用は、コードに固定しない。差し替えと改訂ができるワークフローパターンとして持ち、アプリには実行の仕組みだけを作る（A10 L3。§15）。

---

## 3. 全体アーキテクチャ（コア層／ノート固有層の継ぎ目）

### 3.1 構成図

```
┌─────────────────── iPad mini（iPadOS 27）: ReadingSheet.app ───────────────────┐
│ App 層   SheetScreen / Panel（聞く・図・本文・目次・拾い・型）/ Library / PDFDoc / Flows / Settings │
│──────────────────────────────────────────────────────────────────────────│
│ ワークフロー層 RKFlow（ReadingKit 内。運び方のパターン・割り当て・実行。中身はデータ。§15） │
│──────────────────────────────────────────────────────────────────────────│
│ ノート固有層 ReadingKit（本・章・周回・組版・型）                                   │
│   RKBooks   RKListen   RKSheet   RKTypeset   RKBible   RKExtras                    │
│══════════════════════ 継ぎ目: 4 つのプロトコル（§3.2）═══════════════════════│
│ コア層 InkCore（キャンバス＋インク＋LLM 連携）                                      │
│   RSFormat  RSStore  RSCanvas  RSObjects  RSLLM  RSSpeech  RSSearch  RSExport  RSPDF │
│──────────────────────────────────────────────────────────────────────────│
│ Apple: PencilKit / UIKit / TextKit 2・Core Text / PDFKit / Speech / AVFoundation / Vision / SQLite │
└──────────────────────────────────────────────────────────────────────────┘
     │ ノート正本（ファイル）                             ▲ 配送（kocr-note/1, §8）
     ▼                                                    │
 iPad の見えるフォルダ ReadingSheet/（.git）    MACBOOK-12 Samba /srv/data/books
     │ アプリ内 git（libgit2、token は Keychain）            ▲ Files／フォルダピッカー越しに読む
     ▼                                                    │
 GitHub private repository ◀──── git clone / pull / push ── Windows
                                                          ├ kocr（撮影→起こし→deliver）
                                                          └ 閲覧と編集: view/ ＋ notectl（Python）
     │ HTTPS（API キーは Keychain にだけ置く）
     ▼
 Claude API（Messages / Files / Token counting）
```

### 3.2 継ぎ目（BRIEF L21・A2 L10「継ぎ目を設計に含める」）

コア層は ReadingKit を import しない。ReadingKit はコアの 4 つのプロトコルを実装する。この 4 つが継ぎ目のすべてで、これ以上の抽象化はしない（A2 L12「拡張候補を理由に今の設計を抽象化しすぎないこと」）。

| プロトコル | コアが呼ぶ場面 | 読書パックでの実装 | 将来、別の用途で差し替わるもの |
|---|---|---|---|
| `SourceResolver` | 出典 URI（`kocr://…`）を中身（テキスト・画像・位置）に解決する | RKBooks（book.json / blocks.jsonl / figures） | 別の資料源 |
| `ContextProvider` | 問いの文脈（§6.4 の T0〜T4）を組み立てる | RKSheet ＋ RKBooks（章の本文、周回、近くの内容） | 用途ごとの文脈 |
| `PrintLayerProvider` | リージョンの印刷層（版）をプレーンに描かせる。ヒットテストをする | RKTypeset（DSL ＋ レイアウト） | 別の組版、または無し |
| `EntryPolicy` | 起動時に何を開くか。シートをいつ、どこに作るか | RKSheet（本ごとに 1 枚、配送を検出したら自動生成） | 別の入口 |

### 3.3 モジュールと責務

「Xcode 不要」欄が○のモジュールは Foundation だけに依存する。Xcode も実機も使わずに `swift build`・`swift test` でビルドとテストができる。そのため、ユーザー側の環境のうち Swift のツールチェーンがある場所（Mac のコマンドライン、ユーザーのパイプラインにある Linux の機械や CI）で、Mac と実機を使うレーンと並行して作れる（§12.4）。

| 層 | モジュール | 責務 | 主な依存 | Xcode 不要 |
|---|---|---|---|---|
| コア | RSFormat | 形式の型定義。ops（JSONL）と inkc（CBOR）の符号化・復号。HLC。再生（replay）とマージ。undo グループ。スキーマ検証。 | Foundation | ○ |
| コア | RSStore | Vault の場所（ユーザーが選ぶ見えるフォルダのブックマーク）。追記バッファと、ローカルのジャーナルへのフラッシュ。Vault への移し替えとファイル協調（§4.20）。チェックポイント（`snapshots/`。§4.16）。ローカルキャッシュ。走査。 | Foundation（協調は iOS） | ○（協調以外） |
| コア | RSCanvas | PKCanvasView の管理（章リージョン単位の仮想化。§3.6）。5 層の描画。道具。選択と変形。消しゴムのフィルタ。図形補正。ズームの停止点とミニマップ。PencilKit の差分を op に変換。 | PencilKit, UIKit | — |
| コア | RSObjects | オブジェクト（画像・テキスト・問答・拾い・音声・テープ・リンク）の描画と編集。 | UIKit, Core Text | — |
| コア | RSLLM | Claude クライアント（SSE ストリーミング、Files API、トークン計数）。ルーティング。予算ガード。交換ログ。問いの汎用ループ（対象 → 文脈 → 答えのオブジェクト）。 | Foundation | ○ |
| コア | RSSpeech | STT（SpeechAnalyzer）、TTS（AVSpeechSynthesizer）、録音、再生エンジン。 | Speech, AVFoundation | — |
| コア | RSSearch | 全文索引（SQLite FTS5、CJK バイグラム）。手書きの索引（PKStrokeRecognizer、無ければ LLM で代替）。 | SQLite | ○（索引ロジック） |
| コア | RSExport | ベクタ PDF、PNG、サムネイル、view/ の生成。 | Core Graphics, Core Text | — |
| コア | RSGit | Vault の `.git` を操作する。commit、fetch、op-id を見る `.jsonl` のマージ、push。送り残しの状態。 | libgit2, Foundation | ○ |
| コア | RSPDF | PDF の取り込み、ページ文書、注釈、ページ操作、書類スキャン。 | PDFKit, VisionKit | — |
| 読書 | RKBooks | kocr 配送の検証・取り込み・索引。`kocr://` の解決。スクリーンショットの照合。 | Foundation, Vision | ○（Vision 以外） |
| 読書 | RKListen | 章の再生（端末内 TTS で作った音声か kocr の音声。どちらも音声ファイル＋時刻対応）。キュー。章末の検出。拾う操作。 | RSSpeech | — |
| 読書 | RKSheet | シートの構造（リージョン、周回、拾い帯、問答の差し込み位置）。EntryPolicy と ContextProvider の実装。 | RSStore | ○ |
| 読書 | RKTypeset | 印刷層の DSL。検証（Xcode 不要）。決定論的なレイアウト（TextKit 2 / Core Text）。版。アンカーの追従。 | Core Text, TextKit 2 | ○（DSL と検証） |
| 読書 | RKBible | 型コレクション、指名と適用、赤ペン（解釈の依頼・ケース・提案）、スキル文書、適用の記録と統計。 | RSStore, RSLLM | ○ |
| 読書 | RKExtras | マインドマップ、音声解説。 | RSLLM, RSSpeech | — |
| 読書（ワークフロー層） | RKFlow | 運び方のパターンの読み込みと検証、割り当ての解決、実行（事象 → 判定 → 操作）、実行状態の op、差し込み・乗り換え・昇格、チップの待ち行列（§15.7）。ツールのモジュールは RKFlow を import しない | RSStore, RSFormat | ○（判定の本体） |
| App | RSApp | 画面と状態機械、App Intents、Control Center のコントロール、バックグラウンドタスク、設定。運び方のシートと画面I（§15.6）。 | UIKit, SwiftUI | — |
| 道具 | notectl | Windows 用 CLI（Python 3.13 ＋ uv。Pro 3 には topic L52 のとおり導入済み）。検証、op の追記、型とスキルの編集補助、任意のジョブ実行。 | Python | ○ |

### 3.4 主要インターフェース（実装者が解釈で埋めなくてよい粒度）

表記は「操作（入力）→ 出力」。async の操作はすべてバックグラウンドのアクターで動き、UI への反映はメインスレッドで行う。

**RSStore**

| 操作 | 出力・振る舞い | 実行文脈・制約 |
|---|---|---|
| `openVault(location)` | `Vault`。失敗時は `.needsPick`（未選択）、`.stale`（ブックマーク失効）、`.unavailable`（選んだフォルダに届かない） | 起動時。ブックマークの解決は 20ms 以内 |
| `scan()` | `ChangeSet { foreignOps(他デバイスや notectl のログ), systemFileChanges }`。本の配送の走査は RKBooks が受け持つ | 前面に来たときと、前面にいる間 60 秒ごと |
| `ensureSheet(bookID)` | `SheetRef`。無ければ §4.2 の決まったパスに作る | 冪等 |
| `openSheet(ref, visibleRegions)` | `SheetSession`。起動用キャッシュ → 見えているリージョンのキャッシュ → 足りない op の再生、の順に開く | 表示はキャッシュだけで成立させる。再生の結果は §4.16 の手順で合流させる |
| `SheetSession.append(ops, inkRecords)` | なし。メモリのバッファに積む | 呼び出しはメイン。500ms ごと、またはアイドル時に**ローカルのジャーナル**へフラッシュし、1 秒以内に永続化（P23a）。inkc を先、ops を後に書く。Vault には触らない（§4.20） |
| `VaultTransfer.request(reason)` | なし。ジャーナルの、まだ移していない分を Vault へ移すよう頼む（reason: idle / chapter / close / background / foreground / interval） | 裏の専用のキューで 1 つずつ。重なった依頼は 1 回にまとめる。協調ロックを待つのはこのキューだけ（§4.20） |
| `VaultTransfer.status` | 観測可能な `{ pendingBytes, lastSuccessAt, lastError? }` | 画面H とバナーに使う |
| `SheetSession.pendingMerge` / `applyMerge(plan)` | 裏の再生で分かった変更（変わったリージョン、動くストローク、版の変更）と、その反映 | 計算はバックグラウンド。反映はメインで、Pencil が離れているときだけ（§4.16） |
| `SheetSession.undo()` / `redo()` | 適用した `[Op]` | §4.17 |
| `SheetSession.state` | 観測可能な `SheetState`（リージョン、オブジェクト、ストローク索引、現在の版、lap） | 読み取り専用 |
| `SheetSession.writeEdition(printDoc, meta)` | `editionID`。不変のファイルとして書く | 書いた後は変更しない |
| `writeAsset(data, ext)` | `sha256`。既にあれば書かない | 内容アドレス。`writeEdition` と同じく、まずジャーナルに置き、移し替えで Vault に入る（§4.20） |
| `readSystemFile(path)` / `writeSystemFile(path, data, expectedHash)` | 型・スキル・設定ファイルを読み書きする。ハッシュが一致しなければ `.conflict` | 楽観的な並行制御。まれにしか書かないので、裏のキューから直接 Vault に書く。書けないときの扱いは §4.20 |

**RSFormat**

| 操作 | 出力・振る舞い |
|---|---|
| `Ops.encode([Op])` / `Ops.decode(Data)` | JSONL。未知の op 型はそのまま保持して書き戻す。 |
| `Ink.encode([StrokeRecord])` / `Ink.decode(Data)` | CBOR シーケンス（§4.6）。 |
| `Replay.apply(state, ops)` | 新しい `SheetState`。副作用の無い純関数。同じ op の集まりからは、届いた順番によらず同じ結果（§4.16）。 |
| `Placement.resolve(anchor, frames)` | ストローク（またはオブジェクト）の原点のリージョン内の座標と、図の倍率（§4.8）。純関数。notectl も同じ規則を実装する。 |
| `HLC.next()` | 単調増加するハイブリッド論理時刻。 |
| `Schema.validate(json, kind)` | `[Issue]`（kind: sheet / op / print / pattern / flow / delivery / book / routing / budget）。 |

**RSGit**

| 操作 | 出力・振る舞い | 実行文脈・制約 |
|---|---|---|
| `GitRepository(root)` | Vault を git リポジトリとして開く。無ければ初期化し、`.gitignore`（`/books/`、`.DS_Store`、`*.icloud`）を用意する | 書き込みの切れ目に裏で行う。トークンは引数で渡し、リポジトリや設定ファイルに書かない |
| `commitAll(message)` | `commitID?`。変化が無ければ `nil`。`.icloud` の置き札があれば commit せず `cloudFileEvicted` | ネットワークが無くても必ず先に行い、書き込みの境目をローカルの履歴に残す |
| `synchronize(remoteURL, token)` | `GitSyncReport { committed, merged, pushed, pendingPush, head, problem? }`。commit → fetch → merge → push。push できなければ commit を残して `pendingPush` | remote が GitHub のときは、呼び出し側が private であることを先に確かめる。`main` 以外のブランチを持つ既存リポジトリと、`vault_id` の違うリポジトリには送らない |
| `merge`（内部） | `.jsonl` の競合は op の `id`（取れない行は行全体）で重複を除いて両方残す。それ以外は手元を残し、remote 側を `*.remote-<hash>` に残す | ユーザーのファイルを黙って消さない。競合の解決は決定論的 |

**RSCanvas**

| 操作 | 出力・振る舞い |
|---|---|
| `attach(stage, session)` | 5 層のステージ（§3.6）をシートに結び付ける。 |
| `setActive(rids)` | キャンバスを割り当てるリージョンを切り替える。割り当てと取り外しは op を生まない。 |
| `apply(ops)` | undo・外部のログ・レイアウトの変化を、該当するリージョンの PKDrawing と層に反映する。Pencil が触れている間は待つ。 |
| `onLocalChange: ([Op]) -> Void` | `canvasViewDrawingDidChange` のたびに、**そのキャンバスが受け持つリージョンの**ストロークを、RSCanvas が最後に入れた内容と比べて op を作る。`ink.del` は、消す操作（消しゴム・削除・カット）の最中にだけ作る（§3.6）。 |
| `setTool(ToolState)` | ペンのプリセット、消しゴムのモードとフィルタ、投げ縄、図形、定規。 |
| `selection`（読み書き） | `{ strokeIDs: Set<UUID>, objectIDs: Set<UUID> }`。マーカーとペンの両方のキャンバスにまたがる。iOS 27 の `PKCanvasView.selection` には、それぞれの分を渡す。 |
| `transform(selection, affine)` | 移動・拡縮・回転。オブジェクトとインクを一緒に動かす。平行移動は `ink.anchor`、拡縮と回転は `ink.xform`（絶対値）と `ink.anchor` に分けて op にする（§4.8）。オブジェクトは `obj.set` の `anchor`・`size`・`props.rot`。 |
| `erase(path, filter)` | 消去。軌跡を RSCanvas が受け、触れたストロークだけに適用する。マーカーとペンの両方のキャンバスにまたがり、フィルタ（例: マーカーだけ）も同じ経路で扱う。 |
| `zoom(to: .overview / .read / .write / rect)` | §5.1.3 の停止点に合わせる。 |
| `ShapeRecognizer.recognize(points)` | `ShapeFit?`（線、矢印、矩形、楕円、三角形、多角形、星）。 |

**RSLLM**

| 操作 | 出力・振る舞い |
|---|---|
| `stream(LLMRequest)` | `AsyncThrowingStream<LLMEvent>`。イベントは `textDelta`、`toolInputDelta`、`toolUse`（確定）、`usage`、`stop`、`error`。 |
| `uploadFile(data, mime)` | `FileRef`。sha256 をキーに `_system/llm/files.json` で再利用する。 |
| `countTokens(LLMRequest)` | 入力トークン数（予算の見積もりに使う）。 |
| `Router.config(role)` | `RoleConfig { provider, model, maxTokens, effort, cacheTTL, tools }`。 |
| `Budget.check(role, estimateUSD, scope)` | `.allow` / `.confirm(理由と見込み額)` / `.deny`。 |
| `Budget.record(usage, model, role, bookID)` | 実際の費用（USD）。交換ログに書く。 |
| `AskLoop.run(target, question, ContextProvider)` | 問答オブジェクトを更新し続ける（作成 → ストリーム → 完了）。 |

**RSSpeech / RKListen**

| 操作 | 出力・振る舞い |
|---|---|
| `STT.start(locale: ja_JP, hints: [String])` | 途中経過の書き起こしのストリーム。hints は本の重要語（最大 100 語）。 |
| `STT.stop()` | 確定した書き起こし（テキスト、信頼度、音声の長さ）。 |
| `TTS.speak(segments, voice)` | 区間ごとのキューイベント（`willSpeakRange` から作る）。 |
| `TTS.render(segments)` | 音声ファイルとキュー表（書き出しのマーカーから作る）。章の音声と音声解説に使う。 |
| `RKListen.prepare(book, chapter)` | `Playable`（音声ファイル＋時刻対応。既定は端末内 TTS で作り、kocr の音声と timing があればそれ）。 |
| `RKListen.pick(kind: term / passage / figure)` | 今のキューから `PickDraft` を作る。 |
| イベント `cue(seq, idx)` / `figureCue(figID)` / `chapterEnded(chapterID)` | パネル・図トレイ・EntryPolicy に流す。運び方の事象（`chapter.play.*`。§15.4.4）として RKFlow にも流す。 |

**RKBooks / RKSheet / RKTypeset / RKBible / RKExtras**

| 操作 | 出力・振る舞い |
|---|---|
| `RKBooks.scan()` | `ScanResult { available([ScannedDelivery]) / unreachable }`。配送ルートを列挙できた空の共有と、サーバー・ネットワーク・権限の失敗で届かない共有を分ける。 |
| `RKBooks.validateDelivery(dir)` | `DeliveryReport { status: complete / receiving / invalid, missing, hashMismatch }`。 |
| `RKBooks.importBook(bookID)` | `BookIndex`（seq/idx でブロック、fig_id で図、章の範囲）。本文と図は端末内キャッシュへ写し、音声とページ画像は配送ルートに残す。ローカルに索引キャッシュを持つ。 |
| `RKBooks.resolve(uri)` | `Source { kind, text?, imageURL?, chapterID, loc }`。共有に届かない間も、取り込み済みの本文と図はキャッシュから返す。音声とページ画像は配送ルートに届くときだけ返す。 |
| `RKBooks.matchScreenshot(image)` | `[Match { kind: figure / blocks, ref, score }]`。 |
| `RKSheet.launchTarget()` | `(sheetRef, regionID, viewport, tool)`。 |
| `RKSheet.onDelivery(book)` | `SheetRef`（作成済みなら既存のもの）。 |
| `RKSheet.insertPosition(for target)` | 問答カードの差し込み位置（§5.6）。 |
| `RKSheet.startLap(n, kind)` | `lap.start` 操作を出す。 |
| `RKTypeset.validate(printDoc, refs)` | `[Issue]`（スキーマ、参照、引用の一致、保全対象の欠落）。 |
| `RKTypeset.layout(printDoc, styles, width, inserts, overrides)` | `RegionLayout`（ブロックの枠、グリフの並び、囲みの矩形、アンカー用の矩形）。 |
| `RKTypeset.hitTest(layout, point)` | `(bid, textRange?)`。 |
| `RKTypeset.reanchor(strokes, oldLayout, newLayout, lineage)` | `(ops, orphans)`（§7.7）。ops は `ink.anchor` と `obj.set` だけで、点列とローカル変形には触らない。同じ入力からは常に同じ結果。 |
| `RKTypeset.focusLayout(section, width)` | 読み幅リフロー用のレイアウト（§5.1.4）。 |
| `RKTypeset.job(scope, instruction)` | `Preview`。`adopt(preview)` で op を出す。 |
| `RKBible.catalog(context)` | プロンプトに入れる型の要約一覧（§7.6）。 |
| `RKBible.nominate(selection, meta)` / `revise(id, change, reason)` / `retire(id)` | 型の作成・改訂・引退。 |
| `RKBible.akapenJob(regionID, marks, note)` | `Preview` と改訂の提案。 |
| `RKExtras.mindmapJob(sheet)` / `commentaryJob(regionID)` | マインドマップのオブジェクト更新、音声アセットとキュー。 |

**RKFlow（ワークフロー層）**: 操作の一覧と、ツールのモジュールが実装するプロトコル（`FlowActionHandler`、`FlowEventSource`）は §15.7 で定める。

### 3.5 実行時の流れ

- **起動**: `LaunchRestorer` がローカルの `launch_state.json` と起動用キャッシュ（§3.6）を読む → インクが書ける状態になる（P1）→ 見えているリージョンの全部のインクに差し替える → その後バックグラウンドで `openVault`、足りない op の再生と合流（§4.16）、移し残しの移し替え（§4.20）、git の commit／fetch／merge／push、配送の走査、索引の更新を行う。
- **書く**: Pencil → 触れたリージョンのキャンバス → `drawingDidChange` → 差分 → ローカル座標への正規化とアンカーの決定（§4.6・§4.8）→ `ink.add`（＋inkc レコード）→ バッファ → ジャーナルへフラッシュ（1 秒以内。ここで失われなくなる）→ 書き込みの切れ目に Vault へ移す（§4.20）→ ローカルで commit し、オンラインなら fetch／merge／push する → 派生キャッシュは後から更新する。
- **問う**: マイク → STT の途中経過 → 確定 → `AskLoop`: 対象を決める → 文脈を作る → リクエスト（キャッシュ付き）→ ストリーム → 問答オブジェクトを更新 → 完了 → 交換ログ。
- **清書**: `TypesetJob`: 材料を集める → 予算 → リクエスト → 検証 → レイアウト → プレビュー → 採用（op）→ アンカーの追従（op）→ 統計。
- **受け取る**: `scan` → `validateDelivery` → `importBook` → `ensureSheet` → 本棚のチップ。
- **運ぶ**: ツールの事象 → `FlowRunner.handle`（実行中のパターンで判定）→ 自動の操作か、チップ → 操作 → `flow.step` の op（§15）。

### 3.6 描画の構成（5 層と、章リージョン単位のキャンバス）

版 3.0 は、全部のインクを 1 枚の PKCanvasView に置き、その上に文字のプレーンを重ねていた。これでは赤ペンや黒ペンの書き込みが印刷の文字と枠線に隠れ、A4 で約 40 ページのシート全体を 1 枚で持つことにもなる。版 3.1 で次の構成に改めた。

**層**（下から順に。どれも兄弟のビューで、PKCanvasView の内部のビュー階層には何も差し込まない）

| 層 | 中身 | 描き方 |
|---|---|---|
| 1 ObjectPlane | 図・画像・問答カードの地・拾いの地・囲みの塗り・図形の塗り | タイル（CATiledLayer） |
| 2 MarkerInk | マーカーのインク（`ink.t` が `marker`）だけ | 使っている間は PKCanvasView、ほかは写し（後述） |
| 3 GlyphPlane | 文字のグリフ、囲みの枠線、罫線、引出線 | タイル（CATiledLayer） |
| 4 PenInk | マーカー以外のすべてのインク（ペン・鉛筆・万年筆・筆・赤ペンなど） | 見えているリージョンは PKCanvasView、ほかは写し |
| 5 OverlayPlane | テープ、選択のハンドル、赤ペン（校正）の縁取り、指さしの印 | ふつうのビュー |

- **見え方**: マーカーは、書いた順番によらず文字とペンの下に入り、どちらも薄めない。ペンは印刷の文字・罫線・図の上に描かれるので、取り消し線・丸囲み・矢印・文字の直しがそのまま見える。ユーザーが実物 H1 p.4 で図を赤ペンで囲んだのと同じことができる。
- **Pencil を受けるキャンバス**: 道具で決める。マーカーなら層 2、それ以外のペンなら層 4。消しゴムと投げ縄は両方の層にまたがるので、RSCanvas が軌跡を受けて両方に適用する。
- **書き出しも同じ順で重ねる**（RSExport、view/、選択範囲の画像化、LLM に送る描画）。
- **暗い紙**: 重ねた結果に反転フィルタを掛けるのではなく、層ごとに暗い配色で描き直す。層 2 と層 4 は PencilKit の暗い外観（`overrideUserInterfaceStyle`）の色変換を使う。ふだんは明るい外観に固定し、システムの設定でインクの色が変わらないようにする。

採らなかった案:

| 案 | 採らなかった理由 |
|---|---|
| 版 3.0 の構成（全インクを文字の下） | ペンの書き込みが文字と枠線に隠れる。「手書きは常に見える」が成り立たない |
| 印刷を 1 層にまとめ、全インクをその上に置いて、マーカーだけ乗算で合成する | 1 枚の PKCanvasView の中のマーカーにだけ合成方法を指定する公開 API が無い。別のキャンバスに分けるなら、合成に頼らず文字の下に置く方が確実 |
| マーカーの上にだけ文字を描き直す | マーカーを引いた語の上に書いたペンが、描き直した文字に隠れる |

**ステージ**（スクロールとズーム）

- 1 つの SheetScrollView がスクロールとズームを受け持ち、5 層はその `contentOffset` と `zoomScale` に、同じ描画トランザクションの中で合わせる。パンとピンチの認識器はステージの親に付け、指の入力はそこで、Pencil の入力はキャンバスで受ける。
- PKCanvasView はビューポートの大きさのまま置き、自分の `zoomScale` と `contentOffset` をステージに合わせる。中身を引き伸ばすのではなく PencilKit にその倍率で描かせるので、ぼやけない。
- 動かしている最中にインクだけが遅れて見える場合は、その間だけキャンバスを写しに切り替え、止まったら戻す。必要かどうかは S2 で決める【要確認 S2】。

**章リージョン単位の仮想化**

- 1 リージョンのインクは、マーカーとペンの 2 つの PKDrawing で持つ。座標は**リージョンのローカル座標**なので、前のリージョンが伸びても中身は変わらず、ステージの上の位置だけが変わる。

| リージョンの状態 | 対象 | 持つもの |
|---|---|---|
| 割り当て中 | 画面に見えているリージョン。画面の中央に近い順に 2 つまで | ペンのキャンバス。マーカーのキャンバスは、マーカー・消しゴム・投げ縄を使っている間だけ |
| 待機 | 割り当て中のリージョンの前後 1 つずつと、見えているが割り当てから漏れたもの | 読み込み済みの PKDrawing と写し。見えたらすぐキャンバスを割り当てる |
| 休み | それ以外 | ディスクのキャッシュだけ。見えるときは写しのタイルを出す |

- **数を絞る理由**: ビューポートの大きさのキャンバスは、描画面だけで 1 枚 約 13.5MB（1,488×2,266px × 4 バイト。バッファの枚数だけ増える）を使う。PKCanvasView は最大 4 枚（ペン 2、マーカー 2）を使い回す。実際のメモリは S10 で測る。
- **写し**: リージョンのインクを `PKDrawing.image(from:scale:)` でタイルの画像にしたもの。アイドル時に裏で作り、ローカルにキャッシュする。
- **割り当ての無いリージョンに書いたとき**: いちばん近いキャンバスがそのまま受ける（キャンバスはビューポート全体を覆っている）。書き終えたら、書き始めの点があるリージョンにストロークを移す。リージョンの境をまたいだ線も、書き始めのリージョンのものになる。
- **差分の検出**: RSCanvas は、キャンバスに入れたストロークの `sid` の一覧を持ち、変化をその一覧とだけ比べる。RSCanvas 自身による差し替え・割り当て・取り外しの間は検出を止める。さらに、消す操作の最中でないのにストロークが減っていたら、消去とはみなさず、状態から描き直す（`ink.del` を出さない）。
- **Pencil が触れている間は `drawing` を差し替えない**: 答えの流し込みやほかの端末の変更で配置が変わるときは、離れるまで待ってまとめて反映する。
- **手書きの検索**: キャンバスの内容ではなく、裏で作った認識の索引（`RSCache/index.sqlite`）を引く。だから、割り当ての無いリージョンも検索から漏れない。リージョンが変わったら、アイドル時にその分だけ認識し直す。
- 全リージョンの一覧（§5.1.3）はタイルと写しだけで描き、キャンバスを使わない。

**起動用キャッシュ**（コールド起動で最初に読むのはこれだけ）

| ファイル（`RSCache/<sheet_id>/bootstrap/`） | 中身 |
|---|---|
| `frame.png` | 最後の画面の層 1〜3 を重ねた 1 枚 |
| `pen.pkdrawing` | 見えていた範囲と、その上下 1 画面分のペンのインク。1,500 本まで（超える分は画面に近い順に残す。1,500 は仮の値で S10 で決める） |
| `meta.json` | リージョン、ビューポート、倍率、版（`eid`）、op の水位、`sid` の並び、各ファイルのハッシュ |

1. **書けるまで**: `frame.png` を背景に出し、`pen.pkdrawing` を入れたキャンバスを 1 枚重ね、道具を復元する。ここで書ける（P1）。
2. **見えているリージョンを揃える**: リージョンの全部のインクと本物の層に差し替える。Pencil が離れている間に行い、その間に書いたストロークは残す。目標は、書けるようになってから 0.5 秒以内。
3. **裏**: Vault を開き、足りない op を再生して合流させる（§4.16）。

起動用キャッシュは、アイドル時と裏に回るときに作り直す。強制終了で古いまま残った場合は、水位より後の自分の op（ふつうは直前の数秒分）をジャーナルから読み、段階 2 で重ねる。ジャーナルは端末の中にあるので、Vault が開くのを待たない（§4.20）。

- **マーカーの重なり**: 同じ行の中で続けて引いたマーカーのストロークには、iOS 27 の `renderGroupID` で同じ描画グループを割り当てる。重なった部分が濃くならないようにするためである（Saber README:48 と同じ狙い）【要確認 S12】。
- **赤ペン（校正）**: `akapen` タグを付けたインク（層 4）。OverlayPlane で破線の縁取りを描き、ふだんの赤インクと見分けられるようにする（§7.8）。

### 3.7 依存ライブラリの方針

- Apple のフレームワークだけで作る。例外は 2 つ。(1) 数式の描画に SwiftMath（MIT ライセンス、iosMath の Swift 版）を使う【要確認・U-15】。(2) SQLite FTS5 は iOS のシステム SQLite を使う。FTS5 が有効でない場合は、SQLite の amalgamation（パブリックドメイン）を同梱する【要確認 S11】。
- 解析・広告・クラッシュ報告の SDK は入れない（超軽量、ダウンロード 30MB 以下 = P25）。計測は MetricKit の結果をローカルに保存するだけにする。

---

## 4. 正本データモデル

### 4.1 方針（何を正本にするか・採らなかった案）

**決定**: 本 1 冊につきシートのパッケージ（ディレクトリ）を 1 つ持つ。中身は次のとおり。
- デバイス別・起動回（セッション）別の **追記専用の操作ログ**（JSON Lines）
- 同じく追記専用の **インクのチャンク**（CBOR シーケンス）
- **内容アドレスのアセット**（画像・音声）
- 清書ごとの **不変の版**（JSON）
- 閲覧用の **派生物**（view/）

ローカルのキャッシュ（PKDrawing など）は正本ではない。書いた直後の分は端末内のジャーナルにあり、Vault に移し終えるまでは、ジャーナルのその部分が正本である（§4.20）。

| 要件 | この形で満たす理由 |
|---|---|
| プログラマブル（BRIEF-7） | すべて文書化されたテキストか標準のバイナリ（CBOR）。スキーマは `_system/schema/` に置く。Python から読み書きできる。 |
| 同期が軽い | 書くのは常に新しいファイルか、自分のファイルへの追記だけ。git は差分を効率よく送れるが、作業 copy の更新を細かく起こしすぎないよう、Vault へはまとめて書き（§4.20）、1 つのセグメントを 1MB までにする。 |
| 深い undo を永続させる | op ログそのものが履歴になる（§4.17）。 |
| 消さない | 削除も墓石の op として残る。版は不変。 |
| Windows から編集できる | 別の書き手は自分専用のログに追記するだけなので、衝突しない（§4.16）。 |

**採らなかった案**

| 案 | 採らなかった理由 |
|---|---|
| PKDrawing の `dataRepresentation()` を正本にする | Apple 独自のバイナリで中身を読めない。BRIEF-7「アプリ内バイナリに閉じない」に反する。高速に読み込むための派生キャッシュとしてだけ使う。 |
| シート 1 ファイルを保存のたびに書き直す（Saber の .sbn2 型） | 保存のたびにファイル全体を送り直すことになる。衝突もファイル単位になり、更新日時で勝者を決める方式（Saber saber_syncer.dart:498）では負けた側の変更が消える。 |
| SQLite を正本にする | 同期フォルダに置いた DB ファイルは壊れやすい。kocr v3 も SQLite をやめている（v3 L14）。 |
| Markdown を正本にする | 「この密度は Markdown の線形文書では再現できない」がユーザーの明示判断（handout-notes L32、topic L35）。Markdown は派生の閲覧用（view/sheet.md）にだけ使う。 |
| CRDT ライブラリ（Automerge など） | 依存が増え、形式も不透明になる。書き手は実質 iPad 1 台で、ときどきプログラムから追記される程度なので、単純な op ログと決定論的なマージで足りる。 |

### 4.2 置き場所とディレクトリ構成

```
ReadingSheet/                                  iPad 上のサンドボックス外の見えるフォルダ（既定。§4.20）
├─ .git/                                       アプリが回す git。本のデータは入れない（§4.20）
├─ vault.json                                  Vault の目印（`vault_id`）と形式版
├─ library/                                    シートと PDF 文書（書き手: iPad。notectl は自分のログに追記だけ）
│  ├─ <書名> [<book_id>].sheet/                 本 1 冊に 1 つ。自動生成（§4.4）
│  ├─ <ユーザーのフォルダ>/…                      フォルダ機能（物理フォルダ。移動・改名は自由）
│  └─ <名前>.pdfdoc/                            取り込んだ PDF（§4.12）
└─ _system/
   ├─ bible/                                   フォーマットの聖書＝型コレクション（§7）
   │  ├─ patterns/<pattern_id>/  pattern.json  skeleton.json  example.png  revisions/<rev>.json
   │  ├─ origins/  handout1-juku.pdf  handout2-juku.pdf        初期在庫の出所の実物
   │  ├─ applications/<device_id>.jsonl                         型の適用の記録
   │  ├─ cases/<case_id>/                                       赤ペンのケース
   │  ├─ proposals/<proposal_id>.json                           改訂の提案
   │  ├─ styles.json                                            組版の寸法と書体
   │  ├─ INDEX.md                                               人が読む型の一覧（生成物）
   │  └─ CHANGELOG.md
   ├─ skills/  kumihan/SKILL.md  akapen/SKILL.md  akapen/marks.json
   ├─ flows/                                   読書の運び方＝ワークフローパターン（§15.4）
   │  ├─ patterns/<flow_id>/  flow.json  revisions/<rev>.json
   │  ├─ bindings/<device_id>.jsonl            割り当て（いつも・期間）
   │  └─ vocab.json  INDEX.md  CHANGELOG.md
   ├─ elements/                                要素（個人のクリップ棚）
   ├─ llm/  routing.json  budget.json  prices.json  files.json  prompts/<role>@<ver>.md
   ├─ schema/                                  JSON Schema と CDDL（アプリが書き出す）
   ├─ jobs/  inbox/  out/                       任意: agent_session 経路（§6.2）
   ├─ feedback/kocr/<book_id>/*.json            OCR や切り出しの指摘を kocr に返す（§8.6）
   ├─ devices/<device_id>.json
   └─ metrics/<device_id>/<yyyy-mm>.jsonl
```

- アプリのサンドボックスには 2 つのものを置く。派生キャッシュの `Application Support/RSCache/`（いつ消えても作り直せる。§4.15）と、書き込みのジャーナルの `Application Support/RSJournal/`（Vault に移す前の正本を含む。§4.20）。
- シートのパッケージ名 `<書名> [<book_id>].sheet` の書名部分は Windows で使えない文字（`<>:"/\|?*`、末尾のドットや空白、予約名）を置き換え、80 文字以内に切る。アプリはシートを名前ではなく `sheet.json` の `book_id` で見つける（`library/**/*.sheet/sheet.json` を走査し、索引をキャッシュする）。だからユーザーは iPad でも Windows でも名前を変えたり移動したりしてよい。
- iOS では `.sheet` と `.pdfdoc` を `com.apple.package` に適合するパッケージ型（UTType）として宣言する。Windows では普通のフォルダに見える。

### 4.3 識別子と URI

| 対象 | 形式 | 決め方 |
|---|---|---|
| vault_id | UUIDv4 | Vault を作ったとき |
| book_id | kocr の短い ASCII（v3 L93） | kocr が決める |
| sheet_id | UUIDv5（名前空間 RS、`"sheet:" + book_id`） | 決定論的に決まる。2 台で同時に作っても同じ ID になり、重複しない |
| pdfdoc_id | UUIDv4 | 取り込み時 |
| region_id | 章は `r-<chapter_id>`。ほかに `r-header`、`r-appendix`、`r-x-<8桁>` | 決定論的に決まる（任意のリージョンだけ乱数） |
| device_id | `ipad-<8桁>`（Keychain に保存）、`win-<host>-<8桁>` | 初回 |
| session_id | `<yyyymmddThhmmss>-<4桁>` | 起動ごと、およびセグメントを区切ったとき（inkc か ops が 1MB を超えたら、両方を同時に区切る。§4.20） |
| op id | `<device_id>.<session_id>.<連番>` | 一意 |
| sid（ストローク）、oid（オブジェクト） | UUID | 作成時 |
| eid（版） | `e-<yyyymmdd-hhmmss>-<region>-<4桁>` | 清書ごと |
| bid（ブロック） | `b<n>`。版の系譜の中で一意。残した内容は旧 bid を引き継ぐ | LLM が出し、アプリが検証して補う |
| pattern_id | `pt-<yyyymmdd>-<4桁>`（初期在庫も同じ規則） | 指名時 |
| flow_id（運び方のパターン） | `wf-<yyyymmdd>-<4桁>`（初期在庫も同じ規則。`key` の WS1〜WS7 を添える） | 登録・保存時 |
| 実行・差し込み・割り当て | `fr-<lap>-<slot>-<4桁>`、`fp-<yyyymmdd>-<4桁>`、`fb-<yyyymmdd>-<4桁>` | 作成時（§15.4） |
| thread（問答のスレッド） | `th-<8桁>` | スレッドの最初の問い（§15.3.3） |

URI の形式:
- 本の中身: `kocr://<book_id>/b/<seq>-<idx>`（ブロック）、`kocr://<book_id>/fig/<fig_id>`、`kocr://<book_id>/ch/<chapter_id>`、`kocr://<book_id>/p/<seq>`（ページ画像）
- シートの中: `rs://sheet/<sheet_id>/r/<region_id>/b/<bid>?e=<eid>`、`rs://sheet/<sheet_id>/o/<oid>`
- PDF 文書: `rs://pdfdoc/<id>/p/<pid>#bbox=x,y,w,h`
- 型の出所の実物: `rs://origin/handout1-juku.pdf#page=1&bbox=x,y,w,h`

### 4.4 シートのパッケージ（sheet.json）

```
<書名> [<book_id>].sheet/
├─ sheet.json                       不変の識別情報（変更は op で行う）
├─ ops/<device_id>/<session_id>.jsonl
├─ ink/<device_id>/<session_id>.inkc
├─ assets/<sha256>.<ext>
├─ editions/<eid>/  edition.json  print.json  layout.json
├─ llm/<device_id>/<session_id>.jsonl          交換ログ（§4.14）
├─ snapshots/<device_id>/<hlc>.json            再生を速くするチェックポイント（派生物。§4.16）
└─ view/  sheet.pdf  sheet.md  thumb.png        派生物（§4.15）
```

```json
{
  "format": "rs-sheet/1",
  "min_reader": "rs-sheet/1",
  "sheet_id": "6b0e2f5c-…",
  "book_id": "b0042",
  "created_at": "2026-12-30T09:12:03+09:00",
  "created_by": "ipad-3fa1c2d0",
  "geometry": { "unit": "pt", "width": 595, "margin": 28, "page_height": 842 },
  "title": "（book.json の書名を写す。変更は sheet.set で行う）"
}
```

### 4.5 操作ログ（ops）

1 行が 1 操作の JSON Lines。共通の封筒:

```json
{"v":1,"id":"ipad-3fa1c2d0.20261230T091203-k3x9.57",
 "hlc":"2026-12-30T00:15:41.212Z~0003~ipad-3fa1c2d0",
 "grp":"ipad-3fa1c2d0.20261230T091203-k3x9.g21","lap":1,"op":"ink.add", "...": "（ペイロード）"}
```

- `hlc` は文字列として辞書順に並べると全順序になる（同時刻はデバイス ID で決まる）。
- `grp` は undo の単位（ユーザーの 1 回の行為）。アプリが自動で出す op（合流のときのアンカーの付け替えなど。§4.16）は `….a<連番>` の形にし、undo のスタックには積まない。
- **どの op も「絶対値を書く」形にする**。前の値に掛け合わせる・足し込む op は持たない。だから、同じ op の集まりからは、届いた順番によらず同じ状態になる（§4.16）。
- 未知の `op` は読み飛ばさずに保持する。未知の op を含むシートは読み取り専用で開き、バナーで知らせる（Saber editor_core_info.dart:132–133 の教訓）。

| op | ペイロード | 意味・マージ規則 |
|---|---|---|
| `sheet.set` | `{"path":"title","value":…}` | フィールドごとに後勝ち（HLC） |
| `lap.start` | `{"lap":2,"kind":"deepen"}` | 最大の lap が現在の周回 |
| `region.add` | `{"rid","kind":"header\|chapter\|appendix\|custom","chapter_id","title","order":"<分数インデックス>"}` | 和集合 |
| `region.set` | `{"rid","path","value"}` | 後勝ち。`hidden:true` で隠す（削除はしない） |
| `ink.add` | `{"sid","chunk":"ink/<dev>/<sess>.inkc","rid","anchor":{…},"tags":[]}` | 和集合。ストロークの実体は、inkc の中の同じ `sid` のレコード（位置の番号では引かない）。`chunk` は探す場所の手がかりで、そこに無ければシートのほかの inkc を探す。`rid` は書いたときのリージョン |
| `ink.del` | `{"sids":[…]}` | 墓石（undo で戻せる） |
| `ink.xform` | `{"items":[{"sid","m":[a,b,c,d]}]}` | ストロークごとに後勝ち。回転と拡縮だけの**絶対値**で、inkc の `xf` を置き換える。平行移動は持たない |
| `ink.style` | `{"sids":[…],"color":[r,g,b,a],"ink_type":"pen"}` | 後勝ち |
| `ink.anchor` | `{"items":[{"sid","anchor":{…}}]}` | ストロークと版（`anchor.eid`。無ければ「版なし」）の組ごとに後勝ち。平行移動も付け替えも、位置を変えるのはこの op だけ（§4.8） |
| `ink.tag` | `{"sids":[…],"add":["akapen"],"remove":[],"shape":{…}}` | タグごとに後勝ち（付いているか、いないか）。`shape` は図形補正の幾何（再編集用）で、後勝ち |
| `obj.add` | `{"oid","kind","rid","anchor":{…},"size":[w,h],"z":"a0V","props":{…}}` | 和集合 |
| `obj.set` | `{"oid","set":{"props.a.state":"done",…}}` | パスごとに後勝ち。`anchor` は丸ごと 1 つの値として書き、`ink.anchor` と同じく版ごとに後勝ち |
| `obj.del` | `{"oid"}` | 墓石 |
| `ed.adopt` | `{"rid","eid","prev":"e-…"}` | 後勝ち（リージョンの現在の版） |
| `ed.override` | `{"eid","bid","set":{"size":"L","dy":12}}` | 版ごと・ブロックごとに後勝ち |
| `ed.insert` | `{"rid","eid","iid","after":"b12","item":{"kind":"qa\|space\|obj","ref":"<oid>","h":48}}` | 和集合（流れへの差し込み） |
| `ed.uninsert` | `{"rid","iid"}` | 墓石 |
| `asset.add` | `{"sha256","ext","bytes","mime","src":"kocr://…"}` | 和集合 |
| `pat.nominate` | `{"pattern_id","rev":1,"rid","eid","bids":[…],"sids":[…],"oids":[…],"bbox":[x,y,w,h]}` | 和集合。この部分から型が生まれたという記録（§7.4）。undo すると型は `withdrawn` になる |
| `undo` / `redo` | `{"grp":"…"}` | §4.17 |
| `page.add` / `page.move` / `page.del` / `page.set` | PDF 文書のページ（§4.12） | 和集合／分数インデックス／墓石／後勝ち |
| `flow.bind` / `flow.unbind` / `flow.run.start` / `flow.phase` / `flow.step` / `flow.run.patch` / `flow.run.unpatch` / `flow.run.switch` / `flow.run.end` / `flow.saved` | 運び方の割り当て・実行状態・差し込み・乗り換え・昇格（§15.4.6） | §15.4.6 の規則。`flow.step` は undo の対象にしない |

例（Pencil で 1 本書いたとき、問いを 1 つ立てたとき）:

```json
{"v":1,"id":"ipad-3fa1c2d0.20261230T091203-k3x9.58","hlc":"2026-12-30T00:15:42.020Z~0000~ipad-3fa1c2d0","grp":"…g22","lap":1,"op":"ink.add","sid":"0b6c…","chunk":"ink/ipad-3fa1c2d0/20261230T091203-k3x9.inkc","rid":"r-ch03","anchor":{"k":"text","rid":"r-ch03","eid":"e-20261231-101530-ch03-q7m2","bid":"b2","r":[34,39],"q":"飽和蒸気圧","dx":0.0,"dy":11.0},"tags":[]}
{"v":1,"id":"ipad-3fa1c2d0.20261230T091203-k3x9.59","hlc":"2026-12-30T00:16:05.441Z~0000~ipad-3fa1c2d0","grp":"…g23","lap":1,"op":"obj.add","oid":"9d21…","kind":"qa","rid":"r-ch03","anchor":{"k":"region","rid":"r-ch03","x":28,"y":640},"size":[539,0],"z":"a1","props":{"q":{"text":"これなんだっけ"},"a":{"state":"streaming","xid":"x-7Q2M"},"targets":[{"kind":"figure","ref":"kocr://b0042/fig/f0041-1"}],"vis":"shown","locked":false}}
```

### 4.6 インクのチャンク（inkc、CBOR）

```
inkc-file = [ header, * stroke ]                  ; RFC 8742 の CBOR シーケンス。要素を順に追記していく
header = { "format": "rs-inkc/1", "dev": tstr, "sess": tstr, "created": tdate }
stroke = {
  "sid": bstr .size 16,                           ; UUID
  "ink": { "t": ink-type, "c": [4*float32], ? "hdr": float32, ? "dash": dash },   ; 色 RGBA（0–1）、hdr は HDR 露出の上限
  "xf": [4*float32],                              ; 書いたときのローカル変形 [a,b,c,d]（回転と拡縮。平行移動は持たない）
  ? "mask": tstr,                                 ; PKStroke.mask（SVG のパス文字列。点列と同じローカル座標）
  "seed": uint,                                   ; randomSeed
  "ct": float64,                                  ; path.creationDate（UNIX 秒）
  "cv": uint,                                     ; requiredContentVersion
  ? "rg": bstr .size 16,                          ; renderGroupID（iOS 27）
  ? "rs": { * tstr => any },                      ; renderState（iOS 27）
  "n": uint,                                      ; 点の数
  "x": f32a, "y": f32a, "t": f32a,                ; location をローカル座標にしたもの / timeOffset
  "w": f16a, "h": f16a, "op": f16a, "f": f16a,    ; size.width / size.height / opacity / force
  "az": f16a, "al": f16a,                         ; azimuth / altitude
  ? "ss": f16a, ? "th": f16a, ? "lj": f16a,       ; secondaryScale / threshold / lateralJitter
  ? "ext": { * tstr => any }                      ; 将来の属性。読めなくても保持して書き戻す
}
dash = { "p": [+ (float32, float32)], ? "o": float32 }   ; 破線・点線。p は描く長さと空ける長さの組、o は始まりのずれ。無ければ実線
ink-type = "pen" / "pencil" / "marker" / "monoline" / "fountainPen" / "watercolor" / "crayon" / "reed" / tstr
f32a = #6.85(bstr)      ; RFC 8746 リトルエンディアン float32 の型付き配列
f16a = #6.84(bstr)      ; RFC 8746 リトルエンディアン float16 の型付き配列
```

- **座標はストロークのローカル座標**である。原点は、点列（`location`）の外接矩形の左上。だから `min(x) = min(y) = 0` になる。シートのどこにあるかは inkc には書かず、アンカー（§4.8）だけが決める。
- **正規化の手順**: PKStroke の点列を P、`transform` を線形部分 L と平行移動 t とする。P の外接矩形の左上を o とすると、保存するのは点列 `P − o` と `xf = L`。ストロークの原点のリージョン内の座標は `O = L·o + t` で、この O をアンカーに直す。元の位置は `L·(P − o) + O = L·P + t` となり、正確に戻る。
- **破線・点線（`ink.dash`）**: 点列は元の線のまま持ち、区切り方だけを属性として添える（決定 U-28）。長さは点列と同じローカル座標の pt で、線の中心に沿って測る。描く区間の端は丸く、太さの半分だけ外に出る。描く長さが 0 なら丸い点になる。名前（破線・点線）や太さとの比ではなく実際の長さを残すので、既定の比率を後で変えても、書いてある線の見た目は変わらない。部分消去で残った後ろ側の線は、`o` で元の区切りの位置を引き継ぐ。`p` が読めない値なら、線を隠さずに実線で描く。`mask` には部分消去の結果だけを入れ、破線の窓は入れない。
- **組み立て**: PKStroke は、点列をローカル座標のまま入れ、`transform` に「ローカル変形と O」を入れて作る。動かすときは `transform` だけを差し替え、点列は書き直さない。
- 1 本のストロークのレコードは、書いた後は変えない。部分消去は、元のストロークの `ink.del` と、残った部分の `ink.add`（新しい `sid`。`ct` と `seed` は引き継ぐ）で表す。
- ローカル座標に直しても見た目（鉛筆の粒の出方など）が変わらないか、`mask` がどの座標系で渡されるかは、S1 で確かめる【要確認 S1】。見た目が変わる場合は、表示のときに原点を点列に足してから PKStroke を作る（保存の形は変えない）。
- PencilKit の公開属性はすべて保存する。PKStroke（ink、path、transform、mask、randomSeed）、PKStrokePath（creationDate）、PKStrokePoint（location、timeOffset、size、opacity、force、azimuth、altitude、secondaryScale、threshold、lateralJitter）。これにより PKStroke を完全に再構成できる。
- 実行時は `StrokeBridge` が sid と PKStroke の `id`（iOS 27 の安定 ID）を対応付ける。PKStroke に任意の ID を指定して作れるなら同じ UUID を使い、作れなければ対応表で持つ【要確認 S1】。
- 容量の目安: 1 点 30 バイト（座標と時刻を float32 で 3 つ、残りを float16 で 9 つ）。100 点のストロークで約 3KB、1 万本で約 30MB。セッションごとにチャンクを分けるので、1 回の書き込みは小さい。

### 4.7 オブジェクト

`obj.add` に共通する項目は `oid, kind, rid, anchor, size, z, lap`（作成時の HLC は封筒にある）。回転した画像は `props.rot`（度）を持つ。描画面の「下」は ObjectPlane、「上」は GlyphPlane、「最前面」は OverlayPlane（§3.6）。

| kind | props（主なもの） | 描画面 | 出典 |
|---|---|---|---|
| `figure` | `src`（`kocr://…/fig/…`）、`asset`（sha256）、`crop?`、`caption` | 下 | 【要件 BRIEF-6】本の図をアセットに複製するので、シートは単体で完結する |
| `image` | `asset`、`crop?`、`origin {kind: paste/photo/screenshot/camera/scan/pdf, ref?, resolved?: kocr://…}` | 下 | 【要件 BRIEF-5】ペタペタ貼る |
| `text` | `smd`、`style: body/note/title`、`w` | 上（文字）＋下（地） | 【要件 BRIEF-5】 |
| `pick` | `pk: term/passage/figure`、`src`、`text`、`fig?`、`state: new/kept/woven`、`woven_into?: {eid,bid}` | 上＋下 | 【要件 A5 L9】1 周目に拾う |
| `qa` | `q {text, stt{engine,conf}, audio?}`、`a {smd, state: queued/streaming/done/error/stale, xid, model}`、`targets[]`、`cites[]`、`vis: shown/woven/hidden`、`woven_into?`、`locked`、`thread`（§15.3.3） | 上＋下 | 【要件 BRIEF-5】答えがその場に固定される |
| `concl` | `smd`、`kind: definition/correction/example/relation/open`、`thread`、`from[]`（元の qa の oid）、`target`（URI）、`placed: auto/user`、`state: ghost/provisional/kept/woven`、`conf?`、`xid?`、`woven_into?` | 上＋下（細い 1 行） | 【要件 A9 L9】会話の結論が落ちる先。形（1 行の結論オブジェクト）は【新規提案】。§15.3.3 |
| `audio` | `asset`、`ak: commentary/recording/voiceq`、`dur`、`transcript_smd?`、`cues? [{t,bid}]` | 下（チップ） | 【要件 BRIEF-6】音声解説 |
| `mindmap` | `nodes [{nid,label,link?,pos?,locked}]`、`edges [[a,b]]`、`gen {xid,at}` | 上＋下 | 【要件 BRIEF-6】 |
| `fill` | `path`（SVG）、`color` | 下 | 【要件 BRIEF-4】図形の塗り |
| `tape` | `w,h,color,revealed` | 最前面（文字と書き込みを覆うため） | Goodnotes の Tape（§9） |
| `link` | `to`（rs:// または https://）、`label` | 上 | Goodnotes のリンク（§9） |
| `figslot` | `w,h,hint` | 下（破線枠） | 【新規提案】手描きの比較図を描く空枠。根拠: 実物の図は論証の大きさの手描き図（H1 p.1、H1 p.6）。本に無い図はユーザーが描くことになる |

### 4.8 アンカー（手書きとオブジェクトの位置を決める、ただ 1 つの情報）

```json
{"k":"region","rid":"r-ch03","band":"free","x":120.0,"y":40.5}
{"k":"block","rid":"r-ch03","eid":"e-…","bid":"b12","dx":-18.0,"dy":4.0}
{"k":"block","rid":"r-ch03","eid":"e-…","bid":"b4","dx":120.0,"dy":64.0,"u":0.42,"v":0.31,"fw":286.0}
{"k":"text","rid":"r-ch03","eid":"e-…","bid":"b12","r":[34,39],"q":"飽和蒸気圧","dx":0.0,"dy":11.0}
{"k":"object","oid":"9d21…","dx":8.0,"dy":-6.0}
```

**配置の式**: ストロークの点のリージョン内の座標 ＝ `O + s・M・p`

| 記号 | 意味 | どこにあるか |
|---|---|---|
| `p` | ストロークのローカル座標の点 | inkc の `x`・`y` |
| `M` | ローカル変形（回転と拡縮） | 最新の `ink.xform`。無ければ inkc の `xf` |
| `O` | ストロークの原点の、リージョン内の座標 | 有効なアンカーと今のレイアウトから計算する（下の表） |
| `s` | 図の倍率。図に付いたものだけ「今の図の幅 ÷ `fw`」、ほかは 1 | 同上 |

| `k` | `O` の求め方 |
|---|---|
| `region` | リージョンの帯（`band`）の左上 ＋ `(x, y)`。帯は `head`（見出し帯）・`picks`（拾い帯）・`margin`（余白置き場）・`free`（自由領域）。`band` が無ければリージョンの左上（PDF 文書のページはこれ） |
| `block` | ブロックの枠の左上 ＋ `(dx, dy)`。`u`・`v` があれば、図の枠の左上 ＋ `(u × 幅, v × 高さ)` |
| `text` | 範囲 `r` の先頭グリフの矩形の左上 ＋ `(dx, dy)`。`q` に範囲の文字列を持つ（版が変わっても文字列で探し直せる） |
| `object` | オブジェクトの左上 ＋ `(dx, dy)`。図・画像のオブジェクトは `u`・`v`・`fw` も持てる |

- **位置の情報はこれだけ**である。レイアウトが変わると（余白を開く、問答カードが入る、図の大きさを変える、前のブロックが伸びる）、`O` を計算し直すだけで手書きがついてくる。そのための op は出さない。
- **図に付いた手書き**は、図の大きさに合わせて `s` 倍になる。清書で図が大きくなっても、同じ部分を同じ形で指し続ける（`fw` は書いたときの図の幅）。
- **操作と op**: 移動は `ink.anchor`。拡縮と回転は、ストロークごとの新しい `M`（`ink.xform`）と、新しい原点（`ink.anchor`）。どちらも絶対値で書く。
- 複合ブロック（場合分けなど）の要素も自分の `bid` を持つので（§4.9）、アンカーは要素を直接指せる。

**有効なアンカーの決め方**（オブジェクトも同じ）

アンカーは版（`eid`）ごとに後勝ちで残る。いま使うものは次の順で決める。
1. リージョンの現在の版に付いたアンカーがあれば、それを使う。ただし、それより新しい「版を持たないアンカー」（`eid` の無い `region`・`object`）があれば、そちらを使う（ユーザーが自由領域などへ動かした場合）。
2. 無ければ、いちばん新しいアンカーから導く。版を持たないアンカーならそのまま使う。ほかの版に付いたものなら、§7.7 の付け替えの手順で現在の版に移す。

- 版の採用を undo したり、前の版に戻したりすると、その版のアンカーがそのまま有効になり、手書きは元の位置に正確に戻る。
- 余白置き場に移したものは `{"k":"region","band":"margin","eid":"e-…",…,"from":{"eid","bid","q"}}` とし、`eid` を付ける。その版の間だけ余白置き場にあり、前の版に戻せば元の場所に戻る。
- 付き先が消えていて解けないアンカー（付いていたオブジェクトを undo で消した、など）は、その次に新しい、解けるアンカーを使う。それも無ければ余白置き場に表示する。
- ストロークが属するリージョンは、有効なアンカーの `rid` で決まる（`object` は付いているオブジェクトのリージョン）。

**書いたときの付き先の決め方**（上から順に。数値は【新規提案】で、M3 の付け替えの試験で調整する）
1. 直前のストロークと同じまとまり（§7.7 の 3）なら、同じ付き先。間に差し込みが入っても、語や図が途中で分かれない。
2. 外接矩形の中心が、図の枠か、図・画像のオブジェクトの中 → 図（`u`・`v`・`fw`）。
3. マーカー、または横長（幅が高さの 3 倍以上）の線で、文字の行に重なるか、行の下 6pt 以内 → `text`。
4. 中心がほかのオブジェクト（カードなど）の中 → `object`。
5. 中心が印刷のブロックの縦の範囲にある（左右の余白を含む）→ `block`。
6. それ以外 → `region`（いる帯）。

### 4.9 印刷層（版）

本を取り込んだ時点で、リージョンごとに LLM を通さない初版（原文の決定論組版）を 1 つ作る。清書や赤ペンの反映でも不変の版を作り、`ed.adopt` でリージョンの現在の版を切り替える（undo できる）。古い版は残る。

**edition.json**

```json
{"format":"rs-edition/1","eid":"e-20270102-101530-ch03-q7m2","rid":"r-ch03","sheet_id":"6b0e…",
 "created_at":"2027-01-02T10:15:30+09:00","lap":2,"lap_kind":"deepen","parent":"e-20261231-…",
 "reason":"typeset","job":{"xid":"x-9KQ1","model":"claude-fable-5-2","prompt":"typeset@4","bible_rev":"2027-01-02.3"},
 "patterns_used":[{"id":"pt-20261229-a1b2","rev":3,"sections":["s2"]}],
 "inputs":{"picks":["…"],"qas":["…"],"book":"kocr://b0042/ch/ch03","prev":"e-20261231-…"},
 "engine":{"layout":"rk-layout/1","styles_sha":"…"},"stats":{"chars":3820,"figures":4,"height":2210}}
```

`reason` は「この版をどう作ったか」を表し、次の 6 値だけを使う。事象 `job.preview.ready`・`edition.adopted`（§15.4.4）の `reason` も同じ列挙である。

| 値 | 意味 |
|---|---|
| `original` | 取り込み時に原文から決定論的に組んだ初版。`engine.name` は `original` |
| `typeset` | 清書（改版・再収穫の全体の清書のどれも） |
| `akapen` | 赤ペンの反映 |
| `pattern_apply` | 型を当てた |
| `manual` | LLM を使わず手で作った（notectl など） |
| `restore` | 前の版に戻した。新しい版のファイルは作らないので、`edition.json` には現れず、事象 `edition.adopted` でだけ使う |

初版かどうかは `parent` が null か、再収穫の清書かどうかは `lap_kind` で分かる。同じ事実を 2 か所に書いて食い違うのを避けるため、`reason` には入れない。

**print.json（リージョン DSL）** — LLM が返し、アプリが検証してから保存する。形式の例（文言は実物 H1 p.1 から借りた）:

```json
{"format":"rs-print/1","eid":"e-…","rid":"r-ch03","chapter_id":"ch03",
 "sections":[
  {"sid":"s1","pattern":{"id":"pt-20261229-a1b2","rev":3},
   "head":{"num":"1","num_style":"boxed","text":"（飽和）蒸気圧"},
   "blocks":[
    {"bid":"b1","k":"h","num":"⓪","num_style":"circled","text":"what"},
    {"bid":"b2","k":"p","smd":"…液体が蒸発できる圧力には[[box:限界]]がある。","src":["kocr://b0042/b/41-3"],"lineage":["pick:4f2a…"]},
    {"bid":"b3","k":"lead","sym":"➡","smd":"この限界圧力を[[box:飽和蒸気圧]]と言う。"},
    {"bid":"b4","k":"fig","ref":"obj:77c1…","size":"M","side":"right","wrap":true},
    {"bid":"b5","k":"formula","tex":"p_v=\\frac{n_vRT}{V}","boxed":true},
    {"bid":"b6","k":"keep","ref":"obj:9d21…"}
   ]}],
 "unused":["pick:aa31…"]}
```

**どのブロックにも共通の項目**: `bid`、`k`、`src[]`（本の出典）、`lineage[]`（元になった拾い・問答・旧ブロック）、`quote`（真なら、本文をそのまま引いたもの。`src` が必須で、§6.8 の原文一致の検証にかける。省略時は偽）。

本の図を版の中の画像実体に固定するときは、アプリ内の印刷表現では `kocr://…/fig/<id>#sha256=<hex>` とする。`#sha256=` より前が出典の URI で、照合・検証ではこちらを使う。この接尾辞はシート内部の印刷表現だけに使い、配送形式（kocr-note/1）には入れない。
複合ブロックの要素（`cols[]`・`rows[]`・`items[]`・`frames[]`・`solutions[]`・`left`・`right`・`a`・`b`）も `bid`・`src[]`・`lineage[]`・`quote` を持つ。LLM が返す平坦な形との対応は §6.7 で定める。

**ブロックの種類（要素の語彙）と出典** — 種類はすべて実物か要件に出所がある。出所の無い種類は【新規提案】と明記する。

| k | 内容 | 主なフィールド | 出典 |
|---|---|---|---|
| `title` | 枠で囲んだ大見出し | `text` | 【実物 H1 p.1、H2 p.1】 |
| `h` | 節の見出し | `num`、`num_style`（boxed / circled / paren / black）、`text` | 【実物 全ページ】番号は 4 段（枠数字 1・丸数字 ⓪①②・括弧数字 (1)・黒丸数字 ❶） |
| `p` | 段落（SMD） | `smd`、`src[]`、`lineage[]` | 【実物 全ページ】 |
| `lead` | 行頭記号の付いた論理行 | `sym`（➡ ⇨ ☞ … ○ ※）、`smd` | 【実物 全ページ】➡ は帰結、⇨ は推論、☞ は指示、… は補足、○ は手順、※ は注 |
| `formula` | 枠で囲んだ式 | `tex`、`boxed`、`label` | 【実物 H1 p.1、H1 p.4、H2 p.1、H2 p.5】 |
| `fig` | 図 | `ref`、`size`（S / M / L / full）、`side`（left / right / center）、`wrap`、`caption`、`labels[]` | 【実物 H1 p.1 右、H2 p.1 右カラムの回り込み】 |
| `figtable` | 図の列と比較表 | `cols[{fig,head}]`、`rows[{head,cells[],rel[]}]` | 【実物 H1 p.1】小・中・大の容器図と 3 行の表 |
| `cases` | 場合分け（各ケースに右図） | `items[{label,cond_smd,smd,fig?,result_smd}]` | 【実物 H1 p.3〜6】 |
| `strip` | 状態遷移の連続図と大矢印 | `frames[{label,fig,caption_smd}]`、`arrow{text}`、`after[]`（連続図の後に続けるブロック） | 【実物 H1 p.6、p.7】 |
| `pair` | 2 図の対照と括弧の結論 | `left{head,fig,caption}`、`right{…}`、`bracket_smd` | 【実物 H2 p.2、p.3、p.4】 |
| `linked` | 2 つの図を補助線や大矢印でつなぐ | `a{fig}`、`b{fig}`、`link{kind: dashed/arrow, label_smd}` | 【実物 H1 p.2（取り出しの大矢印）、H1 p.8（破線の連結）】 |
| `callout` | ツボや注記（枠、引出線） | `label`、`smd`、`leader_to?`（指す先の `bid`） | 【実物 H1 p.3「（ツボ!）」、H1 p.8 の枠付き注記】 |
| `ref` | 参考・証明（入れ子） | `label`、`blocks[]` | 【実物 H1 p.1〜2「（参考:平衡定数を用いた証明）」、H2 p.3〜4「(proof)」】 |
| `steps` | 解き方の手順 | `items[{label,smd}]` | 【実物 H2 p.5「③ Henry's law に関する問題の解き方」】 |
| `example` | 例題と複数の解法 | `problem_smd`、`key_marks[]`、`solutions[{label,blocks[]}]` | 【実物 H2 p.6 の【例題】❶❷】 |
| `list` | 箇条 | `items[{smd}]` | 【実物 H2 p.5 の利点 (1)(2)】 |
| `space` | 手書きのための余白 | `h` | 【実物 H1 p.8 下半分の余白、handout-notes L31】 |
| `keep` | 保全対象を流れの中に置く（問答カード、ユーザーが固定したもの） | `ref` | 【要件 BRIEF-5、A5 L11】 |
| `figslot` | 手で描く図の空枠 | `w,h,hint` | 【新規提案】§4.7 と同じ根拠 |
| `link` | 章をまたぐ参照 | `to`、`smd` | 【新規提案】根拠: A5 L9「冒頭に戻って再収穫」では章をまたいで参照する |

### 4.10 Sheet Markdown（SMD）の行内記法

| 記法 | 意味 | 出典 |
|---|---|---|
| `[[box:語]]` | 重要語の四角囲み | 【実物 H1 p.1〜3、H2 p.1、p.6 ほか】 |
| `**…**` | 太字 | 【実物 H1 p.6〜7、H2 p.1】 |
| `__…__` | 下線（印刷での強調） | 【実物 H2 p.3、H2 p.4 のキャプション、H1 p.6〜7】 |
| `｜漢字《かんじ》` | ルビ | 【要件 v3 L73】 |
| `$…$` | 行内の数式（TeX の部分集合） | 【実物 全ページの式】 |
| `{{v:…}}` | 語り（先生の口調。LLM の解説もここに入る）。印刷と同じ書体で織り込み、属性で区別する | 織り込み自体は【実物 H2 p.1、H1 p.3〜7、H2 p.5〜6】。区別する属性は【新規提案】（本の文と LLM の文を取り違えないため。長押しで出典表示を切り替えられる） |
| `[^kocr://…]` | 出典（小さな上付きの記号。タップすると本文パネル） | 【要件 v3 の seq/idx キーと BRIEF-6】 |
| `〔判読不能〕` | kocr の判読不能マーク（そのまま表示） | 【要件 v3 L75】 |

記号そのものを書きたいときは `\[[`、`\{{` でエスケープする。

### 4.11 リージョンの組み立て（レイアウトの規則）

リージョンは上から次の順に積む。高さは決定論的に計算し、座標はリージョンのローカル座標で持つ。
1. **見出し帯**: 章の見出し（枠数字は章番号）、周回のバッジ（どの周回で手を入れたか）、音声解説のチップ。
2. **印刷の流れ**: 現在の版のブロックに、差し込み（`ed.insert`）と微調整（`ed.override`）を適用したもの。
3. **拾い帯**: 状態が new / kept の拾いと、版が使わなかった拾い（`unused`）。用語はチップ、文は 3 行までのカード、図は S サイズのサムネイルで、それぞれに周回の印（①②③）を付ける。
4. **余白置き場**: 追従先を失った手書きとオブジェクト（§7.7）。あるときだけ出る。
5. **自由領域**: 自由に置いたオブジェクトと手書きの最大範囲まで伸びる。

- 版がまだ無いリージョン（1 周目）は、見出し帯・拾い帯（問答カードは対象の拾いの直後）・自由領域だけで組む。
- シート上のリージョンの y 位置は、前のリージョンの高さの合計に 24pt の間隔を足したもの。リージョン基準の手書きはリージョンと一緒に動くので、前のリージョンが伸びても崩れない。

### 4.12 PDF 文書（pdfdoc）

```
<名前>.pdfdoc/
├─ pdfdoc.json      {"format":"rs-pdfdoc/1","pdfdoc_id","title","source":{"file":"source.pdf","sha256"},"created_at"}
├─ source.pdf       元の PDF（不変）
├─ ops/…  ink/…  assets/…  llm/…      シートと同じ op エンジン（リージョン＝ページ）
└─ view/annotated.pdf
```

- 原文 PDF の取り込み上限は **95MiB 未満**とする。超える PDF は取り込まず、「95MiB を超えるため取り込めない」ことを画面で明示して断る。黙って失敗したり、一部だけを取り込んだりしない。大きなスキャン PDF が必要になった場合は、分割や外部保管を別課題で設計する。
- 上限を置くのは、`source.pdf` が Vault の `.git` に入り、GitHub の通常の git で 100MiB を超えるファイルは push を拒否されるためである。拒否された commit が履歴に残ると、その後のノート更新まで送れなくなる（§4.20）。95MiB は上限に余裕を持たせた値である。
- ページは `page.add {pid, after, kind: pdf/blank, src_index?, template?: blank/lined/grid/dots, size?}` で表す。取り込み直後は PDF の全ページを順に追加する。白紙ページの挿入、並べ替え、削除（墓石）も同じ op で扱う。
- インクとオブジェクトのアンカーは `{"k":"region","rid":"<pid>",…}`。ページを並べ替えても付いたまま動く。

### 4.13 型コレクション・赤ペン・スキルのファイル

置き場所は §4.2 の `_system/bible/` と `_system/skills/`。形式と更新の流れは §7 で定める。

### 4.14 LLM の設定とログ

**routing.json**（役割とモデルの対応。topic L8 のモデル独立性）

```json
{"format":"rs-routing/1",
 "roles":{
  "ask":            {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":4000,"effort":"high","cache_ttl":"1h","tools":["search_book","get_blocks","get_figure"]},
  "ask.deep":       {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":16000,"effort":"high","cache_ttl":"1h"},
  "typeset":        {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":32000,"effort":"high","cache_ttl":"1h","path":"api"},
  "akapen":         {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":16000,"effort":"high"},
  "nominate":       {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":2000,"effort":"high"},
  "pattern_extract":{"provider":"anthropic","model":"claude-fable-5-2","max_tokens":32000,"effort":"high"},
  "mindmap":        {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":8000,"effort":"high"},
  "commentary":     {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":8000,"effort":"high"},
  "transcribe":     {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":2000,"effort":"high"},
  "conclude":       {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":3000,"effort":"high"},
  "flow_edit":      {"provider":"anthropic","model":"claude-fable-5-2","max_tokens":3000,"effort":"high"}},
 "fallbacks":{"ask":["claude-opus-5-5"],"typeset":["claude-opus-5-5"]}}
```

- `effort` は API の `output_config.effort`（low / medium / high / xhigh / max）に渡す。Fable 5.2 の既定値は high で、すべての役割をその既定値にしている。下げるのは格下げと同じ扱いで、実測と承認が要る（§6.1、U-5）。
- `max_tokens` は思考トークンを含む出力の上限なので、思考の分を見込んだ値にしている（§6.1）。
- **budget.json**: `{"format":"rs-budget/1","currency":"USD","per_ask":0.50,"per_region_job":3.00,"per_sheet_job":15.00,"per_day":20,"per_book":60,"per_month":150,"on_exceed":"confirm"}`。値の確定は見送りで、実 API 運用を見てから再判断する（U-6）。それぞれの対象と判定の規則は §6.10。
- **prices.json**: モデルごとの単価（2026-12-28 時点の料金表の値。§6.10）。手元で費用を見積もるのに使い、改定されたら更新する。
- **files.json**: sha256 から Files API の file_id への対応表（図や型の見本画像を再送しないため）。
- **prompts/<role>@<ver>.md**: 役割ごとのシステムプロンプト（版付き。交換ログに版を記録する）。
- **交換ログ** `llm/<device_id>/<session_id>.jsonl`（シートごと）:

```json
{"xid":"x-7Q2M","role":"ask","model":"claude-fable-5-2","prompt":"ask@3","at":"2026-12-30T09:16:05+09:00",
 "req":{"target":["kocr://b0042/fig/f0041-1"],"ctx":["kocr://b0042/ch/ch03"],"images":["sha256:…"],"q":"これなんだっけ","tiers":["T0","T1","T2"]},
 "res":{"stop":"end_turn","oid":"9d21…","chars":584},
 "usage":{"input":5312,"cache_read":37011,"cache_write":0,"output":702},
 "cost_usd":0.0780,"latency_ms":{"stt_final":420,"ttft":1840,"total":9100}}
```

答えの本文は qa オブジェクトにあるので、ログには重複して持たない。API キーはログにもファイルにも書かない（Keychain だけに置く）。

### 4.15 派生物（view/ とローカルキャッシュ）

| 派生物 | 中身 | 更新のタイミング |
|---|---|---|
| `view/sheet.pdf` | 現在の状態のベクタ PDF（§5.9 の書き出しと同じエンジン） | 変更後 30 秒で、アプリが裏に回るとき |
| `view/sheet.md` | 閲覧用の要約。印刷層の本文、問答、手書きの文字起こし、図へのリンク | 同上 |
| `view/thumb.png` | ライブラリのサムネイル | 同上 |
| ローカル `RSCache/<sheet_id>/bootstrap/` | 起動用キャッシュ（§3.6）。最後の画面の画像と、その周りだけの軽い PKDrawing | アイドル時、裏に回るとき |
| ローカル `RSCache/<sheet_id>/regions/<rid>/` | リージョンごとの `pen.pkdrawing`・`marker.pkdrawing`・写しのタイルと、`meta.json`（op の水位、版、`sid` の並び、ハッシュ） | アイドル時 |
| ローカル `RSCache/<sheet_id>/oplog.sqlite` | 「どの項目を、どの op が書いたか」と「`sid` がどの inkc のどこにあるか」の索引。undo とリージョン単位の読み込みに使う | ジャーナルへのフラッシュのたびに |
| `snapshots/<device_id>/<hlc>.json` | 再生のチェックポイント（§4.16） | §4.16 の条件 |
| ローカル `RSCache/<sheet_id>/layout/<eid>` | グリフの並びとブロックの枠 | 版の採用時 |
| ローカル `RSCache/index.sqlite` | 本と検索の索引 | 変更時 |
| ローカル `launch_state.json` | 最後に開いていたシート・ビューポート・道具 | 変化のたびに（1 秒にまとめる） |

`view/` と `snapshots/` はローカルで作り、Vault へは次の移し替えで、ops と inkc の**後**に置く。アプリが裏に回って時間が足りなければ `view/` を諦め、次の機会に作り直す（正本を先に移す）。`view/` は、シートが変わるたびに都度再生成する（U-30 の決定）。

sheet.md の書式（生成物。編集しても取り込まない）:

```
# <書名>（book_id: b0042）
> 生成物です。編集しても取り込まれません。最終更新 2027-01-02 10:20

## 第3章 …（r-ch03 ／ 版 e-20270102-101530-ch03-q7m2 ／ 2周目）
### 1 （飽和）蒸気圧
⓪ what
…液体が蒸発できる圧力には【限界】がある。
➡ この限界圧力を【飽和蒸気圧】と言う。
> Q（1周目 2026-12-30）これなんだっけ ― A: …
✍ 手書き（文字起こし）: 温度一定ならこれ
![f0041-1](../assets/3c9a….png)
```

### 4.16 再生（replay）とマージの規則

- **読み込み**: シート内の全デバイスの op を集めて状態を作る。ローカルキャッシュはデバイスごとの水位（どのセグメントのどの位置まで反映したか）を持ち、足りない分だけを再生する。自分のデバイスのセグメントは、ジャーナルにあればそちらを読む（Vault の同名のファイルはその先頭部分なので、水位の位置はどちらでも同じ意味になる。§4.20）。
- **規則**: 状態は「項目ごとの値と、それを書いた HLC」の集まりである。

| 項目 | マージ |
|---|---|
| ストローク・オブジェクト・差し込み・版 | 和集合。削除は墓石 |
| フィールド、タグ、ローカル変形（`ink.xform`）、リージョンの現在の版（`ed.adopt`） | HLC で後勝ち |
| アンカー | ストローク（オブジェクト）と版の組ごとに、HLC で後勝ち |
| グループの有効・無効（`undo`・`redo`） | グループごとに、HLC で後勝ち |

- **順番によらない**: どの規則も順番に依存しないので、遅れて届いた古い op も、状態にそのまま足せばよい。並べ直しての再計算は要らない。
- **並行した版の採用**: 2 台が別々の版 E1・E2 を採用した場合、現在の版は後の方（例えば E2）に決まる。手書きは E2 のアンカーで置かれ、E1 用のアンカーは使われないまま残る。移動量が足し合わされることは無い。片方の端末だけが知っていたストロークは E2 のアンカーを持たないので、§7.7 の手順で E2 に移す。例外として、取り込み時に自動で採用される原文の初版は土台なので、同期の遅れで HLC だけが新しくなっても清書などの版を隠さない。履歴からユーザーが初版へ戻した採用は、この例外に含めない。
- **競合**: 同じフィールドを 2 か所で変えた場合は HLC で決まる。負けた値も op としてログに残る。テキストオブジェクトの `smd` が 10 秒以内に別々のデバイスから書き換えられたときは「別の内容あり」チップを出し、負けた内容をワンタップで復元できるようにする。
- **Windows 側の op**: notectl は自分のデバイス ID のログにだけ書く。アプリは走査のときに取り込む。
- **実体が届いていないストローク**: ops と inkc は別々のファイルとして同期されるので、`ink.add` だけが先に届くことがある。その間は描かずに「待ち」とし、次の走査で探し直す。消えたものとしては扱わない。
- **性能目標**: 10 万 op の全再生を A15 で 1.5 秒以内（P31）。ふだんはキャッシュとの差分だけを再生する。

**チェックポイント**（`snapshots/<device_id>/<hlc>.json`、rs-snapshot/1）

再生を速くするための派生ファイルである。**ログを畳んだり消したりはしない**。消しても、ログから作り直せる。

```json
{"format":"rs-snapshot/1","upto":{"ipad-3fa1c2d0/20261230T091203-k3x9":{"lines":412,"grp_max":37}},
 "disabled":["ipad-3fa1c2d0.20261230T091203-k3x9.g12"],"state":{"…":"（項目ごとの値と HLC）"}}
```

- **作る**: シートのセグメントが 500 を超えるか op が 20 万を超えたら、アイドル時に作る。その後は同じ量が増えるごとに作り、自分のデバイスの新しい 2 個だけを残す。対象にするのは Vault に移し終えた op だけとする（ほかの端末が、まだ見えない op を指す `upto` を読まないように）。
- **使う**: ローカルキャッシュが無いか壊れているとき（新しい端末、入れ直し）に、チェックポイントを読み、`upto` より後の op だけを足す。
- **使えなくなる条件**: `upto` より後の op に、`upto` までに始まったグループ（番号が `grp_max` 以下）を対象にした `undo`・`redo` がある場合。戻す先の古い値はログにしか無いためである。そのときは 1 つ前のチェックポイントを試し、無ければログの初めから再生する。

**起動直後の合流**（キャッシュの上で書き始めた後に、裏の再生が終わったとき）

1. **書き始め**: キャッシュを見て書いたストロークも、ふつうの `ink.add` として残す。アンカーは、キャッシュが表示している版に対して付ける。版は不変なので、このアンカーは後からでも必ず解ける。合流を待つための専用の形式は作らない。書き先はいつもジャーナルなので、Vault が開いているかどうかで動きは変わらない（§4.20）。
2. **再生**: 水位より後の op（ほかの端末の分を含む）と、いま書いている分を合わせて、新しい状態を作る。順番によらないので、書き込みを止めない。
3. **差を出す**: 変わったリージョン、動くストローク、版が変わったリージョンを求め、レイアウトまで裏で済ませる。
4. **画面に反映する**: 見えていないリージョンはすぐ反映する。見えているリージョンは、Pencil が離れて 1.0 秒たち、ドラッグもしていないときに 1 回で反映する（1.0 秒は【新規提案】）。画面の中央にあるブロックの位置を保ち、紙が跳ばないようにする。
5. **アンカーを書き足す**: ほかの版から導いたアンカーは、`ink.anchor`・`obj.set` として自動のグループに書く。付け替えは決定論的なので、2 台が同じことをしても同じ値になる。

- **キャッシュが壊れているとき**（ハッシュ、形式の版、水位のどれかが合わない）: 使わずに「履歴から復元中」と進み具合を出し、チェックポイントとログから再生する。見えているリージョンを先に組み、できた時点で書けるようにする。この場合は P1 の対象外とし、別に数える。

### 4.17 undo / redo の永続モデル

- **単位**: undo グループ（`grp`）がユーザーの 1 回の行為に当たる。例: 1 本のストローク、投げ縄での移動、貼り付け、問い（カードの作成から答えの完了まで）、版の採用（アンカーの付け替えを含む）、赤ペンの反映。
- **仕組み**: `undo {grp}` でそのグループを無効に、`redo {grp}` で有効に戻す。無効なグループの op は、無いものとして扱う。スタックはデバイスごとで、そのデバイスのログから組み立て直せる。新しい行為をすると redo は消える（直前の新しいグループより前に undo したものは redo できない）。
- **途中のグループだけを無効にしても壊れない**: どの op も絶対値を書くので（§4.5）、無効にすると、その項目は「残っている中でいちばん新しい値」に戻るだけである。後から行った移動や版の採用の座標は狂わない。無効にしたことで付き先が無くなった場合は、次のように扱う。

| 無くなったもの | 扱い |
|---|---|
| 手書きが付いていたオブジェクト | その次に新しい、解けるアンカーを使う。無ければ余白置き場に表示する（§4.8） |
| 採用した版 | 前の版に戻り、その版のアンカーが有効になる。採用の後に書いたストロークは、§7.7 の手順で前の版に移す |
| 差し込みの中身（`ed.insert` の `ref`） | その差し込みを描かない |

- **速さ**: 全体を再生し直さない。索引（`oplog.sqlite`。§4.15）から、そのグループが書いた項目だけを引き直す（P14）。
- **永続**: アプリを再起動しても undo できる（再起動後の最初の undo は 300ms 以内 = P14）。深さに上限は無い（Saber は 100 段・メモリ内だけ。editor_history.dart:10）。チェックポイントも undo の限界にはならない（ログが残っているため）。
- **PencilKit の undo**: 自前の UndoManager に置き換えて無効にする（PKCanvasView のサブクラスで `undoManager` を差し替える）。undo の積み方は自前の 1 系統だけにする【要確認 S1】。
- 問いを undo するとカードが消える（交換ログと費用の記録は残る）。

### 4.18 バージョニング

- **形式の版**: `rs-sheet/1`、`rs-inkc/1`、`rs-edition/1`、`rs-print/1`、`rs-pattern/1`、`rs-flow/1`、`rs-flow-vocab/1`、`rs-routing/1`、`rs-budget/1`、`rs-snapshot/1`、`kocr-note/1`、ops の `v`。
  - 追加的な変更では大版を保つ。読み手は未知のフィールドを無視しつつ保持する。
  - 大版が合わないファイルや未知の op を含むシートは、読み取り専用で開く。
  - 互換を壊す変更は大版を上げ、移行処理は新しいファイルを書く（古いログをその場で書き換えない）。
- **内容の版**: 印刷層は不変の版の連鎖（`parent`）、それ以外は無制限の op 履歴で持つ。どの時点にも、op の undo か版の復元（復元も新しい `ed.adopt`）で戻れる。

### 4.19 Windows からの閲覧と編集

Vault の `.git` を GitHub private リポジトリへ送るので、Windows ではそのリポジトリを git clone して使う。クラウドのファイル同期には頼らない。

| 目的 | 方法 |
|---|---|
| 閲覧 | `git pull` した作業 copy で `view/sheet.pdf`（任意の PDF ビューア）や `view/sheet.md`（Obsidian など）を開く。図は `assets/` にある。 |
| プログラムからの編集 | 作業 copy で `notectl`（Python）を使う: `add-text` / `add-qa` / `add-image` / `validate` / `patterns list` / `export-md` など。自分のデバイスのログに op を追記し、commit して push する。Claude Code のセッションから使うこともできる。 |
| 設定・型・スキル・運び方の編集 | `_system/bible/patterns/*/pattern.json`、`skills/*/SKILL.md`、`styles.json`、`routing.json`、`budget.json`、`_system/flows/patterns/*/flow.json` は作業 copy で直接編集して commit してよい。実行中の周回への差し込みは `notectl flow patch` で追記する（§15.4.7）。アプリは次回の fetch / merge で受け取り、ハッシュの変化を検出して読み直し、検証する。不正なら採用せずにバナーで知らせる。 |
| しないこと | view/ の編集は取り込まない（派生物）。v3 の「`book/*.md` は生成物として直接編集しない」（L83）と同じ原則。本の本文・図・音声・ページ画像はノートの git リポジトリに入れない。 |

スキーマは `_system/schema/` に置く（JSON ファイルは JSON Schema、inkc は CDDL）。

### 4.20 同期と耐障害性

- **置き場所の既定**: ユーザーが初回に選ぶ、iPad 上のサンドボックス外の見えるフォルダ（セキュリティスコープ付きブックマークで保持）。初回の案内では「この iPad」の下に作る。iCloud Drive やほかの File Provider を正本の配送・同期に使わない。
- **正本と履歴を分けない**: 見えるフォルダの Vault が正本で、同じ場所が `.git` の作業 copy でもある。git は履歴・バックアップと、Windows／notectl との受け渡しを受け持つ。
- **常駐しない**: git 操作はアプリが行う。書き込みの切れ目、起動時、オンラインに戻ったとき、手動の「いま送る」で動き、裏に常駐する同期デーモンは要らない。

**書き込みの二層**

「落ちても失わない」ことと「見える正本を整った形に保つ」ことを、別の層に分ける。

| 層 | 場所 | 受け持つこと | いつ書くか | 協調ロック |
|---|---|---|---|---|
| 1 ジャーナル | アプリのサンドボックスの `Application Support/RSJournal/` | 操作から 1 秒以内の永続化（P23a） | 500ms ごと、またはアイドル時。追記して fsync | 使わない |
| 2 Vault | iPad 上の見えるフォルダ `ReadingSheet/`。`.git` の作業 copy | 長く残す正本、Windows からの閲覧と編集、git の履歴 | 下の「移し替えの契機」でまとめて | NSFileCoordinator を通す |

版 3.1 までは、500ms ごとに Vault のファイルへ直接、協調書き込みと fsync をしていた。これをやめた理由は 2 つある。
- 協調ロックは、ほかのプロセスがファイルを読んでいる間などに待たされうる。待ち時間に上限が無いので、1 秒以内の永続化を約束できない。
- 書いている途中の細かい追記が見える正本にそのまま出ると、git が半端な境目を拾いやすい。ジャーナルで受け、書き込みの切れ目にまとめる方が、正本も履歴も分かりやすい。

```
Application Support/RSJournal/<vault_id>/
├─ sheets/<sheet_id>/   sheet.json  ops/…  ink/…  llm/…  assets/…  editions/…   Vault のパッケージの中と同じ名前・同じ中身
├─ system/…             _system/ の追記ログ（bindings・applications・metrics）と、書けずに待っているファイル
└─ transfer.sqlite      ファイルごとの「Vault に移し終えた長さ」とそのハッシュ、最後に移した時刻
```

**規則**

- **書き先はいつもジャーナル**: Vault が使えるかどうか、オンラインかどうかで動きを変えない。版 3.1 の退避箱（`RSOutbox`）はジャーナルに吸収し、廃止した。書き先の切り替えが無くなったので、そのために `session_id` を切る規則も無くした。PDF 文書（§4.12）も同じ仕組みで扱う。
- **先頭一致**: Vault にある自分のセグメントは、いつもジャーナルの同じ名前のファイルの**先頭部分とバイト単位で同じ**である。だから、水位やファイル内の位置は両方で通用し、食い違いは長さとハッシュだけで見つけられる。
- **書く順序**: どちらの層でも、指される側を先に書く。ジャーナルでは「inkc に追記して fsync → 成功したら ops に追記して fsync」。途中で落ちても、残るのは「どの op からも指されていないインクのレコード」だけで、読むときに無視できる。追記に失敗したファイルに書き続けるときは、最後に fsync が成功した長さまで切り詰めてから足す。
- **原子性**: 新しいファイルは一時ファイルに書いてから名前を変える。セグメントは追記専用。末尾の書きかけの行（JSONL）や要素（CBOR）は読み飛ばす。
- **セグメントの区切り**: inkc か ops が 1MB【新規提案】を超えたら、新しい `session_id` に切り替える。区切ったセグメントは二度と変わらないので、git の履歴でも差分が小さい。
- **ロック中**: ジャーナルのデータ保護は `completeUntilFirstUserAuthentication` にする。ロック中の拾い（§5.5）と、章を聞き終えた記録（`flow.step`。§15.4.6）も書けるようにするためである。

**移し替えの契機**（どれも `VaultTransfer.request`。§3.4）

| 契機 | 値 |
|---|---|
| 書き込みのアイドル | 最後の op から 20 秒【新規提案】 |
| 章の移動、シートを閉じる・切り替える | すぐ |
| アプリが裏に回る | すぐ。`beginBackgroundTask` を取り、ジャーナルのフラッシュを先に済ませてから移す |
| アプリが前面に来た | 移し残しがあればすぐ |
| 休まず書き続けている | 前の移し替えから 5 分【新規提案】。端末を失ったときに消える量を抑えるため |

裏に回るときを除き、前の移し替えから 20 秒は空ける。20 秒・5 分・1MB は実機の計測で決め直す。

**移し替えの手順**（裏の専用のキューで 1 つずつ。画面とジャーナルへの書き込みは待たせない）

1. ジャーナルの今の長さ（レコードの区切り）を、今回移す範囲とする。移している間も、ジャーナルには書き続けてよい。
2. 次の順に移す: `sheet.json`（新しいシート）→ アセットと版 → inkc → ops → 交換ログ → チェックポイントと `view/`。Windows やほかの端末から、指す先の無い op がなるべく見えないようにするためである。git 履歴の届く順は保証されないので、読む側の「待ち」（§4.16）は残す。
3. パッケージは名前ではなく `sheet_id` で探す（ユーザーが名前や場所を変えていてもよい）。
4. 協調ロックを取る。10 秒【新規提案】で取れなければ取り消し、30 秒・1 分・5 分と間を空けてやり直す。
5. Vault のファイルの長さとハッシュを `transfer.sqlite` の控えと比べる。
   - 一致すれば、続きだけを追記して fsync する。
   - 一致しなければ（前回の書きかけ、外部からの変更など）、ジャーナルの先頭から一時ファイルに書いて置き換える。書き手は自分だけで、中身はすべてジャーナルにあるので、失うものは無い。
6. 控えを更新する。どの段で落ちても、次の移し替えが手順 5 から正しく続ける。

- **`_system/` の上書きファイル**（型・設定・運び方）: まれにしか書かないので、ジャーナルを通さず、裏のキューから直接、協調書き込みをする。ロックが取れないか Vault が使えないときは `system/` に置いて待ち、書く直前に `expectedHash` を確かめ直す。違っていれば `.conflict` とする。画面には新しい値をすぐに反映する。
- **読むとき**: 自分のデバイスのセグメントはジャーナルから、ほかのデバイス（notectl を含む）の分と、ジャーナルから消した古い分は Vault から読む。
- **ジャーナルから消すとき**: 区切り済みで、Vault の中身とハッシュが一致し、移してから 14 日【新規提案】たったセグメントだけを消す。この間に Vault のセグメントが欠けたり短くなったりしたら、ジャーナルから戻す。パッケージごと見つからないときは、ユーザーが消したのかもしれないので自動では戻さず、バナーで尋ねる。アセット・版・取り込んだ PDF も同じ扱いにする。ジャーナル全体が 500MB【新規提案】を超えたら、移し終えたものを古い順に、14 日を待たずに消す（移していないものは消さない）。
- **移せないまま時間がたったとき**: 設定の「保存場所」に、最後に移した時刻と残りの量を出す。24 時間【新規提案】を超えたら、バナーで知らせる。ブックマークが失効していれば、フォルダの選び直しへ導く。選ばれたフォルダの `vault_id` が違うときは、黙って移さずに確認する。
- **端末のバックアップ**: `RSJournal/` は対象に含め、`RSCache/` は除く。

**git による履歴と受け渡し**

- Vault の根に `.git` を置き、アプリが操作する。Vault の根にある旧配置の `books/` だけを `/books/` として `.gitignore` に入れ（`library/` の下にあるユーザーの `books` フォルダは除外しない）、`.DS_Store`、`*.icloud` も除外し、本の本文・図・音声・ページ画像はノートのリポジトリに入れない。本の配送ルートは Vault の外にある。
- 送り先はノート専用の空の GitHub private リポジトリ。アクセストークンは Keychain にだけ置き、Vault や設定ファイルには書かない。アプリは push する前に GitHub API で `private` を確かめ、公開か確かめられないリポジトリには送らない。`main` 以外のブランチを持つ既存の共有リポジトリにも送らない。remote に履歴があるときは、remote の `vault.json` と手元の `vault_id` が同じことを確かめる。
- **commit の切れ目**: Vault への移し替えが成功した直後に、まずローカルで commit する。起動時・オンライン復帰・設定の「いま送る」でも同じことを行う。
- **同期の順序**: commit → fetch → merge → push。push できなければ commit は残り、状態は「送り残し」になる。次の書き込みの切れ目、オンライン復帰、手動の指示でやり直す。通信や認証の失敗でファイルを書き換えたり、履歴を巻き戻したりしない。GitHub に送れないほど大きな PDF は commit を作る前の取り込み時に断る（§4.12）。
- **マージ**: 追記ログ（`.jsonl`）が競合したときは、op の `id` で重複を除いて両方の行を残す。インクは `sid`、op は `id` で、読む側でも重複を除く。`.jsonl` 以外が競合したときは手元を残し、remote 側を `*.remote-<hash>` に保存して commit し、ユーザーが見て直せるようにする。
- **ブランチ**: ノート専用リポジトリの `main` を使う。ここはソースコードの開発ではなく、アプリが自動で履歴を置く場所なので、PR を経由しない。
- **Windows / notectl**: Windows は同じ private リポジトリを clone する。閲覧は pull、編集は notectl で自分専用のデバイスログに追記して commit + push する。アプリは次回の fetch / merge で受け取る。op id の名前空間は `<device_id>.<session_id>.<連番>` なので、notectl と iPad が同じログを書くことはない。
- **クラウドに退避されたファイルの防衛**: 見えるフォルダを誤って iCloud などへ置き、実体が `.名前.icloud` の置き札だけになっているときは、git には削除に見える。アプリはこの置き札を見つけたら commit せず、取り寄せを促す。これは iCloud を使う仕組みではなく、誤って選んだときに履歴を壊さないための止まり木である。

**失う範囲**

| 起きたこと | 失うもの |
|---|---|
| アプリの強制終了・クラッシュ | 最後の 1 秒以内の操作（P23a） |
| GitHub や回線が使えない | 無し。ローカルの commit に残り、使えるようになったら push する |
| アプリの削除、端末の故障・紛失 | まだ Vault に移していない分。Vault へ移し終えていても push できていなければ、その commit も失う。通常は最後の書き込みの切れ目まで戻れる |

**そのほか**

- **Windows から見えるまで**: 移し替えの契機（書き終えて 20 秒、書き続けていれば最長 約 5 分）に、アプリの commit + push と、Windows 側の pull の時間が加わる。
- **重複作成**: sheet_id が決定論的なので、2 台で同時に作っても同じシートとしてマージされる。
- **外部からの直接編集**: Vault の見えるフォルダを iPad 上でほかのアプリから直接編集することは想定しない。外部からの編集は git clone 側に限定し、アプリは fetch / merge の結果を読む。

---

## 5. 画面・インタラクション設計

### 5.1 iPad mini（8.3 インチ）を前提にした画面設計（ADDENDUM-1）

#### 5.1.1 寸法と画面の予算

- 対象: iPad mini 第 6 世代（A15、メモリ 4GB）、A17 Pro 世代（8GB）、A20 Pro 世代（12GB、2026-11 発売）。論理解像度は縦持ちで 744×1133pt、326ppi（1pt ≒ 0.156mm）。A20 Pro 世代の論理解像度は【要確認】。
- **画面の予算**（P28）:
  - 書いている状態で常に出ている UI は画面面積の 5% 以下にする。内訳は右端のミニマップ 10pt 幅（1.3%）、マイク 48pt の円（0.3%）、パネルの取っ手 36pt（3.2%）で、縦持ちで合計 4.8%。
  - 上のバー（40pt）を出したときでも 8.3% にとどめる。
  - タップの的は 44pt 以上（HIG）。
  - よく使う操作（マイク、拾う）は片手の親指が届く下側に置く。

#### 5.1.2 作業面を圧迫しない構成（A1-1: 貼る・書く・問うが窮屈にならない）

- キャンバスは画面いっぱいに広げ、UI はすべてその上に重ねる（UI を出してもキャンバスは縮まない）。
- **上のバー（40pt）**: 書き始めると（2 本目のストロークから）自動で隠れ、スクロール中も隠れる。画面の上端をタップするか、空白を指でタップすると戻る。中身は左から順に、≡（ライブラリ）、書名（タップで目次）、ペンのプリセット 5 つ、マーカー、消しゴム、投げ縄、図形、＋（挿入: 画像・テキスト・テープ・リンク・図の空枠・要素）、undo、redo、⋯（ズームウィンドウ・定規・レーザーポインタ・読み取り専用・書き出し・設定）。
- **下のパネル**（3 段階の高さ）: 畳んだ状態は 36pt で、ミニプレーヤー（▶／❚❚・章名・「拾う」）だけが見える。中は画面の 45%、大は 88%。パネルはキャンバスの上に重なり、キャンバスは「今触っている点」がパネルより上に見えるよう自動でずれる。横持ちでは左側に 320pt 幅で重ねる。
- **マイク**（48pt の円）: 右下、パネルの取っ手の上に置き、ドラッグで動かせる。長押しで問い方を選べる（深く、本全体で、画像なしで）。
- **ミニマップ**: 右端の 10pt の帯。触ると 56pt に広がり、リージョン名が出る。なぞるとスクロールし、タップするとそのリージョンへ飛ぶ。
- **Pencil で道具を変える**: Pencil 2 のダブルタップはシステムの設定に従う（消しゴムに切り替え、前の道具、パレット）。Pencil Pro のスクイーズではペン先にラジアルパレット（プリセット 5・消しゴム・投げ縄・マイク・undo）が出る。バレルロールはペン先の角度に効く。
- **貼る**: 図トレイから図をシートへドラッグするか、「置く」をタップすると今触っている点の近くに自動で置く（細かい位置合わせは要らない。【新規提案】根拠: 狭い画面での精密なドラッグは手間）。長押しして「貼り付け」を選ぶと、その点に置く。
- **書く**: ズームの停止点（§5.1.3）、ズームウィンドウ、「余白を開く」（§5.1.4）。
- **問う**: マイク 1 タップ。録音中に指でタップした場所が指さしになる（§5.6）。

#### 5.1.3 ズームと表示 — 全体を把握する粒度と、書き込む粒度の行き来（A1-2）

ズームには 3 つの停止点を持たせ、縦横それぞれで計算する（シート幅 595pt、本文 9.5pt の場合）。

| 停止点 | 縦持ちの倍率 | 横持ちの倍率 | 画面上の本文の大きさ（縦持ち） | 用途 |
|---|---|---|---|---|
| 全体（Overview） | 1.25（幅に合わせる） | 1.90（幅に合わせる） | 11.9pt ≒ 1.85mm | 構造をつかむ（意味ズームで補う） |
| 読む（Read） | 2.0 | 1.90 | 19pt ≒ 2.96mm | 読む、問う、拾う |
| 書く（Write） | 2.6（2.2〜3.2 で調整できる） | 2.6 | 24.7pt ≒ 3.85mm | 手書き |

- 指のダブルタップで「読む」と「全体」を行き来する（タップした点を中心にする）。ピンチは連続的に変わり、停止点の ±8% に入ると吸着する。
- **意味ズーム**【新規提案】（A1-2 への答え）: 画面上の本文が 13pt 未満になったら、文字の層（GlyphPlane）は見出しと囲みの重要語を画面上で 13pt 以上の大きさで描き、本文は灰色の線に置き換え（グリーキング）、図はサムネイルに、問答カードは「Q」チップと最初の 1 行に畳む。ブロックの種類が DSL に入っているので、決定論的にできる。
- **全リージョンの一覧**（倍率 0.4〜0.6）: リージョンのサムネイル（キャッシュしたタイル）に章名を添える。タップでそこへ飛ぶ。
- **読む幅で開く**（リフロー）【新規提案】: 節を選んで「読む幅で開く」を押すと、その節の DSL を mini の幅で 1 段に流し直し、全画面で表示する（本文 17pt、図は全幅）。ここでは読む・拾う・問うができる。手書きの幾何を正本の 1 つに保つため、このモードでは書かない。「ここに書く」で書くズームの該当ブロックへ戻る。
- **ズームウィンドウ**（Goodnotes の機能）: 画面下の 30% を拡大の帯にする。読むズームのまま小さな書き込みができ、書き進めると帯が自動で右へ進む。
- **答えに追従する**: 答えが流れ込んでいる間は、対象と答えが両方見えるようにビューポートを最小限動かす（スクロール、必要なら少しズームアウト）。ユーザーが自分で動かしたら追従をやめる。
- **現在地の表示**: スクロール中は上部に章名を浮かべる（自動で消える）。

#### 5.1.4 組版が LLM の生成物であることを活かす（A1-3: 固定レイアウトを前提にしない）

1. **幾何はエンジンが決める**ので、同じ版から「読む幅で開く」と意味ズームが作れる。LLM の呼び出しは要らない。
2. **余白を開く**【新規提案。根拠: 実物の「手書きが乗る余白」（A6）と handout-notes L31】: ブロックの間を長押しして「余白を開く」を選ぶと、`ed.insert {kind: space, h: 48}` が入る。下の内容は決定論的に下がり、アンカーの付いた手書きもついてくる。密なシートでも、清書し直さずに書く場所が作れる。
3. **図の大きさ・位置の微調整**（`ed.override`）も LLM なしで即座に反映する。
4. **書き込み用の余白を予約する**【新規提案】: ユーザーがどの種類のブロック（どの型）の周りに書き込むことが多いかを集計し（ブロックの種類ごとのインク密度）、清書の入力に渡す。清書はそこに `space` ブロックを置く。
5. **幅を選べる**: `geometry.width` はシートごとの値（既定 595）。mini を優先する幅（480pt。縦持ちで幅に合わせると倍率 1.55、本文 14.7pt）で組み直した版も作れる。既定を 595 にするのは、PDF と Windows での閲覧で塾プリント並みの密度を保つため（U-3）。
6. **密度の違う版**: 同じ材料から密な版とゆったりした版を作り、切り替えて比べられる（版の履歴。§5.3 の画面F）。

#### 5.1.5 大きな画面での伸び方（A1 L16 ／ A2-3 の範囲で）

構成は変えない。画面が広ければ「幅に合わせる」倍率が上がって文字が大きくなる。横幅が 1000pt 以上あればパネルを重ねずに横に並べて固定できる（設定）。大きな画面のための専用の画面・機能・役割分担は設計しない。

### 5.2 入力の規則

| 入力 | 動作 |
|---|---|
| Pencil | 常にインク（`drawingPolicy = .pencilOnly`）。設定で指でも描けるようにでき、Pencil を検出したら自動で戻す（Saber と Goodnotes にもある） |
| 指 1 本 | スクロール。タップでオブジェクトを選ぶ。空白のタップで UI の表示を切り替える |
| 指 2 本 | ピンチでズーム。2 本指タップで undo |
| 指 3 本のタップ | redo |
| 指のダブルタップ | 読む ↔ 全体 |
| 指の長押し | メニュー（貼り付け、ここに問う、余白を開く、挿入。選択中なら型にする・清書） |
| Pencil のダブルタップ（Pencil 2 / Pro） | システムの設定（`UIPencilInteraction.preferredTapAction`）に従う |
| Pencil のスクイーズ（Pro） | ペン先にラジアルパレット（`preferredSqueezeAction` を尊重する） |
| 書いた後に 0.5 秒止める | 図形補正（hold-to-snap） |
| ハードウェアキーボード（任意） | ⌘Z / ⇧⌘Z、⌘F、スペースの長押しでマイク |

### 5.3 画面一覧と状態遷移

| 画面 ID と名前 | 役割 |
|---|---|
| 画面A 初回設定 | 保存場所を選ぶ（1 回だけ）。API キーは後で入れてもよい |
| 画面B シート | 主画面。書く・問う・清書・赤ペン・型にする |
| 画面C パネル | タブは 聞く・図・本文・目次・拾い・型。シートの上に重なる |
| 画面D ライブラリ | 最近・本・フォルダ・検索（モーダル） |
| 画面E PDF 文書 | ページの注釈、サムネイル、ページ操作、シートへ送る |
| 画面F 版の履歴 | 版の一覧、比較、復元 |
| 画面G 型の一覧 | 型コレクションの閲覧・編集・適用・初期在庫の登録（§7） |
| 画面H 設定 | API キー、ルーティング、予算、STT／TTS、Pencil、ズームの停止点、保存場所（ジャーナルに残っている量と、最後に Vault へ移した時刻。§4.20）、ノートの git（送り先、送り残し、いま送る）、本の配送フォルダ、書き出し、保持方針 |
| 画面I 運び方の一覧 | ワークフローパターンの閲覧・編集・有効化・割り当て・版の履歴（§15.6）。ふだんの運びのために開く必要は無い |

**画面B（シート）の状態**

| 状態 | 入る条件 | 表示 | イベント → 次の状態 |
|---|---|---|---|
| Write（既定） | 起動時、他の状態が終わったとき | キャンバス、ミニマップ、マイク、（上のバー） | 投げ縄・タップで選択 → Select ／ マイク → Ask.Recording ／ 清書 → Job.Preparing ／ 赤ペン道具 → Akapen ／ ダブルタップ → Overview ／ 長押し → メニュー |
| Select | 何かを選んでいる | ハンドル、操作バー（移動・拡縮・回転・色・複製・削除・型にする・問う・清書・テキスト化） | 空白をタップ → Write ／ 型にする → Nominate ／ 問う → Ask.Recording（対象＝選択）／ 清書 → Job（範囲＝選んだ節） |
| Ask.Recording | マイクを押した | 波形、途中の書き起こし、指さしのハイライト | 1.2 秒の無音かマイクの再押下 → Ask.Sending ／ キャンセル → Write |
| Ask.Sending | 書き起こしが確定した | 問いカード（確定した文）、送信中の表示 | 最初のトークン → Ask.Streaming ／ オフライン → Ask.Queued ／ 予算超過 → Ask.Confirm |
| Ask.Streaming | トークンを受信中 | 答えが流れ込む。ビューポートが追従する | 完了 → Write（カードを固定）／ エラー → Ask.Error |
| Ask.Queued / Ask.Error / Ask.Confirm | 送れない、失敗、予算超過 | カードに状態と「送る」「やめる」 | 送る → Ask.Sending ／ やめる → Write |
| Job.Preparing | 清書・赤ペン反映・型の適用 | 対象の範囲と見込み費用 | 実行 → Job.Running ／ 予算超過 → Job.Confirm |
| Job.Running | 実行中 | 進捗。アプリが裏に回っても続ける（BGContinuedProcessingTask） | 完了 → Job.Preview ／ 失敗 → Job.Error |
| Job.Preview | 検証とレイアウトが済んだ | 前後の比較（スワイプで切り替え）、動く手書き、余白置き場に行く数 | 採用 → Write（`ed.adopt`）／ 節ごとに採用 ／ やめる → Write |
| Akapen | 赤ペン（校正）の道具を選んだ | 赤ペンの縁取り、「反映」ボタン | 反映 → Job.Preparing（reason = akapen）／ 道具を戻す → Write |
| Overview | 全体以下のズーム | 意味ズーム、リージョンのラベル | タップ → Write（読むズームで）／ ピンチ → Write |
| Focus | 「読む幅で開く」 | 節のリフロー（読む・拾う・問う） | ここに書く → Write（該当ブロックへ）／ 閉じる → Write |
| Nominate | 「型にする」 | 下から出るシート（§7.5） | 保存 → Write（トーストと取り消し）／ やめる → Select |
| Flow | 周回の印をタップした | 運び方のシート（§15.6。区分ごとのパターン、次の一手、ステップの一覧） | 差し替え・ステップを足す・残す → Flow のまま（保存でトースト）／ 閉じる → Write |

**画面C（パネル）**

- 高さ: 畳む ⇄ 中 ⇄ 大（取っ手のスワイプかタップ）。章を聞き終えたら自動で畳む。
- タブ:
  - 聞く: プレーヤーと本文の追従。
  - 図: 今の章の図トレイ。図キューで先頭が更新される。
  - 本文: 章の本文。長押しで拾う・問う。
  - 目次: 章の一覧。タップでリージョンへ移動し、その章を「今の章」にする。
  - 拾い: 今の章の拾いと問答、版が使わなかった素材。
  - 型: 型の一覧と適用（画面G の縮小版）。
- プレーヤーの状態: Stopped → Playing ⇄ Paused → ChapterEnded。章末の既定は止まる（そのまま §5.4 の手順 B に入る）。「続けて次の章」にもできる（運び方の引数 `after_chapter`、または初期在庫の WS2。§15.5）。
- 畳んだ状態のミニプレーヤーの左端に、周回の印（「1周 5/12」）を出す。タップで運び方のシート（§15.6）。

**画面A（初回設定）**（インストール後に 1 回だけ）

1. 「この iPad に ReadingSheet フォルダを作る」→ Files の「この iPad」を開いた状態でフォルダピッカーが出る → 作成して選ぶ → 完了。以後は出ない。本の配送フォルダ（MACBOOK-12 の Samba 共有）は、あとで設定から選ぶ。
2. API キー（任意。後からでもよい）。
3. マイクと音声認識の許可は、最初にマイクを使うときに求める（起動時には何も聞かない）。

**画面D（ライブラリ）**: タブは 最近 ／ 本（状態: 受信中・新着・1 周目・2 周目・…、最後に聞いた章）／ フォルダ ／ 検索。タップするとそのシートを前回の位置で開く。

**画面E（PDF 文書）**:
- ページを縦に並べて表示し、サムネイルの引き出し、ページ操作（追加・白紙の挿入・移動・複製・削除）を持つ。
- 道具はシートと同じ。
- 投げ縄で選んで「シートへ送る」を押すと、切り抜いた画像と抽出したテキストが、出典付きで今の本のシートに入る。

**画面F（版の履歴）**: リージョンごとに版を新しい順に並べる（日時、周回、理由、使った型）。2 つの版を重ねて比べる。復元は新しい `ed.adopt` になり、undo できる。

### 5.4 準備ゼロの手順（BRIEF-6 のマスト要件）

以下の手順のうち、アプリが行う段（章末の先読みと画面の移動、周回の開始）は、§15 の初期在庫 WS1 のステップ（L1〜L3）として実行する。本が届いたときのシートの生成は、パターンでは外せない実行基盤の保証である（§15.1）。時間の予算（P1〜P4）は、運び方を差し替えても守る。

**A. 起動 → 書き始め**

| 手順 | ユーザー | アプリ | 時間の予算（mini A15） |
|---|---|---|---|
| 1 | アイコンをタップ | プロセスが起動し、`launch_state.json` を読む | 約 500ms（システム分を含む。仮の配分） |
| 2 | — | 起動用キャッシュ（最後の画面の画像と、その周りだけの軽い PKDrawing。§3.6）を表示し、道具を復元する | 約 300ms（仮の配分） |
| 3 | Pencil を置くと書ける | — | 合計 1.0 秒以内（P1。余裕 約 200ms） |
| 3b | — | 見えているリージョンの全部のインクと層に差し替える（Pencil が離れている間に） | 書けるようになってから 0.5 秒以内 |
| 4 | — | 裏で Vault を開き、足りない op を再生して合流させ（§4.16）、配送を走査し、索引を更新する | 書く操作を妨げない |

- 1 冊分のインク（1 万本）を起動の途中で読むことはしない。手順 1 にかかる時間は、システムと署名の種類に左右され、アプリでは縮められない部分がある。S10 で実測し、それだけで予算を使い切る場合は、数値を示して P1 の扱いを諮る（§10.2 の関門の規則）。
- 起動時にダイアログを出さない。権限の確認、ネットワーク、同期のいずれも待たない。
- インストール後の最初の起動だけ画面A を通る。その後は最新の配送本のシートを開く。本が 1 冊も無ければ「本がまだ届いていません」と表示し、PDF の取り込みと塾プリントの型の登録（§7.3）への入口を出す。

**B. 聞き終わり → ノート開始**

| 手順 | ユーザー | アプリ | 時間 |
|---|---|---|---|
| 1 | パネルで章を聞いている（画面オン） | 章末の 10 秒前から、そのリージョンのタイル・図トレイ・STT エンジンを先に読み込む | — |
| 2 | 章が終わる | パネルを畳み、シートを該当リージョン（拾い帯の先頭）までスクロールし、図トレイに章の図を出し、マイクを使える状態にする | 0.5 秒以内（P3） |
| 3 | Pencil で書く、またはマイクで問う | — | タップ 0 回 |

- **ロック中に聞き終えた場合**: 章末にローカル通知「第3章を聞き終わりました」を出す → タップ → ロック解除 → 手順 2 の状態で前面に出る（その 0.5 秒後には書ける）。
- **アプリの外で聞いた場合**: 起動すると、ふだんと同じく前回の場所が開く。「続きの章へ」のチップは出さない（U-32 の決定）。章の切り替えは目次の 1 タップ（準備ではなく移動）。

**C. 新しい本が届く**

| 手順 | 誰が | 内容 | 時間 |
|---|---|---|---|
| 1 | Pro 3（kocr の deliver） | Samba ライブラリの `<book_id>/` に書き出し、最後に `delivery.json` を置く | — |
| 2 | Samba / Files | MACBOOK-12 の共有を iPad の Files から見えるようにし、アプリが選んだ配送フォルダの下に置く | 回線しだい |
| 3 | アプリ（前面にいるときの走査） | delivery.json を検証（全ファイルのハッシュ）→ 揃っていれば取り込む → `library/` にシートを自動生成（章リージョン付き）→ 本棚に「新しい本: …」チップ | 前面に出てから 2 秒以内（P4） |
| 4 | ユーザー | チップをタップ → シートが開き、プレーヤーが第 1 章で待つ | 0.5 秒以内 |

ファイルがまだ揃っていなければ「受信中」と表示し、揃った時点で自動的に次へ進む。共有に届かないときは「共有に届きません」と分けて表示し、取り込み済みの本文と図は端末内のキャッシュから開く。

### 5.5 聞く・拾う

- **音源**:
  1. 端末内 TTS（既定。U-4）: AVSpeechSynthesizer の日本語音声（高品質音声が入っていればそれ）で、blocks.jsonl から章の音声ファイルを先に作って再生する（§8.4）。キューは書き出しのマーカーから正確に取れる。v3 の TTS 契約に従い、図は既定で読まない、ルビは読みを使う、〔判読不能〕は読まない。
  2. kocr の音声（`audio/<chapter>.m4a`）と `timing/<chapter>.json`（kocr 側で出す場合。U-16）。
  - どちらも「音声ファイル＋時刻対応」の同じ形で再生するので、プレーヤーは 1 つで済み、ロック中も安定して流れる。
- **本文の追従**: 本文タブが再生に合わせてスクロールし、今のブロックを強調する。
- **図キュー**: 再生位置が図のアンカー（`anchor.seq/idx`）を過ぎると、図トレイの先頭にその図を出して軽く光らせる。音声の合図は既定で入れない（v3 L69 の skip）。
- **拾う**（どれも再生を止めない。拾いは 150ms 以内に拾い帯に現れ、周回の印が付く = P11）:
  - (a) ミニプレーヤーの「拾う」で今のブロックを拾う。
  - (b) 本文の語を長押しして「用語として拾う」。
  - (c) 図トレイの図をタップして「拾う」（拾い帯へ）。シートへドラッグすると図オブジェクトとして置く。
  - (d) プレーヤーが前面のとき、Pencil のダブルタップを「拾う」に割り当てられる（任意）。
  - (e) ロック中は Control Center のコントロールか Siri の App Intent「拾って」（S14 で確認）【要確認】。
- **聞きながら問う**: マイクを押すと再生が一時停止し（設定でダッキングも選べる）、録音が終わると自動で再開する。答えは再生を止めずにシートに固定される（知らせ音は任意）。
- **章末**: 既定では止まって手順 B に入る。続けて聞く設定もある（1 周目を通しで聞くとき向け）。

### 5.6 問う（声＋指さし）

| 手順 | 内容 | 目標 |
|---|---|---|
| 1 | マイクをタップ（またはスクイーズ）すると録音が始まる。STT エンジンはシートを開いた時点で読み込んでおく | 100ms 以内（P12a） |
| 2 | 話しながら指さす。録音中のタップは番号付きの印になる。録音中に Pencil で描いた囲みは指さしで、インクにはならない（終わると消える。残す設定もある） | — |
| 3 | 1.2 秒の無音かマイクの再押下で確定 → 書き起こしの確定 → 差し込み位置に問いカードが出る | 書き起こしの確定は 500ms 以内（P29）、話し終えてからカードまで 600ms 以内（P12b） |
| 4 | 送信し、答えをカードに流し込む。ビューポートは追従する | 最初のトークンまで p50 で 2.5 秒以内（P12c） |
| 5 | 完了するとカードを固定する（state = done）。op を永続化し、交換ログに書き、カードの脚に費用を小さく出す（表示は切り替え可） | 600 字の答えが p50 で 12 秒以内（P12d） |

- **対象の決め方**（優先順）: 明示したもの（選択、録音中のタップ、録音中の囲み）→ 60 秒以内に貼った・拾ったもの → 再生中の図キュー（プレーヤーが動いていれば）→ 今のリージョン（対象なし）。決まった対象は 100ms 以内に枠で光らせ、何について聞いているかが見えるようにする。
- **差し込み位置**:
  - 対象が印刷ブロックか図 → そのブロックの直後に `ed.insert`。
  - 対象が拾い → 拾い帯のその拾いの直後。
  - 対象が自由に置いたオブジェクト → その下（リージョン基準）。
  - 対象なし → リージョンの流れの末尾（拾い帯の前）。
- **答えのカード**: 幅は段の幅。中身は、Q の行（小さな灰色の文字に周回の印）、答え（SMD）、出典の印。脚には ▶（読み上げ）、↻（作り直し）、⋯（深く ＝ ask.deep、本全体で ＝ T2 を本全体に、固定 ＝ locked、削除）。
- **続けて聞く**: カードをタップしてからマイクを押すと、そのカードの問答を文脈に含めて続きを聞ける。答えは同じカードの続きとして積む。

### 5.7 貼る

- **貼り付け**（長押し → 貼り付け）: 画像はその点に画像オブジェクトとして、テキストはテキストオブジェクトとして置く。複数あれば重ねて置く。
- **他のアプリからのドラッグ＆ドロップ**（マルチタスク表示のとき）も同じように扱う。写真、ファイル、カメラ、書類スキャンは＋メニューから。
- **スクリーンショットの照合**:
  1. 貼った画像に `RKBooks.matchScreenshot` をかける。Vision の文字認識結果を、今の本の blocks.jsonl と n-gram で突き合わせ、画像の特徴（VNFeaturePrint）を図と突き合わせる。
  2. しきい値を超えたら、チップ「本の図 f0041-1 に置き換える／本文 41-3〜41-6 を引用にする」を出す（1 タップ）。
  3. 置き換えると、kocr のきれいな図（アセット）と出典になる。超えなければ画像のまま残す。
- **最近のスクリーンショット**: ＋メニューの「最近のスクショ」（PHPicker を使うので、写真ライブラリ全体の許可は要らない）。

### 5.8 清書・版・赤ペン・型（画面での操作）

手順の詳細は §7 で定める。タップ数は次のとおり。
- 清書: 範囲（節・章・シート全体）を選ぶ → 「清書」→ プレビュー → 「採用」。最短 3 操作。
- 赤ペン: 赤ペン道具で書き込む → 「反映」→ プレビュー → 「採用」。
- 型にする: 投げ縄で囲む → 「型にする」→ 「保存」。3 操作（P28）。
- 型を当てる: 節を選ぶ → 「型を当てる」→ 型を選ぶ → プレビュー → 「採用」。
- 運び方（§15.6）: 差し替え 4 手、実行中にステップを足す 4 手、周回の運び方を残す 2 手。清書・初版・赤ペンの反映は、運び方のチップからなら 2 手（チップ → 採用）。

### 5.9 書く機能の振る舞い（Goodnotes 相当。持ってくる理由と対応は §9）

| 機能 | mini での振る舞い |
|---|---|
| ペンのプリセット | 5 つ。既定は 黒ペン・赤ペン・青ペン・黄マーカー・鉛筆。赤と青は【実物】の手書きの色（handout-notes L15「赤・青ペン」、H1 p.3〜4・H2 p.1 の赤線）。長押しのポップオーバーで、インクの種類（PencilKit の 8 種）、太さ、色（パレットとピッカー）、不透明度（マーカー）、線種（実線・破線・点線）を変える。破線・点線は、書いている間は実線で見え、ペンを離すと区切られる（PencilKit の道具に線種が無いため。U-28）。選択・消しゴム・undo では 1 本の線として扱う |
| 書き味のパラメータ | PencilKit は補正の強さ・筆圧カーブ・ペン先の鋭さを公開していない。この差は U-9 で扱う（書き終えた後に補正する案） |
| 消しゴム | モードは 精密（円の中だけを消す。`.bitmap` / `.fixedWidthBitmap`）、標準（線の一部を消す。iOS 27 の消去パスで部分ストロークに分ける）、ストローク（線ごと消す。`.vector`）。マーカーとペンはキャンバスが別なので（§3.6）、どのモードも RSCanvas が軌跡を受け、触れたストロークだけに消去パスを適用する。フィルタ（ペン／鉛筆／マーカー／テープ）も同じ経路で扱う。自動解除（ペンを離すと前の道具に戻る）、ジグザグで消す（任意） |
| 投げ縄 | 自由形・矩形。対象はインク・オブジェクト・両方。「70% 以上入っていれば選ぶ」を既定にする（Saber select.dart:15 を参考）。iOS 27 の選択 API を使う。操作は、移動（リージョンや PDF のページをまたいでよい）、拡縮、回転、色の変更、コピー・カット・貼り付け・複製、削除、手書きのテキスト化（PKStrokeRecognizer）、選択範囲の画像化、型にする、問う、清書 |
| 図形補正 | 書いた後に 0.5 秒止めると補正する（線・矢印・矩形・楕円・三角形・多角形・星）。長い線は自動でまっすぐにする（Saber の autoStraightenLines を参考）。図形モード、塗り（インクの下の塗りオブジェクト）、編集ハンドル |
| 定規 | PKCanvasView の定規（`isRulerActive`） |
| テキスト | テキストボックス（SMD）。書体・大きさ・色を選べる。入力は音声入力が既定。手書きからテキストにもできる |
| 画像 | 挿入・貼り付け・ドラッグ。移動・拡縮・回転・切り抜き。重なり順 |
| テープ | テキストを覆い、タップでめくる |
| レーザーポインタ | 一時的に描かれて消えていく線 |
| ズームウィンドウ | §5.1.3 |
| ページ | シート: 任意のリージョンの追加と並べ替え、全リージョンの一覧（サムネイル）。PDF 文書: ページの追加（白紙・罫線・方眼・ドット）、移動、複製、削除、サムネイル一覧 |
| PDF の取り込みと注釈 | §4.12。目次（PDF のアウトライン）、しおり、PDF 内のリンクのタップ、テキスト選択からシートへ送る |
| 検索 | シート内の検索（`UIFindInteraction`。印刷の本文・問答・拾い・テキスト・手書き〔裏で作った認識の索引。§3.6〕）。全体の検索はライブラリから（§5.10） |
| フォルダ・最近・お気に入り | §5.10 |
| 深い undo | 上限なし、再起動後も効く。2 本指・3 本指のタップとボタン。undo ボタンを長押しすると履歴スライダーが出て、ラベル（「ストローク」「移動」「清書 第3章」など）付きのグループ単位で一気に戻れる（【新規提案】根拠: mini で何十段も戻るのは大変） |
| 書き出し | ベクタ PDF（シートは A4 の高さで分割するのが既定。1 枚の長いページも選べる）、PNG（リージョン・選択範囲）、共有シート、印刷（AirPrint） |
| 読み取り専用・ダークモード | 表示のロック。UI はダークに対応し、シートの「暗い紙」表示（層ごとに暗い配色で描き直すだけで、データは変えない。§3.6。Saber の反転表示を参考）も選べる |
| 複数ウィンドウ | UIScene で、同じシートや別のシートを別ウィンドウで開く |
| 音声の録音とストロークの同期 | ⋯から録音する。再生すると、そのとき書いたストロークを強調する（ストロークの作成時刻を使う） |
| 要素（クリップ棚） | 選んだものを `_system/elements/` に保存し、そこから挿入する |
| 書類スキャン | VisionKit で画像か PDF にする |

### 5.10 ライブラリと検索

- **最近**: シートと PDF を最後に開いた順に並べる。**本**: 状態（受信中・新着・1 周目・2 周目…）、最後に聞いた章、費用の合計。**フォルダ**: 物理フォルダで、移動と改名ができる。**お気に入り**: 星を付けたもの。
- **全体の検索**: 本文、印刷の本文、問答、拾い、手書きの文字起こし、PDF のテキスト、テキストオブジェクトを対象にする。本ごとに抜粋付きでまとめ、タップするとその場所へ飛んで強調する。索引は SQLite FTS5 で、日本語は 2 文字ずつ区切ったバイグラムを空白で並べて入れ、標準の分かち書き器で引く（独自の分かち書き器は要らない）。

### 5.11 マインドマップと音声解説（BRIEF-6）

- **マインドマップ**:
  - 置き場所: 見出しのリージョン（`r-header`）にマインドマップのオブジェクトとして置く。周回が変わるときのチップか⋯の「マインドマップを更新」で作り直す。
  - 配置: 横向きの木（中心に書名、1 段目に章、2 段目に節と重要語）。ノードはブロックにリンクしていて、タップで飛ぶ。長押しで編集する（音声かキーボードで改名、固定、削除）。ノードの追加は手書きの認識か入力で行う。
  - 作り直し: 固定したノードと手で編集した内容は、LLM に制約として渡して残す。
  - 見た目は【新規提案】（実物にマインドマップは無い。要件は BRIEF-6）。
- **音声解説**:
  - リージョンごとに「音声解説を作る」を押すと、LLM がブロック単位に区切った話し言葉の台本を書き、端末内 TTS で音声にする。台本の口調は、実物の先生の語り（§7.2 の E2）に合わせる。
  - 音声はリージョンの見出し帯にチップとして置き、再生中は今のブロックを強調する（キュー）。
  - 版が変わったら「古い」印を付け、作り直しを促す。

---

## 6. LLM 連携の設計

### 6.1 役割・モデル・effort（routing.json）

LLM は役割ごとに呼ぶ。役割とモデルの対応は `_system/llm/routing.json`（§4.14）にだけ書き、コードには書かない（topic L8 のモデル独立性）。

| 役割 | いつ呼ぶか | 返すもの | シートのどこに残るか | 出力の形 |
|---|---|---|---|---|
| `ask` | マイクで問うたとき | 答えの本文 | 問答カード（qa）。対象の直後 | SMD のテキスト（ストリーム） |
| `ask.deep` | カードの⋯「深く」「本全体で」 | 長めの答え | 同じカードの続き | SMD のテキスト（ストリーム） |
| `typeset` | 清書（初版・改版・型を当てる） | リージョンの印刷層 | 版（`editions/<eid>/print.json`） | JSON（rs-print-wire/1 → 変換して rs-print/1） |
| `akapen` | 赤ペンの「反映」 | 版への差分と、型・スキルの改訂提案 | 新しい版と `_system/bible/cases/`・`proposals/` | JSON（rs-akapen-wire/1） |
| `nominate` | 「型にする」 | 型の名前・説明・骨格・適用条件の案 | `_system/bible/patterns/<id>/`（ユーザーが確定してから） | JSON |
| `pattern_extract` | 初期在庫の抽出（塾プリント 2 点から 1 回だけ） | 型の候補と出所（ページ・矩形） | 候補一覧（ユーザーが登録してから型になる） | JSON |
| `mindmap` | 周回が変わるときのチップ、⋯「マインドマップを更新」 | ノードと辺 | 見出しリージョンの mindmap オブジェクト | JSON（親を指す平坦な配列） |
| `commentary` | 「音声解説を作る」 | ブロック単位の話し言葉の台本 | audio オブジェクト（端末内 TTS で音声化） | JSON |
| `transcribe` | 手書きの文字起こし（PKStrokeRecognizer が日本語に対応しない場合の代替） | テキスト | 検索索引と view/sheet.md | JSON |
| `conclude` | 2 往復以上の会話のスレッドが区切れたとき（運び方 WS5。§15.3.3） | 会話の結論と、落とす場所の候補の選択 | 結論オブジェクト（concl）。該当箇所の直後 | JSON（§15.8） |
| `flow_edit` | 運び方のシートで、声でステップを足すとき（§15.4.7） | 差し込みの編集の案（ユーザーが確かめてから保存） | シートの op `flow.run.patch` | JSON（§15.8） |

- **既定のモデル**: すべての役割で最上位の Claude Fable 5.2（`claude-fable-5-2`）を使う。安い方へ切り替える（格下げ）のは、ゴールデンセットで品質差が無いことを実測し、数値をユーザーに見せて承認を得た後に限る（topic L16 の規則を LLM 連携にも適用する。U-5）。
- **effort**: API の `output_config.effort` で指定する。Fable 5.2 の既定値は `high` で、適応的な思考（thinking）は常に有効である。既定はすべての役割で `high` とする。effort を下げるのも格下げと同じ扱いで、実測と承認が要る（U-5）。問いの最初のトークンまでの時間（P12c）を満たせない場合は、S7 の実測値を示して判断を仰ぐ。
- **予備のモデル**: 過負荷（529）や障害で最上位が使えないときに限り、`fallbacks` の Opus 5.5 に切り替える。カードの脚に使ったモデルを出す。設定で無効にできる（U-5）。
- **max_tokens**: 思考トークンも出力の上限に含まれる（Fable 5.2 の資料: 「It's a hard limit on total output (thinking plus response text)」）。上限には思考の分も見込む。ask 4,000、ask.deep 16,000、typeset 32,000、akapen 16,000、pattern_extract 32,000、mindmap・commentary 8,000、conclude・flow_edit 3,000、nominate・transcribe 2,000。

### 6.2 経路と、API／サブスクリプションの使い分け

| 経路 | 仕組み | 課金 | 使う役割 | 制約 |
|---|---|---|---|---|
| **A. API 直結（既定）** | アプリが HTTPS で Messages API を直接呼ぶ（SSE ストリーミング）。API キーは Keychain にだけ置く（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`） | 従量。支払いは (a) Console のプリペイド残高、または (b) Max／Ultra 加入者に毎月付く API クレジット（Max は月 $100、Ultra は月 $200。Claude API が対象で Claude Code は対象外。毎請求期間で失効し繰り越さない。加入 7 日後から受け取れ、Console の組織にひも付ける） | すべて | ネットワークが要る |
| **B. agent_session（任意）** | アプリがジョブファイルを `_system/jobs/inbox/<job_id>.json` に書く。Windows 側の実行役（kocr と同じ Pro 3 上の常駐プロセス）が拾い、サブスクリプションの CLI エージェントで処理して `_system/jobs/out/<job_id>.json` に書く。アプリは前面に来たときに結果を取り込む | サブスクリプションの利用枠（限界費用はほぼゼロ。v3 L111 と同じ考え方） | 時間に追われない役割だけ（typeset の一括、mindmap、commentary、pattern_extract）。ask には使わない | 撮影中は起動しない（v3 L33）。結果が届くのは同期の後。サブスクリプション規約で許されるかは【要確認】。iPad 側には常駐を置かない |
| **C. 端末内** | STT（SpeechAnalyzer）、TTS（AVSpeechSynthesizer）、手書き認識（PKStrokeRecognizer）、スクリーンショット照合（Vision の文字認識と特徴量） | 無料 | 音声・認識・照合 | 日本語の手書き認識は【要確認 S4】 |
| **D. 他社のモデル** | routing.json の `provider` でアダプタを差し替える | 各社 | 任意 | 最初に実装するのは Anthropic のアダプタだけ。差し込み口（`LLMProvider` プロトコル）は用意する |

- **推奨**（U-7）: A を既定にする。ユーザーが Max か Ultra に加入しているなら、その API クレジットを A の支払いに充てる（§6.10 の見積もりで、1 冊約 $49 なら Max のクレジットで月に約 2 冊分）。B は、A の費用が気になるときに一括の清書だけを回す選択肢として持つ。
- ジョブファイルの形式（B）: `{"job_id","role","created_at","sheet_id","rid","request":{…§6.7 の入力と同じ…},"prompt":"typeset@4","budget_usd":null}`。結果: `{"job_id","status":"done|error","result":{…§6.7 の出力と同じ…},"usage":{…},"engine":"agent_session","at"}`。アプリは結果を A と同じ検証（§6.8）にかけてから取り込む。
- **Batch API**（A の派生。50% 引き）: 「初版を作る（全章）」のように急がない一括の清書には「急がない（半額）」を選べるようにする。アプリが送信してバッチ ID を `jobs/` に記録し、前面に来たときに結果を取りに行く。常駐は要らない。

### 6.3 問い（ask）: 送るもの・返るもの・残る場所

**リクエストの骨格**（データ形式の例。キャッシュの区切りは 2 か所）:

```json
{"model":"claude-fable-5-2","max_tokens":4000,"stream":true,
 "output_config":{"effort":"high"},
 "tools":[{"name":"search_book"},{"name":"get_blocks"},{"name":"get_figure"}],
 "system":[
  {"type":"text","text":"(prompts/ask@3.md の本文)"},
  {"type":"text","text":"(本のカード: 書名・目次・拾った用語・今の周回)","cache_control":{"type":"ephemeral","ttl":"1h"}},
  {"type":"text","text":"(章パック: 今の章の本文を seq-idx 付きで、図の一覧をキャプションと internal_text 付きで)","cache_control":{"type":"ephemeral","ttl":"1h"}}],
 "messages":[{"role":"user","content":[
  {"type":"image","source":{"type":"file","file_id":"file_…"}},
  {"type":"text","text":"(文脈 JSON。下記)"},
  {"type":"text","text":"これなんだっけ"}]}]}
```

文脈 JSON（T0・T1。§6.4）:

```json
{"lap":2,"lap_kind":"deepen","rid":"r-ch03",
 "targets":[{"kind":"figure","uri":"kocr://b0042/fig/f0041-1","caption":"…","internal_text":"…","marks":[{"n":1,"u":0.42,"v":0.31}]}],
 "near":[{"uri":"kocr://b0042/b/41-3","text":"…"},{"uri":"rs://sheet/…/r/r-ch03/b/b2?e=e-…","text":"…"}],
 "recent_qa":[{"q":"…","a_head":"（答えの 1 行目）"}],
 "picks":[{"pk":"term","text":"飽和蒸気圧","lap":1}],
 "handwriting_near":["温度一定ならこれ"]}
```

- **ツール**（アプリ内で実行するクライアントツール。ネットワークは使わない）:
  - `search_book(query, scope: chapter|book)`: 本の索引から上位 8 件の `{uri, text}` を返す。
  - `get_blocks(uris[])`: ブロックの本文。
  - `get_figure(fig_id)`: 図の画像（長辺 1,092px）とキャプション・internal_text。
  - ツールを呼べる回数は ask で 2 回、ask.deep で 4 回まで。本の外の知識が要る問いは、ツールを使わず一般知識で答える。
- **返るもの**: SMD のテキスト（§4.10）。プロンプト（`ask@N`）で決める書式は次のとおり。
  - 1 行目に結論を一文で書く。続けて 2〜6 行の説明。既定の長さは 600 字以内。
  - 重要語の囲み（`[[box:…]]`）は 3 つまで。式は `$…$`。
  - 本から取った主張には出典（`[^kocr://…]`）を付ける。出典の無い文は一般知識として扱い、カードでは淡い印で区別する。
  - 指さしの印（①②）がある場合は、その番号で図の部分を指して説明する。
  - 見出しは使わない。口調は常体で簡潔に書く。先生の語りの口調（§7.2 の E2）は、清書で織り込むときに使う。
- **残る場所と形式**:
  1. 確定した問いの文で `obj.add {kind: qa}` を出し、差し込み位置（§5.6）に `ed.insert` で入れる（版が無い 1 周目は拾い帯の該当箇所かリージョン基準）。
  2. ストリームで受け取った本文はメモリに積み、1 秒ごとにまとめて `obj.set {"props.a.smd": …}` で永続化する（途中で落ちても、そこまでの本文は残る）。
  3. 完了したら `obj.set {"props.a.state": "done", "props.a.model": …}` を出す。費用と遅延は交換ログ（§4.14）に書く。
  4. 作成から完了までが 1 つの undo グループになる。
  5. 清書の後は、`keep` ブロックとして流れの中に残るか、本文に織り込まれる（`vis: woven`。手書きが付いておらず固定もされていないときだけ隠す。§7.7）。
  6. view/sheet.md にも Q と A として出る。
- **続けて問う**: カードを選んだ状態で問うと、そのカードの問答を `messages` の前の往復として入れる（同じカードに続きを積む）。キャッシュの接頭辞は変わらないので、キャッシュは効いたままになる。
- **作り直し（↻）**: 同じ対象と文脈で再生成し、前の答えはカード内の履歴に残す（消さない）。

### 6.4 文脈の範囲（T0〜T4）

| 層 | 中身 | 目安のトークン数 | キャッシュ | 既定で入れる場面 |
|---|---|---|---|---|
| T0 対象 | 問いの文、指さした対象（図の画像、ブロックの本文、選択範囲を描画した画像） | 0.3〜3k | しない | 常に |
| T1 近傍 | 対象の前後のブロック（前後 3 つまで）、リージョンの最近の問答 5 件、近くの拾いと手書きの文字起こし、周回 | 1〜3k | しない | 常に |
| T2 章 | 今の章の本文（seq-idx 付き）、図の一覧（キャプションと internal_text） | 10〜30k | 1 時間 | 2 周目以降の問い、または対象が図のとき |
| T3 本 | 本のカード（書名、目次、拾った用語、各章の版の要約 1 行）＋ツールでほかの章を引く | 3〜7k（カード） | 1 時間 | 常に（カード）。ほかの章はツールで必要な分だけ |
| T4 本全体 | 本文の全量 | 本 1 冊で 15〜30 万 | 1 時間 | 明示したときだけ（⋯「本全体で」）。送る前に見込み額を出して確認する |

- 周回ごとの既定: 1 周目は T0＋T1＋T3 のカード（用語の確認が中心なので軽くする）。2 周目は T0〜T2＋T3 のカード。3 周目以降は T0〜T3（章をまたぐのでツールを積極的に使う）。
- キャッシュの効かせ方: 接頭辞の順序を「ツール定義 → システムプロンプト → 本のカード → 章パック」で固定し、区切りを本のカードの後と章パックの後に置く。同じ章で問い続ける限り、2 問目以降は章パックをキャッシュから読む。top-level の effort を途中で変えるとキャッシュが無効になるので、ask.deep で effort を変えるときはメッセージ単位の effort 指定を使う（Fable 5.2・Opus 5.5 が対応。キャッシュを保つ）。
- 文脈の組み立ては `ContextProvider`（継ぎ目の 1 つ）が担うので、コアは本の構造を知らない。

### 6.5 図へのポインティングと画像の送り方

- **対象の種類と送り方**:

| 対象 | 送るもの |
|---|---|
| kocr の図（図トレイから貼った図、照合で置き換えた図） | 図の画像（Files API に 1 回だけ上げ、`files.json` で file_id を再利用する）＋ fig_id・キャプション・internal_text |
| 印刷層のブロック | ブロックの本文（SMD）と出典の URI。画像は送らない |
| 選択範囲（手書きを含む） | その範囲を 2 倍で描画した PNG（長辺 1,568px 以内） |
| 貼った画像・スクリーンショット | 画像（長辺 1,568px 以内に縮める） |
| 録音中のタップと囲み | 対象の画像に番号付きの印（①②）を焼き込んで送る。正規化座標（u, v）も文脈 JSON に入れる【新規提案。根拠: 「この部分」を言葉で指せない図でも、番号で指せる】 |

- **画像のトークン**: Anthropic の算定式は「⌈幅/28⌉ × ⌈高さ/28⌉」。高解像度に対応したモデル（Fable 5.2・Opus 5.5 を含む）の上限は長辺 2,576px・4,784 トークンで、超える画像はサーバ側で縮められる。図は既定で長辺 1,092px（例: 1,092×728px で 39×26 = 1,014 トークン）に縮める。細部が要る ask.deep だけ長辺 2,576px で送る。
- **Files API**: 帯域を節約するための任意の最適化である（トークンは毎回課金される）。使えない場合は base64 で送る。ヘッダや版の指定は実装時に API 仕様で確かめる【要確認】。

### 6.6 音声（STT と読み上げ）

- **STT**: 端末内の SpeechAnalyzer（iOS 26 以降）。ロケールは ja_JP。本の重要語（拾った用語と章の見出し語。最大 100 語）を語彙のヒントとして渡す。ヒントを渡せるモジュールは DictationTranscriber で、SpeechTranscriber との精度と遅延の比較は S5 で行う【要確認 S5】。
  - 途中経過は録音中のカードに薄く出す。確定は無音 1.2 秒かマイクの再押下で行い、確定まで 500ms 以内（P29）。
  - 認識モデルが端末に無ければ、最初にマイクを使うときに取得する（Wi-Fi で数十 MB 程度と見込む【要確認】）。取得中は文字入力で問える。
- **問いの音声は既定で残さない**（書き起こしだけを `q.text` に残し、エンジン名と信頼度を `q.stt` に記録する）。設定で残すこともできる（`q.audio` にアセットとして保存。U-8）。問いの文はタップで直して聞き直せる。
- **答えの読み上げ**: カードの ▶ で端末内 TTS が読む（SMD の記号は読まず、ルビは読みを使い、式は「式」と読む）。聞いている最中に問うた場合は、答えの自動読み上げを設定で選べる（既定はオフ）。

### 6.7 ジョブ系の役割の入出力

API の構造化出力（`output_config.format` に `type: "json_schema"`）を使う。スキーマの制約（再帰スキーマ不可、`additionalProperties` は false のみ、数値や配列の制約の多くは使えない、複雑すぎるスキーマはコンパイルできない）に合わせて、**API に渡すスキーマ（wire）は平坦で小さくし、種類ごとの必須項目はアプリ側の検証で強制する**（§6.8）。木構造は、各要素が親を指す平坦な配列で受け取り、アプリが組み立てる（構造化出力の資料が再帰の代わりに勧めるやり方。要約であり引用ではない）。

| 役割 | 入力（user content） | 出力（wire） |
|---|---|---|
| typeset | 材料 JSON（章のブロック〔seq-idx・本文〕、図の一覧、拾い〔lap 付き〕、問答〔q と答えの要約、locked〕、会話の結論〔concl。§15.3.3〕、近くの手書きの文字起こし、前の版の print.json、ユーザーの微調整、ブロックの種類ごとの書き込み密度〔§5.1.4〕）＋ 型の要約一覧と見本画像（§7.6）＋ 指示（範囲、周回、ユーザーの声の指示）。システムには kumihan の SKILL.md と styles の要約 | `rs-print-wire/1`（下の例） |
| akapen | 対象リージョンの print.json、赤ペンを重ねて描画した画像、端末で分類した赤ペンの印の一覧、akapen の SKILL.md と marks.json、そのリージョンで使った型、ユーザーの声のメモ | `{"interpretations":[{mark_id, as, target, confidence, question}], "patch":[{op: set/replace/insert/delete/move, bid, after, blocks[]}], "proposals":[{target: pattern/skill/marks, id, change, reason, evidence[]}]}` |
| nominate | 選択範囲の画像、選択に含まれるブロックの DSL、オブジェクトの一覧、本の種類と周回 | `{"name","level":"block/section/region","description","elements":[E 番号],"skeleton":{wire のブロック列。内容は役割名のプレースホルダ},"when":{"book_types":[],"lap_kinds":[],"signals":[]},"good_points"}` |
| pattern_extract | 塾プリントのページ画像（全 14 ページ）、要素の定義（§7.2）、「型は実物から抽出すること」（A6 L3）の規則（ページに無い型は返さない） | `{"candidates":[{cid, name, doc, page, bbox, elements[], skeleton, observed_use}]}` |
| mindmap | 各章の版の見出しと要約、拾った用語、固定したノード | `{"nodes":[{nid, parent, label, link}]}` |
| commentary | リージョンの print.json、E2 の語りの見本（実物の文例）、長さ | `{"segments":[{bid, text}]}` |
| transcribe | ストロークのまとまりを描画した画像（まとまりごとに番号） | `{"items":[{gid, text, conf}]}` |
| conclude・flow_edit | §15.8 | §15.8 |

**rs-print-wire/1 の平坦化の規約**（§4.9 の 20 種類すべて。レイアウト・検証・プロンプトの共通の契約）

例（図の比較表と、解法が 1 つの例題）:

```json
{"format":"rs-print-wire/1",
 "sections":[{"sid":"s1","pattern_ref":"pt-20261229-a1b2","head_num":"1","head_num_style":"boxed","head_text":"（飽和）蒸気圧"},
             {"sid":"s2","pattern_ref":null,"head_num":"2","head_num_style":"boxed","head_text":"例題"}],
 "blocks":[
  {"bid":"b1","sid":"s1","parent":null,"slot":null,"k":"h","smd":"what","attrs":[{"key":"num","value":"⓪"},{"key":"num_style","value":"circled"}],"src":[],"lineage":[]},
  {"bid":"b2","sid":"s1","parent":null,"slot":null,"k":"p","smd":"…液体が蒸発できる圧力には[[box:限界]]がある。","attrs":[{"key":"quote","value":"true"}],"src":["kocr://b0042/b/41-3"],"lineage":["pick:4f2a…"]},
  {"bid":"b3","sid":"s1","parent":null,"slot":null,"k":"figtable","smd":"","attrs":[],"src":[],"lineage":[]},
  {"bid":"b4","sid":"s1","parent":"b3","slot":"cols.0","k":"part","smd":"小","attrs":[{"key":"fig","value":"kocr://b0042/fig/f0041-1"}],"src":[],"lineage":[]},
  {"bid":"b5","sid":"s1","parent":"b3","slot":"cols.1","k":"part","smd":"大","attrs":[{"key":"fig","value":"kocr://b0042/fig/f0041-2"}],"src":[],"lineage":[]},
  {"bid":"b6","sid":"s1","parent":"b3","slot":"rows.0","k":"part","smd":"蒸発できる物質量","attrs":[{"key":"cell","value":"$n_1$"},{"key":"cell","value":"$n_2$"},{"key":"rel","value":"<"}],"src":[],"lineage":[]},
  {"bid":"b7","sid":"s1","parent":null,"slot":null,"k":"keep","smd":"","attrs":[{"key":"ref","value":"obj:9d21…"}],"src":[],"lineage":[]},
  {"bid":"b8","sid":"s2","parent":null,"slot":null,"k":"example","smd":"【例題】…","attrs":[{"key":"key_mark","value":"27℃"}],"src":[],"lineage":[]},
  {"bid":"b9","sid":"s2","parent":"b8","slot":"solutions.0","k":"part","smd":"","attrs":[{"key":"label","value":"❶"}],"src":[],"lineage":[]},
  {"bid":"b10","sid":"s2","parent":"b9","slot":"blocks","k":"p","smd":"…","attrs":[],"src":[],"lineage":[]}],
 "unused":["pick:aa31…"]}
```

共通の規則:
1. **並び**: `blocks` の順番が読む順番である。親は子より前に置き、親子は同じ `sid`（節）にする。
2. **`k`**: §4.9 の 20 種類と、wire だけの `part`。`part` は複合ブロックの要素 1 つ（表の列や行、場合分けの 1 ケースなど）を表し、単独では使わない。
3. **`parent` と `slot`**: 最上位のブロックはどちらも null。子の `slot` は次の文法で書く。

```
slot    = indexed "." index / single / group
indexed = "cols" / "rows" / "items" / "frames" / "solutions"   ; 子は part。index は 0 から始め、飛ばさない
single  = "left" / "right" / "a" / "b"                         ; 子は part をちょうど 1 つ
group   = "blocks" / "after"                                   ; 子は title と part 以外の好きな種類。並びは blocks の順番
index   = 1*2DIGIT
```

4. **`smd`**: そのブロック（要素）の主な文。無ければ空の文字列。
5. **`attrs`**: キーは下の表にあるものだけ。値はすべて文字列で書き、型は次のとおりに読む。真偽は `true`・`false`、数は 10 進の数字（pt）、参照は `obj:…`・`kocr://…`・`bid`、SMD は §4.10 の記法、TeX は `$` を付けない式。**配列は、同じキーを順番どおりに繰り返す**。
6. **省略**: 必須でないキーは書かない。空の文字列を「無し」の意味で使わない（`cell` と `rel` の空欄だけは例外）。
7. **`quote`**: `true` を書けるのは表の「quote」欄が○のもの。`src` が 1 つ以上要る（§6.8）。
8. **深さ**: 親をたどって 4 段まで。

| k | `smd` の行き先 | `attrs`（* は必須） | 子の `slot`（子の種類） | quote |
|---|---|---|---|---|
| `title` | `text` | — | — | — |
| `h` | `text` | `num`、`num_style`（boxed / circled / paren / black） | — | — |
| `p` | `smd` | — | — | ○ |
| `lead` | `smd` | `sym`*（➡ ⇨ ☞ … ○ ※） | — | ○ |
| `formula` | （空） | `tex`*、`boxed`（省略時 false）、`label` | — | — |
| `fig` | `caption` | `ref`*、`size`*（S / M / L / full）、`side`（left / right / center。省略時 center）、`wrap`（省略時 false）、`label`（繰り返し → `labels[]`） | — | — |
| `figtable` | （空） | — | `cols.<i>`（part: `smd` → `head`、`fig`）、`rows.<j>`（part: `smd` → `head`、`cell`* を列の数だけ繰り返し → `cells[]`、`rel` を列の数 − 1 だけ繰り返し → `rel[]`。`rel` は全部省略できる） | 行に○ |
| `cases` | （空） | — | `items.<i>`（part: `smd` → `smd`、`label`*、`cond`* → `cond_smd`、`fig`、`result` → `result_smd`） | 要素に○ |
| `strip` | （空） | `arrow` → `arrow.text` | `frames.<i>`（part: `smd` → `caption_smd`、`label`、`fig`*）、`after`（ブロック） | — |
| `pair` | `bracket_smd` | — | `left`・`right`（part: `smd` → `caption`、`head`、`fig`*） | — |
| `linked` | `link.label_smd` | `link_kind`*（dashed / arrow）→ `link.kind` | `a`・`b`（part: `fig`*） | — |
| `callout` | `smd` | `label`、`leader_to`（`bid`） | — | ○ |
| `ref` | （空） | `label`* | `blocks`（ブロック） | — |
| `steps` | （空） | — | `items.<i>`（part: `smd` → `smd`、`label`*） | 要素に○ |
| `example` | `problem_smd` | `key_mark`（繰り返し → `key_marks[]`） | `solutions.<i>`（part: `label`*。中身は、この part を親にした `blocks`） | ○（問題文） |
| `list` | （空） | — | `items.<i>`（part: `smd` → `smd`） | 要素に○ |
| `space` | （空） | `h`* | — | — |
| `keep` | （空） | `ref`*（`obj:…`） | — | — |
| `figslot` | `hint` | `w`*、`h`* | — | — |
| `link` | `smd` | `to`* | — | — |

変換（`RKTypeset.unflatten`。決定論的で、LLM は使わない）:
1. `bid` の重複、`parent` の実在と順番、`slot` の文法、`index` の抜け、`attrs` のキー・必須・型を検査する。1 つでも外れたら変換せず、問題の一覧を §6.8 の再試行に渡す。
2. 節ごとに最上位のブロックを並べ、子を `slot` に従って親の項目に入れる。要素の `bid`・`src`・`lineage`・`quote` は、要素に付けて残す。
3. `pattern_ref` を `pattern {id, rev}` にする。`rev` は LLM に書かせず、送った一覧の版を入れる。`head_*` は `head {num, num_style, text}` にする。

- **逆の変換**（`flatten`）も同じ表で行う。前の版の print.json は、LLM に見せるときに平坦な形へ直す。入力と出力が同じ形になる。`unflatten(flatten(x)) = x` を、20 種類すべてを含む見本で確かめる（レーン B・C・D の共通のテスト材料）。
- API に渡すスキーマでは、`k` と `attrs[].key` を列挙にする。組み合わせの検査（どの `k` にどのキーか）はアプリが行う。
- akapen の `patch[].blocks` と nominate の `skeleton` も、同じブロックの形を使う。複合ブロックは親と子を続けて入れる。
- `pattern_ref` には、送った型の一覧にある ID か null しか書けない（検証で強制。§7.6）。
- 出力の形式（スキーマ）を変えると、その会話のプロンプトキャッシュが無効になる。スキーマはプロンプトの版と一緒に版管理し、同じ版の間は変えない。

### 6.8 検証と再試行

1. **API 側**: 型・必須項目・列挙値は構造化出力が守る。停止理由（`stop_reason`）を確かめる。上限で切れた場合や拒否は失敗として扱う。
2. **アプリ側**（`RKTypeset.validate`。Linux でもテストできる）:
   - 種類ごとの必須属性と、親子の形（§6.7 の表）。
   - 参照の実在（`obj:`、`kocr://`、`pick:`、`pattern_ref`）。
   - `bid` の一意性と系譜（lineage）の整合。
   - 保全の確認: 固定された問答（`locked`）と、手書きが付いた問答が、`keep` で残されているか織り込まれているか。会話の結論（`concl`）も同じ規則で確かめる。
   - 原文の一致: `quote` が真のブロック（要素）は、本文と一字一句一致すること。次の手順で比べる。
     1. 本文の側: `src` の順に blocks.jsonl の `text` を取り、`cont` があれば続きの部分を間に何も入れずにつなぐ。`src` が複数なら、その順につなぐ。
     2. 清書の側: 主な文から装飾を外す。`[[box:語]]`・`**語**`・`__語__` は中の語だけにし、出典の印 `[^kocr://…]` は消し、エスケープ（`\[[`、`\{{`）は元の記号に戻す。語り `{{v:…}}` が入っていたら不合格にする（引用に LLM の文を混ぜない）。
     3. 両方から改行を除き、続いた半角の空白を 1 つにし、前後の空白を落とす。ルビ（`｜漢字《かんじ》`）、`$…$`、`〔判読不能〕` は両方ともそのまま比べる。文字の正規化（NFKC など）はしない。
     4. 清書の側が、本文の側の続いた一部分になっていれば合格。途中を省きたいときは、ブロックを分ける。
   - 文字数や個数の上限（API が強制しない分）。
3. **失敗したとき**: 問題の一覧を新しい user ターンとして付けて 1 回だけ再試行する（接頭辞は同じなのでキャッシュが効く）。2 回目も失敗したら Job.Error とし、前の版のままにして問題を表示する。検証を通らない出力は決して採用しない。

### 6.9 オフライン・失敗・中断

| 状況 | 振る舞い |
|---|---|
| オフラインで問うた | STT は端末内で動くので、問いのカードはできる。状態を `queued` にし、オンラインに戻って前面にいるとき自動で送る（予算の確認が要るものは確認してから） |
| オフラインで、結論の取り出しや型の整えが要る | 頼まれた操作（`conclude.run`、`pattern.tidy`）が、LLM の要らない範囲で先に済ませる（仮置き、既定の名前）。残りは RSLLM の待ち行列に入り、オンラインに戻って前面にいるときに 1 件ずつ送る（§15.9） |
| 429・529（混雑） | 指数バックオフで 3 回まで再試行 → 予備のモデル（許可されていれば）→ `error` と「再試行」ボタン |
| ストリームが 60 秒止まった | 打ち切って再試行する（API は長い間、ping を最大 30 秒間隔で送る） |
| 出力の上限で切れた | カードに「続きを書く」（同じ会話で続きを求める） |
| 問いの途中でアプリが裏に回った | `beginBackgroundTask` で 30 秒ほど受信を続ける。それでも終わらなければ受け取った分を保存して `queued` にし、前面に戻ったら作り直す |
| 清書などのジョブの途中でアプリが裏に回った | ユーザーが起こしたジョブは BGContinuedProcessingTask（iPadOS 26 以降。システムが進捗を表示する）で続ける。システムに打ち切られたら、リージョン単位で途中から再開する（終わったリージョンはやり直さない） |
| 予算を超える | 実行前に見込み額を出して確認する（`on_exceed: confirm`）。確認されるまで送らない |

### 6.10 費用（単価・見積もり・予算ガード）

**単価**（Anthropic の料金表、2026-12-28 取得。USD / 100 万トークン）

| モデル | 入力 | キャッシュ書き込み 5 分 | キャッシュ書き込み 1 時間 | キャッシュ読み | 出力 |
|---|---|---|---|---|---|
| Claude Fable 5.2 | 8 | 10 | 16 | 0.20 | 40 |
| Claude Opus 5.5 | 4 | 5 | 8 | 0.20 | 20 |
| Claude Sonnet 5.5 | 2 | 2.50 | 4 | 0.10 | 10 |
| Claude Haiku 5.5（プロンプト 10 万トークン以下） | 0.10 | 0.125 | 0.20 | 0.01 | 0.50 |

Batch は 50% 引き。思考トークンは出力として課金される（v3 §2 で費用の見積もりを訂正した教訓と同じ。思考を入れずに見積もらない）。

**役割ごとの見込み**（トークン数は設計上の仮定。思考の量は S7 で実測して置き換える）

| 役割 | 入力（キャッシュなし） | キャッシュ読み | 出力（本文＋思考） | Fable 5.2 | Opus 5.5 | Sonnet 5.5 |
|---|---|---|---|---|---|---|
| ask・軽い（1 周目、T0＋T1＋カード） | 5,000 | 7,000 | 1,000（400＋600） | $0.081 | $0.041 | $0.021 |
| ask・標準（T0〜T2） | 5,300 | 37,000 | 1,600（600＋1,000） | $0.114 | $0.061 | $0.030 |
| ask・重い（画像 2 枚＋ツール 1 往復） | 10,000 | 80,000 | 3,500（1,000＋2,500） | $0.236 | $0.126 | $0.063 |
| キャッシュ書き込み（1 時間）: 章パック 37k | — | — | — | $0.592 | $0.296 | $0.148 |
| キャッシュ書き込み（1 時間）: 本のカード 7k | — | — | — | $0.112 | $0.056 | $0.028 |
| typeset（1 章） | 45,000 | — | 16,000（8,000＋8,000） | $1.00 | $0.50 | $0.25 |
| akapen（1 回） | 20,000 | — | 5,000（2,000＋3,000） | $0.36 | $0.18 | $0.09 |
| nominate（1 回） | 2,500 | — | 1,200（400＋800） | $0.068 | $0.034 | $0.017 |
| mindmap（1 回） | 20,000 | — | 4,000 | $0.32 | $0.16 | $0.08 |
| commentary（1 章） | 8,000 | — | 4,000 | $0.224 | $0.112 | $0.056 |
| transcribe（1 まとまり） | 2,500 | — | 500 | $0.040 | $0.020 | $0.010 |
| conclude（1 回。§15.8） | 4,000 | — | 1,000（400＋600） | $0.072 | $0.036 | $0.018 |
| flow_edit（1 回。§15.8） | 6,000 | — | 1,500（500＋1,000） | $0.108 | $0.054 | $0.027 |
| pattern_extract（初回 1 回だけ。14 ページ） | 78,000 | — | 40,000 | $2.22 | $1.11 | $0.56 |

**1 冊あたりの見込み**（12 章・3 周の想定）

| 項目 | 回数 | Fable 5.2 | Opus 5.5 | Sonnet 5.5 |
|---|---|---|---|---|
| ask・軽い | 20 | $1.63 | $0.83 | $0.41 |
| ask・標準 | 30 | $3.41 | $1.82 | $0.91 |
| ask・重い | 10 | $2.36 | $1.26 | $0.63 |
| キャッシュ書き込み（カード 4 回・章パック 15 回） | 19 | $9.33 | $4.66 | $2.33 |
| typeset（初版 12＋改版 12） | 24 | $24.00 | $12.00 | $6.00 |
| akapen | 6 | $2.16 | $1.08 | $0.54 |
| mindmap | 3 | $0.96 | $0.48 | $0.24 |
| commentary | 12 | $2.69 | $1.34 | $0.67 |
| transcribe | 20 | $0.80 | $0.40 | $0.20 |
| nominate | 5 | $0.34 | $0.17 | $0.09 |
| conclude（2 往復以上の会話の結論） | 15 | $1.08 | $0.54 | $0.27 |
| flow_edit（声でステップを足す） | 2 | $0.22 | $0.11 | $0.05 |
| **合計** | | **約 $49**（48.98） | **約 $25**（24.69） | **約 $12**（12.34） |

- **感度**: いちばん大きい費目は清書の思考トークンである。清書 1 回の思考が 2,000〜20,000 トークンの幅で動くと、Fable で 1 冊 約 $43〜60 になる。「初版を作る（全章）」を Batch（半額）で回すと、約 $6 下がる。
- **ワークフロー層の分**: 運び方そのものは費用を生まない（判定は端末内）。費用が増えるのは conclude と flow_edit の分（1 冊 約 $1.3）だけである。初版を自動にする運び方（WS4）を選んでも、清書の回数は変わらない（Batch なら下がる）。
- **Max の API クレジット（月 $100）との関係**: Fable で月に約 2 冊分。Ultra（月 $200）なら約 4 冊分。
- **予算ガード**（`budget.json`）: 送る前に見込み額を出し（入力は `countTokens`、出力は役割ごとの実績の平均。実績が無ければ上の表）、上限と比べる。超えるなら見込み額と理由を出して確認する（`on_exceed: confirm`）。実際の費用は応答の `usage` から計算して交換ログに書き、本棚に本ごとの累計を出す。

| 上限 | 対象 | 提案値（U-6） | 根拠 |
|---|---|---|---|
| `per_ask` | 問い・結論の取り出し・`flow_edit` の 1 回 | $0.50 | 重い問いで 約 $0.24 |
| `per_region_job` | 1 リージョン（または節）の清書・赤ペン・音声解説と、そのほかのジョブ（マインドマップ、在庫の抽出など）の 1 回 | $3.00 | 清書 1 章で 約 $1.00、思考が多いときで 約 $1.48。在庫の抽出で 約 $2.22 |
| `per_sheet_job` | 全章・シート全体をまとめた清書の合計 | $15.00 | 12 章で、通常 $12.00、Batch $6.00 |
| `per_day` | 1 日の合計 | $20 | 一括の清書 1 回（$15）＋ その日の問いなど（$5） |
| `per_book` / `per_month` | 本ごと・月ごとの合計 | $60 / $150 | 1 冊 約 $49 |

- **一括の清書の判定**: リージョンごとのジョブの並びとして扱う。1 つずつを `per_region_job` と、合計を `per_sheet_job` と比べる。12 章の本なら、通常の API でも Batch でも上限に収まる。確認が出るのは、通常の API で 16 章以上、Batch で 31 章以上の本か、思考が多く見込みが $15 を超えるときである。
- **確認は 1 回だけ**: 見込み額を示したチップや画面を押して始めた場合、それが `per_region_job` と `per_sheet_job` の確認を兼ねる（上限を超えるときは、チップにその旨も書く）。あらためて聞くのは、`per_day`・`per_book`・`per_month` を超えるときだけ。手数（§15.3.5）は変わらない。自動で始まる操作は、どの上限を超えても確認に変わる。
- **取り置き**: 送った時点で見込み額を残りから引き、実費が分かったら置き換える。Batch は送った日に数える。
- **途中の見直し**: 通常の API の一括では、リージョンが 1 つ終わるごとに実費で残りを見積もり直す。上限を超えそうなら、そこで止めて確認する（終わった分は残る）。Batch は、送る前の見込みだけで判定する。

### 6.11 遅延（予算と測り方）

| 区間 | 目標（mini、Wi-Fi） | 測り方 |
|---|---|---|
| マイクのタップ → 録音開始 | 100ms 以内（P12a） | os_signpost（`ask.mic`） |
| 話し終わり → 書き起こしの確定 | 500ms 以内（P29） | signpost（`stt.final`）。無音判定の 1.2 秒は含めない |
| 確定 → カードの表示 | 100ms 以内（P12b は合計 600ms 以内） | signpost |
| 文脈の組み立て（画像の縮小を含む） | 150ms 以内 | signpost（`ask.ctx`） |
| 送信 → 最初のトークン | p50 2.5 秒以内、p95 5 秒以内（P12c） | 交換ログの `latency_ms.ttft` を集計 |
| 600 字の答えの完了 | p50 12 秒以内（P12d） | 交換ログの `latency_ms.total` |
| 清書 1 章（送信 → プレビュー） | 目標は置かず、実測して進捗を表示する（思考の量に左右されるため） | 交換ログ ＋ signpost（`typeset.layout` は 300ms 以内 = P22） |

最初のトークンまでの時間は、effort（思考の量）とネットワークに左右される。S7 で effort ごとの p50 と p95 を実測し、P12c を満たさない場合は数値を示して U-5 で判断を仰ぐ（勝手に effort を下げない）。

### 6.12 送るデータの範囲と保管

- **送るもの**: 本の抜粋（章パックまで。本全体は明示したときだけ）、図の画像、問いの文、選択範囲の画像（手書きを含みうる）、赤ペンを重ねた描画、文字起こし用の手書き画像。
- **送らないもの**: 音声（STT は端末内）、API キー以外の認証情報、シート全体（清書の対象範囲の材料だけを送る）。
- **保管**: 答えは qa オブジェクトとしてシートに残る。交換ログには要求の要約、使った URI、使用量、費用、遅延だけを書き、答えの本文は重ねて持たない。API キーは Keychain だけに置く。
- **提供者側の扱い**: API の入出力が学習に使われないか、どれだけ保持されるかは、提供者の現行の規約で確かめる【要確認】。v3 の未決 6「外部送信の許容範囲」と同じ論点なので、U-19 でまとめて決める。

---

## 7. 組版の蓄積 — フォーマットの聖書（型コレクション）と赤ペンスキル

### 7.0 何をどこに、どの形式で持ち、どう更新するか（BRIEF の成果物定義への答え）

| 構成要素 | 中身 | 置き場所 | 形式 | 更新の流れ |
|---|---|---|---|---|
| 型コレクション（＝フォーマットの聖書の本体。A5・A7） | 型（初期在庫と、ユーザーが昇格させた型） | `_system/bible/patterns/<pattern_id>/` | `pattern.json`（rs-pattern/1）、`skeleton.json`、`example.png`、`revisions/<rev>.json` | 追加: 初期在庫の登録（§7.3）、「型にする」（§7.5）。改訂: 赤ペンの提案の承認、手での編集。引退: 手で行う |
| 初期在庫の出所の実物 | 塾プリント 2 点 | `_system/bible/origins/` | PDF（原本の写し） | 変えない |
| 適用の記録 | どの版でどの型を使い、採用されたか | `_system/bible/applications/<device_id>.jsonl` | JSON Lines | 清書のたびに追記 |
| 組版スキル | 組版の一般規則、要素の語彙、型の使い方、学んだ規則 | `_system/skills/kumihan/SKILL.md` | Markdown | 赤ペンの提案の承認、手での編集 |
| 組版スタイル | 寸法・書体・色 | `_system/bible/styles.json` | JSON（rs-styles/1） | 実物との見比べで較正（§7.10）、手での編集 |
| 赤ペンスキル | 赤ペンの印の読み方と、直しの規則 | `_system/skills/akapen/SKILL.md`、`marks.json` | Markdown、JSON | 赤ペンの提案の承認 |
| 赤ペンのケース | 1 回の赤ペンの記録（印・解釈・差分・前後の版） | `_system/bible/cases/<case_id>/` | `case.json`、`before.png`、`after.png` | 反映のたびに追加 |
| 改訂の提案 | 型・スキル・印の辞書への改訂案 | `_system/bible/proposals/<proposal_id>.json` | JSON | 赤ペンのジョブが出し、ユーザーが承認か却下 |
| 人が読む一覧 | 型の一覧と変更履歴 | `_system/bible/INDEX.md`、`CHANGELOG.md` | Markdown（生成物） | 変更のたびに作り直す |

どれも Windows からテキストエディタで読め、`notectl patterns …` でも扱える（§4.19）。

### 7.1 位置づけと原則

- 「フォーマットの聖書」は 1 つの固定形式ではなく、型の集まり（A5 L4）。その集まりは「型コレクション」として具体化する（A7 L12）。
- 型が生まれる経路は 2 つだけ。
  1. **初期在庫**: 塾プリント 2 点（実物）から抽出した候補を、ユーザーが登録したもの（A6・A7 L11）。
  2. **昇格**: ユーザーが自分のシートの部分を「型にする」で指名したもの（A7 L3）。
- LLM が型を設計して配る経路は持たない（A7 L12、A6 L3）。清書のとき LLM が使えるのは、一覧にある型と、実物から取った要素の語彙（§4.9 のブロック種類と §4.10 の行内記法）だけである。どの型にも合わない場合は「型なし」（`pattern_ref: null`）で組み、その結果がよければユーザーが指名して型にする。
- 初期在庫と昇格した型は、同じデータ構造（rs-pattern/1）と同じ出所の持ち方を使う。違うのは `origin.kind`（`handout` か `sheet`）だけである。

### 7.2 実物の文法（要素 E1〜E12。型の部品の語彙）

A6 が挙げた 6 項目（what／なぜ、論証の大きさの図、図の中の比較表、重要語の囲み、先生の語り、手書きが乗る余白）に、実物を読んで見つけた要素を加えた。どれも出所（PDF とページと文言）を持つ。

| 要素 | 内容 | 出所（実物の箇所と文言） | 語彙への写像 |
|---|---|---|---|
| E1 問いの形式（what／なぜ） | 節を問いで始める。what（それは何か）、なぜ（なぜそう考えるか）、背景、問題点、利点 | H1 p.1「⓪ what」「① なぜ、蒸発できる限界値を物質量（モル）ではなく、圧力で考えるのか？」。H2 p.1「⓪ （再確認）水に溶解するということ」。H2 p.2「③ Henry's lawの問題点」。H2 p.5「⓪ 背景」「② …の利点」。handout-notes L11。A6 L12 | `h`（`num` ＋問いの文） |
| E2 先生の語りの織り込み | 話し言葉の一言を印刷の中に括弧や感嘆で入れる | H2 p.1「…物理的と言えますわねぇ…」。H1 p.4「（気体は有りませんから…）」。H1 p.6「（このAは、液体に成り難いものしか試験に出ない！）」。H1 p.7「（覚えられたら覚えておきましょう）」。H2 p.5「⇨ しかし、受験生である諸君は…」。H2 p.6「十中八九、入試問題では…kは与えてこない！」「…でしたね。」「どうせ割り切れないので計算途中ではこのままに！」。H1 p.3「"余裕の"」。handout-notes L30。A6 L16 | SMD の `{{v:…}}` |
| E3 重要語の囲み | 本文中の語をその場で四角く囲む | H1 p.1「限界」、H1 p.2「無関係」。handout-notes L11（限界、飽和蒸気圧、圧力、体積）。A6 L15 | `[[box:…]]` |
| E4 論証の大きさの図（回り込み） | 論証に必要な大きさの図を本文の横に置き、本文を回り込ませる | H1 p.1 右の 2 コマ図。H1 p.3 各ケースの右の容器図。H2 p.1 右カラムの模式図 3 つ（handout-notes L22）。A6 L13 | `fig`（`side`・`wrap`・`size`） |
| E5 図の中の比較表 | 図の列と表の行を一体にして比べる | H1 p.1 小・中・大の容器図と 3 行の表（容器の大きさ／蒸発できる物質量 n_1 < n_2 < n_3／（温度一定で）蒸発できる圧力 p_v = p_v = p_v）。A6 L14 | `figtable` |
| E6 行頭記号による論理の段 | ➡ 帰結、⇨ 推論・言い換え、☞ 指示、… 補足、○ 手順、※ 注 | H1 p.1「➡ この限界圧力を飽和蒸気圧と言う。」「⇨ …その圧力が（飽和）蒸気圧。」。H1 p.2「⇨ 上記の説明には、容器の体積(V)は関与していない。」。H1 p.4「※ (3)-❶の場合…」。H1 p.6〜7 の ☞。H2 p.1「➡ NH3・HClが該当する。」。handout-notes には記述が無い（§0.6） | `lead`（`sym`） |
| E7 4 段の番号体系 | 枠数字 1 → 丸数字 ⓪①② → 括弧数字 (1)(2) → 黒丸数字 ❶❷ | H1 p.1「1 （飽和）蒸気圧」「⓪ what」。H1 p.2「2 （飽和）蒸気圧と状態判定」。H1 p.3 (1)(2)(3) と「❶ 容器に液体が蒸発できる空間があるとき」。H2 p.1「0 化学溶解と物理溶解」。H2 p.3「(2) …」「❶ 標準状態…」 | `h.num_style`（boxed / circled / paren / black） |
| E8 枠の式・枠の注記と引出線 | 式や結論、注記を枠で囲み、引出線で図の部分を指す | 式の枠: H1 p.1、H1 p.4、H2 p.5「n_A = kp_AV水」。注記と引出線: H1 p.8「温度一定の変化は、…一定値の飽和蒸気圧p_vkPa」。数値の枠: H2 p.6 | `formula.boxed`、`callout.leader_to`、`example.key_marks` |
| E9 図の連続と対照 | 大矢印での取り出し、状態の連続図、仮想的な分割、2 図の対照と括弧の結論、破線でのグラフの連結、同心円の包含図 | H1 p.2「左図の点線の部分を取り出したのが蒸気圧曲線」。H1 p.6「体積一定で温度が低下」、p.7「温度一定で体積が低下」。H1 p.4〜5「V・T一定で、A、Bを仮想的に分ける」。H2 p.2「気体分圧が2倍になると、溶解量も2倍！」、H2 p.3「…その体積は分圧に比例する！」、H2 p.4「…その体積は一定に」。H1 p.8 の破線。H1 p.4 の「分圧」「蒸気圧」の同心円 | `linked`、`strip`、`pair`、`fig`（同心円は本の図か、手で描く `figslot`） |
| E10 印字の強調 | 太字と下線で指示や要点を示す | H2 p.3「…溶解した気体を水の外に取り出してみた図を描くようにしよう。」（下線）。H1 p.6〜7、H2 p.1 の太字 | `**…**`、`__…__` |
| E11 手書きが乗る余白 | 印刷の無い余白を残し、そこに手書きが乗る | H1 p.8 下半分（手書きのグラフ）。H1 p.1 右余白の縦書きメモ。handout-notes L15・L31。A6 L17 | `space`、styles の余白 |
| E12 ユーザーの手書きの癖（観察） | 赤の下線、図の枠を赤でなぞる、波線と注記、丸で囲む、式変形のメモ、左上の枠付きの数字 | 赤の下線: H1 p.3 ツボの行、H2 p.1「NH3・HClが該当する。」の行。図の枠をなぞる: H1 p.4。波線と「温度一定ならこれ！」: H1 p.1。丸囲み: H2 p.4 の p_A。式変形のメモ: H2 p.3。左上の枠付き数字: H1 p.1「4」、H2 p.1「5」（意味は確かめていない）。handout-notes L15 | ペンのプリセット（赤・青）、赤ペンの印の辞書の初期値（§7.8）、余白の予約（§5.1.4） |

### 7.3 初期在庫（塾プリント 2 点から抽出した候補 C01〜C20）

- 下の候補は、設計者が実物を読んで挙げたものである。**ユーザーが登録するまでは型ではない**（`status: candidate`）。
- 登録は 1 件ずつでも「まとめて登録」でもよい。却下した候補も `rejected` として残す（後から辿れるように）。
- 骨格（skeleton）と出所の矩形（bbox）は、M6 で `pattern_extract` が実物のページ画像から作る。LLM が一覧に無い候補を挙げた場合は「追加候補」として、ページと矩形を付けて別に示す（登録するかはユーザーが決める）。

| 候補 | 名前（実物の言い回しに寄せた仮の名前） | 出所 | 構成（骨格の要約） | 要素 | 実物での使われ方（適用条件の手がかりの種） |
|---|---|---|---|---|---|
| C01 | 枠見出しと番号の骨組み | H1 p.1 上部、H2 p.1 上部 | `title` → `h`(枠数字) → `h`(丸数字 ⓪) → … | E7, E1 | 1 つの単元の全体を組むとき |
| C02 | what で定義する | H1 p.1 上半分 | `h`(⓪ what) → `p`(定義。重要語を囲む) → `lead`(➡ 命名) → `p`(（観察）身近な観察) → `formula`(枠) → `lead`(⇨ 結論)。右に 2 コマの `fig` | E1, E3, E6, E8, E4 | 新しい概念を定義するとき |
| C03 | なぜ＋図の比較表 | H1 p.1 下半分 | `h`(① なぜ…か？) → `figtable`(図の列 3 つと行 3 つ) → `lead`(結論) | E1, E5, E4 | 「なぜ A ではなく B で考えるのか」を比べて示すとき |
| C04 | 参考の証明 | H1 p.1 下部〜p.2 上部 | `ref`(参考:…を用いた証明){`p`、`formula`、`lead`(⇨ 含意)} | E6, E8 | 本筋から外れる証明を添えるとき |
| C05 | 全体図から取り出して拡大 | H1 p.2 | `linked`(a: 全体の図、b: 取り出した図、大矢印「…を取り出したのが…」) ＋ `callout`(注記) | E9, E4 | 全体の一部を詳しく見るとき |
| C06 | 場合分け＋各ケースの右図 | H1 p.3、p.5 | `callout`(着眼点) → `cases`((1)(2)(3)。各ケースに条件・説明・右の図・結果) | E7, E4, E2 | 条件によって結論が分かれるとき |
| C07 | ツボ | H1 p.3「（ツボ!）液体が蒸発できる空間があるかないかに注目、場合分けする。」 | `callout`(ツボ) | E2, E8 | 判断の着眼点を一言で示すとき |
| C08 | 仮想的に分ける 3 コマ | H1 p.4〜5 | `lead`(…を仮想的に分ける) → `strip`(全体／A だけ／B だけ) → `lead`(➡ 計算の仕方) | E9, E6 | 混ざったものを成分に分けて考えるとき |
| C09 | 状態遷移の連続図 | H1 p.6〜7 | `h` → `strip`(❶❷❸ の各コマと状態の説明、大矢印「体積一定で温度が低下」) → `lead`(☞ まとめ) | E9, E7, E6 | 状態が順に変わる過程を示すとき |
| C10 | 2 つのグラフを破線でつなぐ | H1 p.8 | `linked`(a: 状態図、b: p−V グラフ、破線) ＋ `callout`(枠の注記、引出線で a を指す) ＋ `space` | E9, E8, E11 | 2 つの表し方の対応を示すとき |
| C11 | 同心円の包含図 | H1 p.4「必ず分圧の応用問題と判断せよ！」と同心円の図 | `lead`(判断の指示) ＋ `fig` または `figslot`(包含関係) | E9, E2 | 概念の包含関係を示すとき |
| C12 | 2 つに分けて対比し、右カラムに模式図 | H2 p.1 | `h`(0 …と…) → `h`(⓪ 再確認) → `p`(語りを含む) → `h`(① …) → `lead`(➡ 該当例) → `h`(② …) ＋ 右カラムに `fig` ×3 | E1, E2, E4, E7 | 似た概念を 2 つに分けて比べるとき |
| C13 | 法則の導入（人名と年 → 一言の言い換え → 図 → 式） | H2 p.1〜2 | `h`(1 法則名) → `p`(「…年に…が見出した法則。」) → `p`(「…2倍押すと2倍溶けるということ。」) → `fig` → `formula` | E8, E4, E1 | 法則や公式を導入するとき |
| C14 | 式変形の連鎖 | H2 p.2 の (I)〜(V) | `formula` を番号付きで並べ、各段に `lead` | E8, E6 | 式を段階的に導くとき |
| C15 | 日常の例＋グラフ | H2 p.2「（例） 金魚の水槽を日のあたるところに置くと…」と溶解度と水温のグラフ | `p`(（例）…) ＋ `fig`(右、グラフ) | E4, E2 | 抽象的な関係を身近な例で示すとき |
| C16 | 2 図の対照と括弧の結論 | H2 p.2、p.3、p.4 | `pair`(左右の図、下に括弧で結論) | E9 | 条件を 1 つだけ変えた比較を示すとき |
| C17 | 問題点 → 由来 → 新しい公式 | H2 p.2「③ Henry's lawの問題点」→ p.3「Henryは…モル（物質量）と言う概念を知らなかった。」→ p.5「2 Tokoro's equation」「⓪ 背景」 | `h`(問題点) → `lead`(➡) → `h`(由来) → `p`(語り) → `h`(新しい公式) → `h`(⓪ 背景) → `lead`(⇨) → `formula`(枠) | E1, E2, E6, E7, E8 | 既存の説明の限界から新しい扱い方へ進むとき |
| C18 | 利点の列挙と注意 | H2 p.5「② …の利点」と「（V水のかけ忘れがHenryの法則に関する問題では多い！）」 | `h`(② …の利点) → `list` → `p`(語りの注意) | E1, E2 | 方法の利点と落とし穴をまとめるとき |
| C19 | 解き方の手順 | H2 p.5〜6「③ Henry's law に関する問題の解き方」「(1) 問題文を図示する」「(2) Henry定数を自ら求めること」 | `h`(③ …の解き方) → `steps`((1)(2)。各手順に `lead` と語り) | E7, E2, E6 | 問題の解き方を手順にするとき |
| C20 | 例題を 2 通りに解く | H2 p.6 の【例題】と「❶ "Tokoro"の公式で解く方法」「❷ …標準状態で取り出した体積で解く方法」 | `example`(問題、枠の数値、解法 ❶❷、語りの注意) | E7, E8, E2 | 例題と複数の解き方を示すとき |

**登録の手順**（初回、または型タブの「塾プリントから在庫を作る」）
1. 型タブ →「塾プリントから在庫を作る」→ 見込み額（Fable で約 $2.2）を出して実行（`pattern_extract`）。
2. 候補カードが並ぶ。カードには実物ページの切り抜き（出所の矩形）、骨格のプレビュー、要素、実物での使われ方が出る。
3. 各カードで「登録」「保留」「却下」を選ぶ。一括の「まとめて登録」もある。
4. 登録すると `status: active`、`origin.kind: handout` の型になる。出所は PDF の写し（`origins/`）・ページ・矩形・候補番号。

- この段は実装対象である（U-33 の決定）。画面は iOS 側なので、Mac レーンが作る。
- アプリに組み込んだ在庫は、初めての Vault に `candidate` で置く（`RKBible` の `installDefaults`）。登録の日時と端末（`registered_at`・`registered_by`）は、登録したときに付ける。

### 7.4 型のデータモデル

**pattern.json（rs-pattern/1）** — 初期在庫の例:

```json
{"format":"rs-pattern/1","id":"pt-20261229-a1b2","name":"場合分け＋各ケースの右図","level":"section","rev":3,"status":"active",
 "origin":{"kind":"handout","doc":"handout1-juku.pdf","doc_sha256":"…","page":3,"bbox":[40,210,610,700],
           "uri":"rs://origin/handout1-juku.pdf#page=3&bbox=40,210,610,700","candidate_id":"C06",
           "registered_at":"2026-12-29T10:02:11+09:00","registered_by":"ipad-3fa1c2d0"},
 "description":"条件で結論が分かれる内容を、着眼点 → ケースごとに条件・説明・右の図・結果、の順で並べる",
 "elements":["E7","E4","E2"],
 "skeleton":"skeleton.json","example":"example.png",
 "when":{"book_types":[],"lap_kinds":["deepen","reharvest"],"signals":["条件によって結論が分かれる記述がある"],
         "note":"出所は高校化学の受験向け解説プリント（蒸気圧）"},
 "stats":{"offered":12,"used":7,"adopted":6,"akapen_marks":4,"last_used_at":"2027-01-03T21:10:00+09:00"},
 "parents":[],"superseded_by":null,
 "changelog":[{"rev":1,"at":"2026-12-29T10:02:11+09:00","by":"user","reason":"初期在庫として登録"},
              {"rev":2,"at":"2027-01-02T11:02:00+09:00","by":"akapen","reason":"右の図を M から L に","proposal":"pp-20270102-0007","cases":["cs-20270102-0003"]},
              {"rev":3,"at":"2027-01-03T09:40:00+09:00","by":"user","reason":"適用条件に reharvest を追加"}]}
```

昇格した型の `origin`（ほかの項目は同じ）:

```json
"origin":{"kind":"sheet","book_id":"b0042","book_title":"…","sheet_id":"6b0e…","lap":2,"lap_kind":"deepen",
          "rid":"r-ch03","eid":"e-20270102-101530-ch03-q7m2","bids":["b4","b5","b6"],"sids":["0b6c…"],"oids":["9d21…"],
          "bbox":[28,640,539,420],"uri":"rs://sheet/6b0e…/r/r-ch03/b/b4?e=e-20270102-101530-ch03-q7m2",
          "nominated_at":"2027-01-02T11:40:03+09:00","nominated_by":"ipad-3fa1c2d0"}
```

| 項目 | 意味 |
|---|---|
| `level` | `block`（1 つのブロック、例: 2 図の対照）、`section`（ブロックの並び、例: what で定義する）、`region`（章リージョン全体の組み方） |
| `status` | `candidate`（登録前の初期在庫）、`active`、`paused`（一覧には出るが清書には渡さない）、`retired`（引退。`superseded_by` で後継を指せる）、`rejected`（登録しなかった候補）、`withdrawn`（指名を undo した） |
| `when` | 適用条件。`book_types`（本の種類。空なら制限なし）、`lap_kinds`（pass / deepen / reharvest。空なら制限なし）、`signals`（内容の手がかり。LLM が材料と照らす）、`note` |
| `stats` | 清書に渡した回数、使われた回数、採用された回数、その型の部分に入った赤ペンの数、最後に使った日時 |
| `parents` | 昇格した型が、別の型を当てた部分から生まれた場合の親（系譜） |
| `changelog` | 版ごとの理由（誰が・なぜ・どの提案やケースから） |

- **本の種類**: シートごとに `sheet.set {"path":"book_type","value":[…]}` で付けるタグ（自由な文字列）。取り込みのときに LLM が書名と目次から案を出し、ユーザーが 1 タップで確定するか直す。語彙は使ったタグの一覧から選べる。
- **適用条件の初期値**: 初期在庫の `lap_kinds` は、各候補が実物で担う役割と A5 L9 の周回の目的を対応させた【新規提案】（例: 定義の型 C02 は全周回、場合分け・例題・手順の C06・C19・C20 は詰め以降、全体を俯瞰する C01・C17 は再収穫）。登録画面で直せ、適用の記録が溜まると見直しの提案が出る（§7.9）。
- **skeleton.json（rs-skeleton/1）**: rs-print/1 のブロック列で、内容を役割名のプレースホルダ（例: `〈着眼点〉`）に置き換えたもの。例: `{"format":"rs-skeleton/1","blocks":[{"k":"callout","label":"ツボ","smd":"〈着眼点〉"},{"k":"cases","items":[{"label":"(1)","cond_smd":"〈条件〉","smd":"〈説明〉","fig":"〈状態を示す図〉","result_smd":"〈結果〉"}],"repeat":"items"}]}`。
- **example.png**: 出所の切り抜き（初期在庫は実物ページ、昇格した型はシートの部分を手書き込みで）。
- **revisions/<rev>.json**: 各版の pattern.json と skeleton の完全な写し（不変）。`pattern.json` は常に最新の版である。版（edition）は `{id, rev}` で参照するので、古い版も当時の型で解釈できる。

**シート側からの参照**
- 適用: `print.json` の `sections[].pattern {id, rev}`、`edition.json` の `patterns_used`（§4.9）。
- 生まれた場所: シートの op `pat.nominate {"pattern_id","rev":1,"rid","eid","bids","sids","oids","bbox"}`。シートの該当部分に小さな「型」バッジを出し、タップで型の詳細を開く。この op を undo すると、型は `withdrawn` になる（ファイルは消さない）。
- 適用の記録（`applications/<device_id>.jsonl`）: `{"at","pattern_id","rev","sheet_id","rid","eid","sid","mode":"auto|explicit","outcome":"adopted|discarded|edited","akapen_case":null}`。

### 7.5 「型にする」— iPad mini での指名の手順（A7 要件 1）

| 手順 | ユーザー | アプリ |
|---|---|---|
| 1 | 投げ縄で部分を囲む（印刷層のブロック・手書き・カード・図をまとめて選べる） | 枠の 70% 以上が入ったブロックを対象にする（Saber select.dart:15 の閾値を参考）。複合ブロック（場合分けなど）の一部だけを囲んだ場合は、ブロック全体を対象にし、囲んだ部分を `focus` として記録する |
| 2 | 操作バーの「型にする」 | 下からシート（中の高さ）を出す。同時に `nominate` を呼ぶ（名前・説明・骨格・条件の案。1〜2 秒） |
| 3 | 内容を確かめて「保存」 | シートの中身: (a) 選んだ部分の切り抜き（手書き込み）。(b) 出所（自動で入り、編集不可）: 本・周回（例「2周目（詰め）」）・章・版・ブロック数・手書きの本数・日時。(c) 名前（LLM の案が入る。待たずに書いても、音声で言ってもよい）。(d)「どこが良かったか」（任意の 1 行。音声可）。(e) 適用条件のチップ（本の種類と周回の種類は今のシートの値が入った状態。内容の手がかりは LLM の案で、編集できる） |
| 4 | — | `patterns/<id>/` に書き、シートに `pat.nominate` を出す。トースト「型にしました（取り消す）」 |

- 最短で 3 操作（囲む →「型にする」→「保存」）（P28）。
- リージョン全体なら見出し帯の⋯「このリージョンを型にする」、シート全体なら⋯「シート全体を型にする」（A7 L6「シート全体ではなく部分単位でも可」）。
- **オフラインや LLM の失敗**: 骨格は DSL の部分木から決定論的に作れる（内容をブロックの種類に応じたプレースホルダに置き換える）。名前の既定は「〈章名〉の〈ブロックの種類〉」。だから指名はオフラインでもできる。LLM による整え（名前・説明・条件の案）が済んでいない型は、`pattern.json` に `"tidy":"pending"` を持つ。オンラインに戻ると待ち行列が続きを送り（§15.9）、済めば `"done"` になる。型の詳細の「整える」で、手で実行することもできる。
- **版の無い 1 周目の部分**: 拾い帯・カード・手書きの並びから骨格を作る（拾いの並び → `list`、問答 → `keep`、手書きの範囲 → `space` か `figslot`）。

### 7.6 型の一覧・適用と、清書で LLM が型を参照する経路（A7 要件 3）

**一覧**（パネルの「型」タブと、画面G「型の一覧」）
- カードの中身: 見本の画像、名前、出所のバッジ（「塾 H1 p.3」または「『書名』2周目」）、段（block / section / region）、適用条件のチップ、使われ方（使った 7・採用 6）、状態。
- 絞り込み: 出所（塾プリント／自分のシート）、段、周回の種類、本の種類、状態。並び順: 今のシートに合う順（既定）、よく使う順、新しい順。
- 詳細:
  - 見本と、骨格をプレースホルダのまま描いたプレビュー。
  - 出所への移動。塾プリントなら `origins/` の PDF を該当ページで開いて矩形を光らせる。シートならその版のその部分へ飛ぶ。
  - 版の履歴（差分）、適用の一覧（タップでその版へ）。
  - 名前・説明・条件の編集、一時停止、引退。「この型で清書」。
- 改訂の提案の一覧（赤ペンから。§7.8）。1 タップで承認か却下。

**明示的に当てる**: 節やリージョンを選ぶ →「型を当てる」→ 型を選ぶ（選んだ範囲の段に合う型を先に出す）→ プレビュー →「採用」。版の `reason` は `pattern_apply` になり、その型は必ず使われる。

**清書のときの参照経路**（`RKBible.catalog(context)`）
1. **条件で選ぶ**: `status: active`。範囲に合う段。`when.book_types` が空かシートの本の種類を含む。`when.lap_kinds` が空か今の周回の種類を含む。条件はユーザーが決めたもので、アプリが勝手に絞るのではない。
2. **並べる**: ユーザーが固定（ピン）したもの → 採用率（ラプラス補正）→ 最近使ったもの。
3. **送る**: 条件を満たす型は**全件**、要約（id・名前・段・説明・要素・手がかり・骨格の要約。1 件 150 トークン程度）を kumihan スキルと一緒にキャッシュ付きのシステムプロンプトに入れる。見本の画像は上位 4 件だけ送る（画像は 1 件 1,000 トークン前後かかるため）。要約が 2 万トークン（型 130 件程度）を超えたら、そのときに絞り方をユーザーに諮る（U-17）。
4. **使う規則**（kumihan の SKILL.md に書く）:
   - 型は一覧にあるものだけを使い、節ごとに `pattern_ref` を書く。
   - 合う型が無ければ `pattern_ref: null` とし、要素の語彙だけで組む。
   - 新しい型の名前を作らない。
   - 型の骨格は内容に合わせて伸縮してよい（ケースの数など）。ただし要素の順序と組み合わせは保つ。
5. **記録**: 採用されたら適用の記録と `stats` を更新する。どの型が何回渡され、何回採用されたかが、次の並び順に効く。

### 7.7 清書と版 — 手書きと問答を失わない（A5 L10〜11）

**発動**: 清書はユーザーが起こす（費用がかかるので自動では走らせない）。きっかけはノンモーダルのチップで出す。
- 1 周目の最後の章を聞き終えた →「初版を作る（全章）」（A5 L12「まず1回やりきる」）。
- リージョンに、前の版の後で拾い・問答が 5 つ以上増えた →「清書」。
- 3 周目に入った →「全体を清書」。
- 範囲を選んで「清書」（節・章・シート全体）。

**手順**
1. 材料を集める（§6.7）。見込み額を出し、予算と照らす。
2. 実行する。JSON をストリームで受け、届いたセクションから順にプレビューに出す。
3. 検証（§6.8）→ レイアウト → 付け替えの試算（動く手書きの数、余白置き場に行く数）。
4. プレビュー（前後をスワイプで比べる、変わった部分の強調、余白置き場に行くものの一覧）。
5. 採用（全体か節ごと）、またはやめる。版のファイルはプレビューの時点で書き、採用されなかった版も履歴に残す（比べられるように）。

**付け替えの手順**（`RKTypeset.reanchor`）— 前の版に付いていた手書きとオブジェクトのそれぞれについて:
1. **新しい版での行き先を探す**（上から順に試す）:
   1. 同じ `bid`（残した内容は bid を引き継ぐよう LLM に指示し、系譜で検証する）。
   2. 系譜: `lineage` に旧 bid を含むブロック、または同じ出典 URI を持つブロック。
   3. 文字列: text アンカーの `q` を新しい版の本文から探す。同じ節で完全一致 → リージョン内で完全一致 → 正規化（NFKC、空白、ルビ）して一致 → 類似度 0.8 以上（4 文字以上）。
2. **新しいアンカーを作る**: 行き先に付け直したアンカー（`eid` は新しい版）を作る。`(dx, dy)`、図の `(u, v, fw)` は元のアンカーから引き継ぐ。位置と図の倍率は §4.8 の式で決まるので、図の大きさが変わっても、手書きは同じ部分を指し続ける（実物 H1 p.4 で図を赤でなぞったような書き込みのため）。点列とローカル変形は書き換えない。
3. **まとまりで動かす**: 2 秒以内に近くで書いたストロークは 1 つのまとまりとして一緒に動かす（語や図が途中で分かれないように）。まとまりの最初のストロークの行き先を決め、ほかのストロークは、それとの位置関係を保って同じ行き先に付ける。
4. **見つからない場合**: リージョンの余白置き場に移す（`band: margin` のアンカー。§4.8）。「元の場所」（旧版・旧 bid・`q`）を `from` に記録し、タップで旧版の位置を薄く重ねて見せる。**消さない。**
5. **問答カード**: LLM が `keep` で残した位置に置く。それが無ければ、対象の新しい行き先の直後に `ed.insert` する。本文に織り込まれた（`woven_into`）カードは、手書きが付いておらず固定もされていないときだけ隠す（`vis: woven`）。隠したカードも「元の問答を見る」で開ける。
6. **拾い**: 版に使われたら `state: woven` と `woven_into` を記録する。使われなかったら拾い帯に残す。

採用で出す op は `ed.adopt`、`ink.anchor`、`obj.set`、`ed.insert` だけである（`ink.xform` は出さない。位置を決めるものがアンカー 1 つなので、二重に動くことが無い）。これらを 1 つの undo グループにまとめ、1 回の undo で採用前に戻る。採用の後に不変条件を検査する（採用の前後で、生きているストロークとオブジェクトの数が変わらないこと、どれも新しい版で解けるアンカーを持つこと）。数が合わなければ採用を取り消してエラーにする。

**版の履歴と復元**: 画面F で、版の一覧・2 つの版の重ね合わせ・復元ができる。復元は新しい `ed.adopt` である。アンカーは版ごとに残っているので、その版にあった手書きは、そのまま元の位置に正確に戻る。その版を離れている間に書いたもの・動かしたものだけを、同じ付け替えの手順で復元先の版に移す。

### 7.8 赤ペンスキル（使うほど組版が良くなる仕組み）

**道具**: パレットの「赤ペン（校正）」。書いたストロークには `akapen` タグが付き、画面では破線の縁取りで普段の赤インクと見分けられる（§3.6）。

**印の辞書（marks.json）の初期値** — 印の形はユーザーの実際の書き癖（E12）から取った。ただし、それを組版への「直しの指示」として読む意味付けは、実物には無い【新規提案】である（実物の赤い線は勉強の書き込みで、組版への指示ではないため）。意味はユーザーが変えられる。

| 印 | 形の出所 | 直しの意味（初期値） |
|---|---|---|
| 赤の下線 | H1 p.3、H2 p.1 の赤い下線 | その語句を強調する（重要語の囲みか太字） |
| 波線と書き込み | H1 p.1 の波線と「温度一定ならこれ！」 | その書き込みを、その位置に注記（`callout`）か語りとして足す |
| 丸・枠で囲む | H2 p.4 の p_A の丸、H1 p.4 の図の枠のなぞり | 語なら重要語の囲みにする。図なら大きくするか、残す |
| 矢印 | handout-notes L15「矢印」 | 矢印の根元のものを先へ動かす |
| 取り消し線・× | （実物に無い。校正の一般的な記号） | 消す |
| 余白の「?」 | （実物に無い） | 説明を足す（問いとして扱い、答えを織り込む） |
| 余白の書き込み | handout-notes L15「補足語」 | 書かれた文を指示として読む |

**流れ**
1. 赤ペンで書く →「反映」。
2. 端末内で印を分類する（形の判定と文字認識）。各印が指すブロックを当たり判定で決める。
3. `akapen` のジョブ（§6.7）を実行する。LLM は曖昧な印を解釈し、版への差分と改訂の提案を返す。
4. プレビュー。各印の解釈を確度付きで並べ、確度の低い解釈は「この丸は『図を大きく』ですか？」のように はい／いいえ で確かめる。
5. 採用すると、新しい版（`reason: akapen`）ができる。赤ペンのストロークは `akapen-done` タグにして非表示にする（消さない。履歴で見られる）。ケースを `cases/<case_id>/` に保存する。

**学習の輪**
- **提案**: 同じ型（または同じブロックの種類）に同じ種類の直しが 2 回以上入ったら、akapen のジョブが改訂の提案を出す。提案先は型（骨格・説明・条件）、kumihan スキルの「学んだ規則」、印の辞書の 3 つ。提案は `proposals/` に保存する（`{id, target, change, reason, evidence:[case_ids], status: open/approved/rejected}`）。
- **承認**: 型タブの提案一覧で 1 タップ。承認すると型の `rev` が上がり（`revisions/` に写しを残す）、CHANGELOG と INDEX を作り直す。次の清書から新しい版が使われる。
- **効き目の指標**（型タブの「効き目」）: 清書 1 回あたりの赤ペンの数（減っていくのが良い）、型ごとの採用率、章ごとの清書し直しの回数。
- **回帰の確認**（任意。ユーザーが起こす）: 型を改訂した後、その型を採用した過去のリージョンを 1〜2 個清書し直し、前後を比べて見せる（見込み額を出す）。

### 7.9 周回・版・型の関係（A5 L9〜L12）

| 周回 | シートの状態 | 版 | 清書の発動 | 型との関係 |
|---|---|---|---|---|
| 1（pass、通し） | 下書きの層（拾い帯・問答カード・手書き）。リージョンに版が無い | まだ無い | 最後の章の後に「初版を作る（全章）」。「まず1回やりきる」（A5 L12） | 初版で、条件に合う型（主に定義の型）が初めて使われる |
| 2（deepen、詰め） | 章ごとに版がある。図の埋め込み、余白の挿入、赤ペン | 章単位の改版 | リージョンのチップ、範囲を選んで清書、赤ペンの反映 | 赤ペンで型が改訂される。良かった部分を「型にする」 |
| 3 以降（reharvest、再収穫） | 再収穫の拾い（③の印）、章をまたぐリンク、マインドマップ、音声解説 | 全体の改版 | 「全体を清書」 | 全体を俯瞰する型が使われる。周回ごとの採用率から、適用条件の見直しが提案される |

- 周回の種類は、LLM の既定の振る舞い（§2.2）、文脈の範囲（§6.4）、型の適用条件（§7.6）、画面で前に出すもの（§5.3）を決める。
- 適用条件の見直し: 型ごとに周回の種類別の採用率を集計する。採用率が 3 割未満の周回が続いたら（渡された回数 5 回以上）、その周回を条件から外す提案を出す。採用率が高いのに条件に無い周回があれば、加える提案を出す。どちらもユーザーが承認してから反映する。集計と提案の作成は RKBible が行い（操作 `pattern.review`）、いつ行うかは運び方 WS7 が決める（§15.5）。

### 7.10 組版スタイル（styles.json）と実物での較正

- 中身: 用紙幅（595pt）、本文・見出し・語り・式・キャプションの書体と大きさ、行送り、ブロックの間隔、囲みの線の太さと内側の余白、行頭記号の字下げ、図の幅（S / M / L / full の比率）、番号の 4 段のスタイル、色（印刷の黒、強調、語り）。
- 初期値は仮の値（本文 9.5pt、行送り 1.7 倍など）。実物の寸法は測っていないので、ここには書かない（§0.9）。
- 較正（M6）: 実物の内容で C01〜C20 の見本を組み、実物のページ画像と同じ幅で並べて比べる。合わせるのは、1 行の文字数、1 ページの行数、囲みの線、図の幅の比率。ユーザーが見て承認したら確定する。
- 変更は `styles.json` の編集で行い、ハッシュを版の `engine.styles_sha` に記録する（その版がどのスタイルで組まれたかを辿れる）。

### 7.11 スキル文書の構成

**kumihan/SKILL.md**（清書の system に入る。版はハッシュで記録する）
1. 目的: 塾プリントの密度（A6 の 6 項目）を、本の内容で再現する。
2. 入出力の契約: rs-print-wire/1。
3. 要素の語彙と出所: E1〜E12 → ブロックの種類と SMD 記法。
4. 型の使い方: 一覧にある型だけを使う。条件の読み方。`pattern_ref: null` のときの組み方。新しい型名を作らない。
5. 保全の規則: `keep`、bid の継承、lineage、引用の一致、手書きの余白。
6. 周回ごとの方針（§2.2）。
7. 語りの織り込み: E2 の文例。LLM が書く語りは `{{v:}}` で区別する。
8. 学んだ規則: 赤ペンの提案を承認したもの。日付とケース ID を付ける。

**akapen/SKILL.md**: 印の辞書の読み方、曖昧な印は聞き返すこと、差分の形式、提案を出す条件（同じ直しが 2 回以上）、規則の書き方。

更新は、承認した提案か手での編集（アプリまたは Windows）に限る。どちらも CHANGELOG.md に理由を残す。版の `job.bible_rev` には、そのときの型の版とスキルのハッシュの組を記録する。

---

## 8. Kindle OCR 側との供給契約（kocr-note/1）

### 8.1 位置づけと責任の分け方

- kocr の状態の正本は、v3 のとおり `state/pages/<連番>.json` と `book.json` である（v3 L14、v3 §1.6）。アプリはこれを直接は読まない。
- kocr に **deliver（配送）** の段を 1 つ足す（v3 の段順の S10 の後、G5 最終受入の後）。この段が正本から契約の形（kocr-note/1）を書き出し、MACBOOK-12 の Samba ライブラリ `/srv/data/books` の `<book_id>/` に置く。ノートの Vault とは別の場所である。
- 分ける理由:
  - kocr の内部形式が変わっても、アプリは契約の版だけを見ればよい。
  - Samba で運ぶのは、アプリに必要なファイルだけで済む。
  - 配送の完全性をハッシュで確かめられる。
- キーは v3 の規則をそのまま使う。ページの識別子はキャプチャの連番（v3 L62「「PDFページ」は使わない」）、ディレクトリは短い ASCII の book_id（v3 L93）。

### 8.2 配送ディレクトリと delivery.json

```
<book_id>/                         Samba ライブラリ `/srv/data/books` の直下
├─ book.json                書誌・章・図（契約用。§8.3）
├─ blocks.jsonl             本文ブロック（1 行 1 ブロック）
├─ chapters/<chapter_id>.md 章ごとの読める Markdown（生成物。閲覧用）
├─ figures/<fig_id>.<ext>   スクリプトで正確に切り出した図（v3 §1.4）
├─ audio/<chapter_id>.m4a   任意: kocr の TTS 音声
├─ timing/<chapter_id>.json 任意: 音声とブロックの時刻対応
├─ pages/<seq>.webp         任意: ページ画像（「元のページを見る」とスクリーンショット照合の精度向上に使う）
└─ delivery.json            最後に書く（目録）
```

```json
{"format":"kocr-note/1","book_id":"b0042","delivery_version":3,"generated_at":"2026-12-30T08:10:00+09:00",
 "kocr":{"version":"…","prompt":"…","schema":"…","gates":{"G5":"accepted"}},
 "files":[{"path":"book.json","sha256":"…","bytes":48211},{"path":"blocks.jsonl","sha256":"…","bytes":1520331},
          {"path":"figures/f0041-1.png","sha256":"…","bytes":183220}],
 "changes":{"since":2,"blocks":{"added":[],"modified":["41-3"],"removed":[]},"figures":{"modified":["f0041-1"]}}}
```

- kocr は、ほかのファイルをすべて書き終えてから delivery.json を最後に書く（一時ファイルに書いて名前を変える。v3 §1.6 の原子的な書き込みと同じ）。
- アプリは delivery.json の目録と各ファイルのハッシュを照らす（`RKBooks.validateDelivery`）。すべて揃って一致すれば `complete`、未着があれば `receiving`（揃い次第、自動で取り込む）、不一致なら `invalid`（バナーで知らせ、取り込まない）。

### 8.3 book.json と blocks.jsonl

**book.json（契約用）**

```json
{"format":"kocr-note/1","book_id":"b0042","title":"…","authors":["…"],"source_type":"kindle_reflow","lang":"ja",
 "capture":{"first_seq":1,"last_seq":312},
 "chapters":[{"chapter_id":"ch03","index":3,"title":"…","seq_start":38,"seq_end":64,
              "md":"chapters/ch03.md","audio":"audio/ch03.m4a","timing":"timing/ch03.json"}],
 "figures":[{"fig_id":"f0041-1","seq":41,"order":1,"chapter_id":"ch03","caption":"…","internal_text":"…",
             "file":"figures/f0041-1.png","w":1200,"h":800,"anchor":{"seq":41,"idx":3}}],
 "tts":{"figure":"skip","note":"chapter_end"}}
```

**blocks.jsonl**（1 行が 1 ブロック）

```json
{"seq":41,"idx":3,"type":"p","chapter_id":"ch03","text":"…｜飽和《ほうわ》蒸気圧…","sha256":"…","printed_page":"58","fig_id":null,"cont":[{"seq":42,"idx":0}]}
```

| 項目 | 意味 | v3 との対応 |
|---|---|---|
| `seq` | キャプチャの連番（ページの識別子） | v3 L62 |
| `idx` | ページ内のブロックの順番（0 から） | 1 ページ単位の起こし（v3 §1.2） |
| `type` | `h`（`level` 付き）/ `p` / `list` / `table` / `fig` / `code` / `math` / `note` / `toc` / `index` / `remark` | v3 のブロック型 `@h @p @list @table @fig @code @math @note @toc @index @remark`（L45） |
| `text` | 本文。ルビは `｜漢字《かんじ》` のまま。判読不能は `〔判読不能〕` | v3 L73、L75 |
| `printed_page` | ノンブル（本文には出さない、メタデータ） | v3 の `@page.printed_page` |
| `fig_id` | `type: fig` のときの図の ID | v3 の `@fig` |
| `cont` | ページをまたいで続く段落の続きの部分 | v3 の継続フラグによる決定論的な結合 |
| `sha256` | `text` のハッシュ（再配送で変わったかの判定に使う） | — |

- **ブロックのキー**は `seq-idx`（例 `41-3`）。ページをまたぐ段落は、最初の部分のキーで代表させ、続きを `cont` に持つ。シート側の URI（`kocr://<book_id>/b/41-3`）はこのキーを使う。
- **図のキー**は `fig_id`（`f<seq 4 桁>-<ページ内の順番>`）。

### 8.4 音声と timing（任意）

- `timing/<chapter_id>.json`: `{"chapter_id":"ch03","audio":"audio/ch03.m4a","segments":[{"seq":41,"idx":3,"t0":812.4,"t1":829.9}]}`。
- 現行の kocr は TTS の時刻対応を出していない。v3 は「tts.py は現行をそのまま使い」（v3 §1.5）としているので、timing を足すのは kocr 側の変更になり、承認が要る（U-16）。
- **アプリの既定**（U-4）: kocr の音声が無いか timing が無い場合は、端末内の TTS で blocks.jsonl から章の音声を作る。
  - 前面にいる間に、次の章を `AVSpeechSynthesizer` の書き出し（マーカー付きのバッファ書き出し。iOS 17 以降）で音声ファイルに先に作っておく。マーカーから正確な timing が得られる。
  - 再生はファイルとして行うので、ロック中も安定して流れる（S9 で確かめる【要確認】）。
  - 作る時間は 1 章あたり数秒〜数十秒と見込む【要確認 S9】。
- 読み上げの規則は v3 の TTS 契約表（L66〜75）と同じにする。図・表・コード・数式は読まない（図は設定で cue / caption に変えられる）。note は章末か読まない。toc・index は読まない。ルビは読みを使う。判読不能は読まない。

### 8.5 図の扱い（v3 との整合）

- 図の有無・本文中の位置・キャプション・大まかな矩形は起こしの LLM、正確な切り出しはスクリプト、という v3 の分担（v3 L59、v3 §1.4）で作られた `figures/` をそのまま使う。アプリは図を切り出し直さない。
- 図の中の文字は `internal_text` で受け取る（v3 L46）。アプリは本文に混ぜず、問いの文脈と検索の索引にだけ使う。
- 図は読み上げない（v3 L69 の既定）。代わりに、再生が図のアンカー（`anchor.seq/idx`）を過ぎたら図トレイの先頭に出す（§5.5）。
- シートに貼った図は、アセットに複製する（`asset.add` の `src` に `kocr://…/fig/…` を残す）。だからシートは配送物が無くても成立する。

### 8.6 フィードバック（アプリから kocr へ）

- 本文の誤りや図の切り出しの誤りに気づいたら、ブロックや図を長押しして「誤りを報告」を選ぶ。アプリは `_system/feedback/kocr/<book_id>/<id>.json` を書く。
  - 中身: `{"book_id","uri","kind":"text_error|figure_crop|figure_missing|chapter_boundary","note","proposed_text","screenshot?":"sha256","at"}`
- kocr 側では、これを修正パッチの候補として扱う。v3 の「起こし後に本文を変えてよいのは (a) 単体テスト付きの決定論正規化、(b) 画像根拠つきで記録した修正パッチ、の2経路のみ。」（v3 L47、v3 §1.2）に従い、kocr がページ画像で確かめてから `overrides/` に入れる。アプリの報告がそのまま本文を書き換えることはない。

### 8.7 再配送（更新）

- kocr が修正して配送し直すと、`delivery_version` が上がり、`changes` に変わったキーが入る。
- アプリはチップ「本の更新があります（ブロック 3、図 1）」を出し、ユーザーが適用を選ぶ。シートに複製済みの図と、版の中の本文はそのまま残る（自動では書き換えない）。変わったキーを参照している版のブロックには「本の側が更新されました」の印を付け、次の清書で新しい本文が使われる。
- 消えたキーを参照しているものは、印を付けるだけで消さない。

### 8.8 届け方（Pro 3 → iPad）

- **推奨**（U-16 の再決定）: MACBOOK-12 で Samba の共有 `/srv/data/books` を出し、Pro 3 の kocr deliver はそこへ直接書く。iPad では Files／フォルダピッカーでその共有を選び、セキュリティスコープ付きブックマークで保持する。
  - これは v3 の未決 4「成果物をメイン PC へ届ける方法」（L118）への一つの答えにもなる。メイン PC からも同じ Samba 共有が見える。
  - アプリは配送ルートを走査し、「空の共有」と「サーバー・ネットワーク・権限の失敗で届かない共有」を分けて表示する。
  - 取り込み時に本文と図は端末内のキャッシュへ写す。音声とページ画像は大きいので配送フォルダに残し、共有に届くときに読む。取り込み済みの本文と図は、共有に届かない間も開ける。
- **代替**:
  - (a) OneDrive など、iPad の「ファイル」で見える場所に配送し、そのフォルダを配送ルートとして選ぶ。
  - (b) ほかの SMB 共有や手元のフォルダを配送ルートとして選ぶ（検証や非常用）。

### 8.9 kocr 側に頼む変更（承認事項 U-16）

| 変更 | 必須か | 規模の目安 |
|---|---|---|
| deliver の段（kocr-note/1 の書き出し、delivery.json の目録とハッシュ） | 必須 | 0.5〜1 エージェント日 |
| MACBOOK-12 の Samba 共有 `/srv/data/books` の用意と、Pro 3 からの書き込み | 推奨 | ユーザーの操作が 30 分程度 |
| timing の出力（tts.py の変更） | 任意（無ければ端末内 TTS） | 0.5 日 |
| ページ画像の書き出し（`pages/`） | 任意 | 0.25 日 |
| フィードバックの取り込み（`overrides/` の候補化） | 任意 | 0.5 日 |

---

## 9. Goodnotes からの機能対応表

- 判定の基準は製品の目的（超軽量・超高速・行為に対して必要十分か）とユーザーの行為だけである（BRIEF L17）。実装の手間は理由にしない。
- 「落とす」は BRIEF L23 で確定した 4 つ（マーケットプレイス、コラボレーション、ベンダー独自のクラウドとアカウント、ベンダーの AI サブスク）だけ。それ以外で落とすべきと考えるものは「判断保留」としてユーザーに諮る（U-10）。判断されるまでは「持ってくる」扱いとする（網羅が既定）。
- 確度の欄は、機能の存在の裏付けを示す。公式 = Goodnotes 公式サポートで確認。第三者 = 第三者の資料。一般 = 一般的な知識で、今回は確かめていない。

| Goodnotes の機能 | 判定 | ReadingSheet での対応 | 理由 | 確度 |
|---|---|---|---|---|
| ペン（万年筆・ボールペン・筆ペン）、筆圧、太さ、色、お気に入り | 持ってくる | PencilKit のインク 8 種、プリセット 5、パレット（§5.9） | BRIEF-4 | 公式 |
| ペン先の鋭さ・手ぶれ補正などの書き味の調整 | 持ってくる（差あり） | PencilKit はこれらの調整を公開していない。差の扱いは U-9 | BRIEF-4 | 公式（Goodnotes 側） |
| マーカー（直線のマーカーを含む） | 持ってくる | マーカーのインク＋図形補正で直線。文字の下に描く（§3.6） | BRIEF-4 | 一般 |
| 消しゴム 3 モード（精密・標準・ストローク）、消す対象のフィルタ、自動解除 | 持ってくる | §5.9 | BRIEF-4 | 公式 |
| 投げ縄（選択・移動・拡縮・回転・色・コピー・切り取り・テキスト化・画像化） | 持ってくる | §5.9 | BRIEF-4 | 第三者 |
| 図形（描いて止めると整形、塗り） | 持ってくる | §5.9 | BRIEF-4 | 一般 |
| テキストボックス | 持ってくる | text オブジェクト（SMD） | BRIEF-5 | 一般 |
| 画像（挿入・切り抜き・拡縮・回転）、カメラ、書類スキャン | 持ってくる | image オブジェクト、VisionKit | BRIEF-4・5 | 一般 |
| テープ | 持ってくる | tape オブジェクト | 再収穫の周回で隠して思い出すのに使える | 一般 |
| レーザーポインタ | 持ってくる | §5.9 | 書く機能一式 | 一般 |
| ズームウィンドウ | 持ってくる | §5.1.3 | mini で小さく書くのに必須（A1） | 一般 |
| 定規 | 持ってくる | PencilKit の定規 | 書く機能一式 | 一般 |
| 要素（自分のクリップ集） | 持ってくる | `_system/elements/` | 書く機能一式 | 一般 |
| 手書きのテキスト変換 | 持ってくる | PKStrokeRecognizer、無ければ LLM（§6.7） | 検索と清書の材料 | 一般 |
| ページの追加・テンプレート（白紙・罫線・方眼・ドット）・移動・複製・削除・サムネイル | 持ってくる | シートはリージョン、PDF 文書はページ（§4.12、§5.9） | BRIEF-4 | 一般 |
| 自作のテンプレート（PDF や画像から） | 持ってくる | PDF 文書のページの追加で、任意の PDF ページをテンプレートにできる | 書く機能一式 | 一般 |
| ノートブックの表紙 | 持ってくる（形を変えて） | ノートブックを作る操作が無いので、本の表紙（kocr の最初のページ画像）を本棚のサムネイルにする | 準備ゼロ（BRIEF-6）と両立させる | 一般 |
| PDF の取り込みと注釈、PDF 内のリンク、アウトライン、しおり | 持ってくる | RSPDF（§4.12） | BRIEF-4 | 一般 |
| ハイパーリンク（ページ・Web） | 持ってくる | link オブジェクト | 書く機能一式 | 一般 |
| 検索（手書き・入力した文字・PDF の文字） | 持ってくる | §5.10。画像内の文字も Vision で索引する | BRIEF-4 | 一般 |
| フォルダ・お気に入り・最近・並べ替え | 持ってくる | §5.10 | BRIEF-4 | 一般 |
| undo・redo（ジェスチャ含む） | 持ってくる（強化） | 上限なし・再起動後も効く（§4.17） | BRIEF-4「深い undo」 | 一般 |
| 書き出し（PDF・画像・印刷・共有） | 持ってくる | ベクタ PDF、PNG、AirPrint、共有シート | BRIEF-4 | 一般 |
| Goodnotes 独自形式での書き出し | 置き換える | 正本そのものが公開形式（§4）なので、独自形式は要らない | BRIEF-7 | 一般 |
| 音声の録音とノートの同期再生 | 持ってくる | §5.9 | 聞く行為に合う | 一般 |
| タブ・複数ウィンドウ・Split View | 持ってくる | 複数ウィンドウ（UIScene）。タブは常設の帯にせず、≡ の「開いている書類」から切り替える | mini の画面の予算（A1） | 一般 |
| 読み取り専用 | 持ってくる | §5.9 | 書く機能一式 | 一般 |
| ダークモード・暗い紙 | 持ってくる | §5.9 | 書く機能一式 | 一般 |
| 手書きの言語の設定 | 持ってくる | 認識の言語の設定 | 検索 | 一般 |
| スクロールの方向（縦・横） | 持ってくる | PDF 文書で選べる。シートは縦 | 書く機能一式 | 一般 |
| アプリのロック（Face ID など） | 持ってくる（任意の設定） | LocalAuthentication | 個人の読書記録を守る | 一般（存在を確かめていない） |
| 自動バックアップ（外部クラウドへ） | 置き換える | 正本のある Vault をアプリ内 git が GitHub private リポジトリへ送る。履歴自体がバックアップで、Windows 側にも clone できる | BRIEF-7 | 一般 |
| Goodnotes アカウントと独自の同期 | 落とす | — | BRIEF L23（ベンダー独自クラウド／アカウント） | 一般 |
| マーケットプレイス（テンプレート・ステッカー・プランナー） | 落とす | — | BRIEF L23 | 一般 |
| 共同編集・共有リンク・コメント | 落とす | — | BRIEF L23。読書ノートは 1 人で育てる（A2 の対象外にも該当） | 一般 |
| Goodnotes の AI（質問・要約・スペルチェック・数式の補助など）のサブスク | 落とす（機能は自前で提供） | 質問 → ask、要約 → 清書とマインドマップ、スペルチェック → iOS の標準、数式 → 数式ブロックと ask | BRIEF L23。LLM は同じ面に自前で持つ（BRIEF-5） | 一般 |
| ホワイトボード（本に結び付かない無限キャンバス） | 対象外 | シート自体が本ごとの縦に伸びる面である | A2（汎用の白紙ノートは設計しない） | 一般 |
| テキスト文書（入力専用の書類） | 対象外 | 文字入力はシート内の text オブジェクトで行う | A2 | 一般 |
| 学習セット（フラッシュカード） | 判断保留（U-10） | 持ってくる場合: 拾った用語と問答からカードを作り、テープで隠して復習する | 行為（聞く・拾う・貼る・書く・問う・見る）との対応が弱い | 一般 |
| プレゼンテーションモード（外部ディスプレイ） | 判断保留（U-10） | 持ってくる場合: 外部ディスプレイにシートだけを映す | 個人の読書ノートの行為に「人に見せる」が無い | 一般 |

---

## 10. 性能目標（対象: iPad mini 8.3 インチ。下限機は A15 の第 6 世代）

ADDENDUM-1 L20 に従い、すべての数値は iPad mini（8.3 インチ）で測る。下限機は iPadOS 27 が動く最も遅い mini（第 6 世代、A15、メモリ 4GB）とする。ユーザーの手元の機種が A17 Pro 以降の場合はその機種で測り、A15 での余裕は「未確認」と記録する（U-14）。mini の画面は 60Hz なので、1 フレームは 16.7ms である。

### 10.1 目標の一覧

| ID | 項目 | 目標 | 測り方 |
|---|---|---|---|
| P1 | 起動（コールド）→ 書ける | 中央値 1.0 秒以内、p90 1.3 秒以内。見えているリージョンのインクが全部揃うまで、さらに 0.5 秒以内 | XCTApplicationLaunchMetric と signpost `launch.inkReady`（起動用キャッシュを表示し、PKCanvasView が入力を受けられ、道具が復元された時点）、`launch.regionReady`。30 回。履歴から復元した起動（§4.16）は別に数える |
| P2 | 復帰（ウォーム）→ 書ける | 0.2 秒以内 | signpost `resume.inkReady` |
| P3 | 章の聞き終わり → ノート開始の状態 | 0.5 秒以内 | signpost `chapterEnded` → `region.ready` |
| P4 | 配送の取り込み → シート作成とチップ | ファイルが端末に揃ってから 2.0 秒以内（300 ページの本: blocks 約 1.5MB、図 150 点 約 60MB） | signpost `delivery.validate` → `library.chip` |
| P5 | インク遅延の上乗せ | 素の PKCanvasView との差が 4ms 以内（マーカーとペンの両方で） | 240fps のスロー動画で、ペン先の移動からインクが出るまでのフレーム数（1 フレーム 4.17ms）を、素の PKCanvasView だけのアプリと本アプリで比べる。各 20 回 |
| P6 | 書いている間のヒッチ | ヒッチ時間比 5ms/s 以下 | Instruments の Animation Hitches、XCTOSSignpostMetric |
| P7 | スクロール・ズームのヒッチ | ベンチのシートで 5ms/s 以下。キャンバスの割り当ての切り替えを含む。印刷とインクのずれが目に見えない（1px 以内） | 同上（自動スクロールの UI テスト）。ずれは画面収録のコマで測る |
| P8 | 新しく見えたタイルの描画 | 空白のタイルが 100ms を超えて出ない | タイルごとの signpost |
| P9 | リージョンへの移動（目次・ミニマップ） | 描画完了まで 150ms 以内（インクは写しでよい）。書けるまで 300ms 以内 | signpost |
| P10 | ズームの停止点への遷移 | 250ms のアニメーションでヒッチなし | Animation Hitches |
| P11 | 拾う → 拾い帯に現れる | 150ms 以内 | signpost |
| P12a | マイクのタップ → 録音開始 | 100ms 以内 | signpost |
| P12b | 話し終わり → 問いのカード | 600ms 以内 | signpost |
| P12c | 送信 → 最初のトークン | p50 2.5 秒以内、p95 5 秒以内（Wi-Fi） | 交換ログの集計（§6.11） |
| P12d | 600 字の答えの完了 | p50 12 秒以内 | 交換ログ |
| P13 | 指さした対象の強調 | 100ms 以内 | signpost |
| P14 | undo | 通常 50ms 以内、再起動後の最初の undo 300ms 以内 | signpost |
| P15 | 投げ縄 | 500 本を選んでハンドルが出るまで 100ms 以内。ドラッグ中のヒッチ 5ms/s 以下 | signpost、Animation Hitches |
| P16 | 消しゴム（標準モードの部分消去） | 1 フレーム（16.7ms）以内に見た目に反映 | signpost ＋ 240fps 動画 |
| P17 | 図形補正 | 0.5 秒止めた後 100ms 以内 | signpost |
| P18 | シート内の検索 | 文字の検索は最初の結果まで 100ms 以内。手書きの検索は、認識の索引を引いて 1 万本のシートで 500ms 以内【要確認 S4】 | signpost |
| P19 | 全体の検索 | 本 50 冊で最初の結果まで 200ms 以内 | signpost（FTS5） |
| P20 | PDF の取り込み | 300 ページの PDF で最初のページの表示まで 1.0 秒以内。文字の索引は裏で 30 秒以内 | signpost |
| P21 | PDF のページ操作 | サムネイルをタップしてから表示まで 150ms 以内。ページの追加・移動・削除は 100ms 以内 | signpost |
| P22 | 清書のレイアウト | 3,000 字・図 6 点のリージョンで 300ms 以内 | XCTClockMetric（単体テスト）と signpost |
| P23a | 永続化（ジャーナル） | 操作から 1 秒以内に、端末内のジャーナルへ書いて fsync が済む。Vault や回線の状態によらない | signpost `journal.flush`、強制終了テスト（Vault が使えない状態と、協調ロックを取られた状態を含む） |
| P23b | Vault への移し替え | 協調ロックがすぐ取れるとき、契機から 2 秒以内【新規提案】。待たされている間も P6 と P23a を満たす | signpost `vault.transfer`（ロック待ちと書き込みを分けて記録する） |
| P24 | メモリ | ベンチのシートでピーク 1.2GB 以下（全リージョンを端から端までスクロールし、書きながら測る）。1 時間の使用で強制終了（jetsam）なし | XCTMemoryMetric、Instruments の Allocations、MetricKit |
| P25 | アプリのサイズ | ダウンロード 30MB 以下 | App Store Connect のサイズ報告、または書き出した .ipa |
| P26 | 電池 | 1 時間の「聞く＋書く」で、純正のメモと音楽の再生を同時に使った場合の消費の 1.1 倍以内 | Xcode のエネルギー計測、MetricKit。同じ条件で両方を測る |
| P27 | 書き出し | ベンチのシート（A4 で約 40 ページ）のベクタ PDF を 5 秒以内。view/ の再生成は裏で 10 秒以内 | signpost |
| P28 | 操作数と画面の予算 | 書く状態の常設 UI は画面の 5% 以下。準備は 0 操作。拾うは 1 タップ。問うは 1 タップ。型にするは 3 操作以内。清書は 3 操作以内 | UI テストで操作数を数える。スクリーンショットで UI の面積を測る |
| P29 | 書き起こしの確定 | 話し終わりから 500ms 以内 | signpost |
| P30 | Vault の変更の検出 | 前面に来たときの走査 1 秒以内（索引あり）。前面にいる間は 60 秒以内に検出 | signpost |
| P31 | 全再生 | 10 万 op を 1.5 秒以内 | XCTClockMetric |

### 10.2 測り方の共通条件

- **ビルドと端末**: リリース構成でビルドする。起動は、日常で使う署名（TestFlight か開発用プロファイル）のビルドで測り、署名の種類も記録する。端末は再起動してから 2 分置く。電池 50% 以上、低電力モードはオフ。ネットワークを使う項目は同じ Wi-Fi で測り、それ以外は機内モードで測る。
- **回数と記録**: 各項目 10 回（起動は 30 回）測り、中央値と p90 を記録する。結果は `_system/metrics/<device_id>/` に書き、版（コミット）と一緒に残す。
- **ベンチの材料**:
  - 合成シート: 12 リージョン、ストローク 1 万本（実際に書いたストロークを複製したもの）、図 200 点、問答 100 件、op 10 万。テストのコードで生成する。
  - 実物: 塾プリント 2 点（PDF 文書として取り込む）。
  - 300 ページの PDF。
- **計測の道具**: XCTest の性能指標（XCTApplicationLaunchMetric、XCTOSSignpostMetric、XCTMemoryMetric、XCTClockMetric）、Instruments（Animation Hitches、Time Profiler、Allocations、Energy）。アプリの中には、項目 ID を名前にした os_signpost を入れる。実地のデータは MetricKit（起動時間、ヒッチ、メモリ、診断）で集め、ローカルに保存するだけにする（外へは送らない）。
- **リリースの関門**: すべての項目を mini で満たすこと。満たさない項目は、数値と理由をユーザーに示して承認された場合だけ例外にする（M7）。

---

## 11. 検証: 端末側が iPadOS だけで完結するか（ADDENDUM-4）

### 11.1 日常の行為ごとの検証表

前提: LLM はクラウドを使う（A4 で前提とされている）。「完結」とは、iPad の上の操作だけで行為が成り立ち、Mac も、iPad に常駐する処理も要らないことをいう。

| 行為 | iPadOS の上の仕組み | 完結 | 制約と、満たさないときの代わり |
|---|---|---|---|
| 受け取る | 配送物は MACBOOK-12 の Samba 共有にあり、アプリは Files のブックマーク越しに走査し、取り込み、シートを作る | ○ | 配送物を作るのは Pro 3（供給側。端末側ではない）。共有に届かない間は新しい配送と更新は分からないが、取り込み済みの本文と図は開ける。音声とページ画像は共有に届くときだけ読める |
| 聞く | アプリ内のプレーヤー（バックグラウンドの音声モード）。音源は kocr の音声か、端末内 TTS で作った音声ファイル | ○ | ロック中も続く【要確認 S9】。章末はローカル通知で知らせる |
| 拾う | 1 タップ。ロック中は Control Center のコントロールか App Intent【要確認 S14】 | ○（ロック中は △） | ロック中の拾いが使えなければ、通知のアクション「拾う」で代える |
| 貼る | 図トレイ、貼り付け、他アプリからのドラッグ＆ドロップ、写真、スクリーンショットの照合（Vision） | ○ | — |
| 書く | PencilKit とアプリの描画。書いたものは端末内のジャーナルに残る | ○ | git や回線の状態を待たない（§4.20） |
| 問う | 端末内の STT → クラウドの LLM（URLSession）→ シートに固定 | ○ | ネットワークが要る。オフラインのときは待ち行列に入れる（§6.9） |
| 清書・赤ペン・型・マインドマップ・音声解説 | クラウドの LLM ＋ 端末内のレイアウトと TTS。長いジョブは BGContinuedProcessingTask | ○ | 裏に回るとシステムに打ち切られることがある → リージョン単位で再開する |
| 見る | シート、全体ズーム、検索、PDF の書き出し | ○ | Windows での閲覧は、ノート用 GitHub リポジトリを clone した作業 copy（端末側の外） |
| 正本を持つ | 端末内のジャーナルで受け、iPad 上の見えるフォルダ（ユーザーが選び、ブックマークで保持）へまとめて移す。Vault の `.git` をアプリが commit し、GitHub private リポジトリへ送る（§4.20） | ○ | 裏に回った直後に移しきれなければ、次に前面に来たときに続ける。push できなくてもローカル commit は残る。ユーザーが誤って iCloud などへ置いた場合の退避ファイルは commit せず、取り寄せを促す |

### 11.2 検証項目

| ID | 検証すること | 方法 | 合格の条件 |
|---|---|---|---|
| V-1 | サンドボックスと共有の場所: 正本を、ほかのアプリや Windows から見える場所に置けるか | S3: 「ファイル」の「この iPad」にフォルダを作ってブックマークし、書き込む → 再起動後にブックマークを解決する → アプリ内 git で GitHub private リポジトリへ送る → Windows で clone して見る → Windows の clone で書いて push した op を iPad で読む | 全部できる。ブックマークの失効時には、選び直しのバナーが出て、データは失われない |
| V-2 | 大きなファイルの受け渡し（OCR の成果物、音声） | 300 ページの本（約 60MB）と音声（1 章 約 14MB、AAC 64kbps で 30 分の想定）を Pro 3 から Samba 共有へ配送し、iPad で取り込む。共有を切った状態では、取り込み済みの本文と図が開け、音声とページ画像だけが読めないことを確かめる | 前面にいる間に本文と図の取り込みが終わる。共有に届く間は音声とページ画像を開ける。取り込みの間も書く操作は止まらない |
| V-3 | iPad に常駐する処理が無いこと | フォルダの監視は前面の走査（60 秒ごとと、前面に来たとき）で代える。バックグラウンドで動くのは、音声の再生と、ユーザーが起こした BGContinuedProcessingTask だけ | iPad 側に常駐の仕組みが無い。常駐するものは Pro 3（kocr、任意の agent_session の実行役）にだけある |
| V-4 | 裏に回っても聞く・拾うが続くか | S9・S14: ロックした状態で章を最後まで再生し、章末の通知と、ロック中の拾いを試す | 章末まで止まらない。通知が出る |
| V-5 | 長いジョブ | S9: 全章の清書を開始してアプリを裏に回す | システムの進捗表示が出て続く。打ち切られても、前面に戻ると続きから再開する |
| V-6 | オフライン | 機内モードで、書く・拾う・聞く（端末内 TTS）・問う（待ち行列）を試す | 書く・拾う・聞くは普通に動く。問いは待ち行列に入り、オンラインに戻ると送られる |
| V-7 | Mac への依存 | 運用の流れを確かめる: ビルドと署名にだけ Mac を使い、実行時には使わない | 有料の ADP なら、TestFlight（90 日）か開発用プロファイル（約 1 年）で、日常は Mac なしで回る。無料チームの場合は 7 日ごとに Mac で再署名が要る（運用上の Mac 依存。§14） |
| V-9 | 書き込みの二層（§4.20。V-8 は §15.10） | S3 の試作と M1 のビルドで: (a) 通常・遅い回線・機内モードで 10 分ずつ書き続ける。(b) 別のプロセスか試験用のコードで協調ロックを 30 秒握ったまま書く。(c) 移し替えの途中と、ジャーナルに書いた直後に強制終了する。(d) 書いてすぐホームに戻る。(e) ロック中に拾う | (a)(b) P23a を満たし、書く操作が止まらない。(c) 再起動後に、書いた 1 秒前までの内容があり、Vault の自分のセグメントがジャーナルと一致する。(d)(e) 何も失われず、遅くとも次に前面に来たときに移し終わる |

### 11.3 完結しない点と、その代わり（隠さずに挙げる）

1. **本の配送は Pro 3 が要る**: 供給側（kocr）の処理であり、端末側の行為ではない。代わりの入口として、PDF の取り込み（「ファイル」から）は iPad だけで完結する。
2. **ビルドと署名には Mac（Apple silicon、macOS Tahoe 26.6 以降、Xcode 27）が要る**: 実行時には要らない。無料チームでは 7 日ごとの再署名が Mac 依存になる → 有料の ADP と TestFlight を推奨する（U-13）。
3. **ロック中の拾い**: 仕組みが使えなければ、通知のアクションで代える。
4. **agent_session の経路（任意）**: Windows で動く。使わなくても全機能が成り立つ（既定は API 直結）。
5. **裏に回った後の移し替えと push**: アプリが止まっている間は、ジャーナルから Vault への移し替えも git の commit／push も進まない。裏に回る時点で移し、書き込みの切れ目で commit するが、間に合わなかった分や push できなかった分は、次に前面に来るまで GitHub からは見えない（端末内には残っていて、失われない）。常駐の処理で補うことはしない。

macOS で常駐する処理や、Mac を前提にした仕組みは、設計のどこにも入れていない。

---

## 12. 実装計画とマイルストーン（ADDENDUM-3）

### 12.1 方針

- **順序**: 読書の縦串（受け取る → 聞く → 拾う → 問う → 書く → 初版）を最初に通す。初版を「まず1回やりきる」（A5 L12）という考え方を、作る順番にも当てはめる。
- **落とさない**: 期間内に終わらない分も、同じ順番で作り続ける。どれかを落とすかはユーザーだけが決める（A3 L9。U-20）。
- **並行**: Foundation だけに依存するモジュールは Linux でビルドとテストができる（§3.3）。Mac が要るレーンと要らないレーンを分けて並べる。インターフェースは §3.4 で固定してあるので、相手のモジュールは仮の実装で先に進められる。
- **危険を先に潰す**: スパイク（S1〜S14）は、結果しだいで代わりの案に切り替えるための試作である。M0 で行うのは、**外れるとほかのレーンの形式や土台まで変わる 5 件**（S1・S2・S3・S6・S7）だけにする。残りの 9 件は、結果を使うマイルストーンの直前か途中に行う（§12.2）。やめるスパイクは無い。
- **実機は 1 台**: 実機での測定とインストールは、レーンを増やしても 1 つずつしか進まない。試作はレーンごとに並行して作り、実機に載せる測定だけを順番に行う（§12.4）。
- **毎日、実機で確かめる**: 毎日の終わりにビルドを iPad に入れ、その日の出口の確認を行う。Pencil の遅延の撮影や、聞く・問うの確認にはユーザーの手が要る（1 日 15〜30 分）。
- **実装する環境**: ビルド・署名・実機での確認は、ユーザーの環境（Xcode のある Mac、iPad mini、ユーザーのエージェントのパイプライン）で行う。

### 12.2 スパイクと、行う時期

「時期」の太字が M0（Phase 0）で行うもの。

| ID | 確かめること | 方法 | 合格の条件 | だめなときの代わり | 時期 | レーン | 目安 |
|---|---|---|---|---|---|---|---|
| S1 | PencilKit（iOS 27）: 安定したストローク ID、ID を指定して PKStroke を作れるか、選択 API、消去パス、undo の差し替え。**加えて**: (a) 点列をローカル座標にして `transform` で戻しても見た目が同じか、`mask` の座標系（§4.6）、(b) フィルタ付きの部分消去の速さ、(c) `mask` で区切った破線・点線の見え方と速さ（U-28） | 小さな試作。(a) は 8 種のインクで、元の描画と画素を比べる。(b) は 1 万本のシートの、最も本数の多いリージョン（2,000 本）で測る。(c) は 8 種のインクで破線と点線を書き、そのうち 200 本を破線にしたリージョンで書く・動かす・消す | ID で追加・消去・変形の差分が取れる。PencilKit の undo を無効にして自前の undo に一本化できる。(a) 見た目の差が目に見えない。(b) 1 フレーム（16.7ms）以内（P16）。(c) 窓の内側だけが見え、離したときの切り替わりがちらつかず、P5〜P7 を保つ | ストロークの同一性を（作成時刻・乱数の種・点の数）のハッシュで判定する。(a) 表示のときに原点を点列に足す。(b) 消している間は対象を隠すだけにし、線の分割はペンを離したときに行う。(c) `substroke(range:)` で描く区間ごとの PKStroke に分けて見せる（保存の形は変えない） | **M0** | A | 0.75 |
| S2 | 5 層のステージ（§3.6）: 兄弟のビューを 1 つのスクロールに合わせられるか。マーカーとペンのキャンバスの重ね合わせ | 試作。印刷の文字・枠線・表の罫線の上に、黒と赤のペンで取り消し線・丸囲み・矢印を書き、同じ語にマーカーも引く。明るい紙と暗い紙で見る | 全倍率でくっきり描け、印刷とインクがずれない（1px 以内。スクロール中も）。**ペンの書き込みが文字と罫線の上にはっきり見え、マーカーは文字を薄めない。暗い紙でも、マーカーの上の文字が読める（コントラスト比 4.5 以上）** | スクロールとズームの間だけ、キャンバスを写しに切り替える | **M0** | A | 0.5 |
| S3 | 見えるフォルダとアプリ内 git: ブックマーク、再起動後の解決、Samba の「空の共有」と「届かない共有」の区別、オフラインでローカル commit が残るか、Windows の clone と notectl の往復。**加えて（§4.20）**: (a) 協調ロックの待ち時間、(b) 移し替えが裏に回った直後とロック中に終わるか、(c) push の失敗から再開できるか、(d) `.jsonl` の競合を op id で両方残せるか | 二層の書き込みと git 同期だけを入れた試作＋Windows。(a)〜(c) は、通常・遅い回線・機内モードで 10 分ずつ書いて測る。Samba は MACBOOK-12 の共有か、同じ形のローカルフォルダで試す | V-1 と V-9 の条件。測った値で、移し替えの間隔（20 秒・5 分）とセグメントの大きさ（1MB）を決める | 間隔と大きさを変える。Samba に届かなければ、本文と図は取り込み時に端末内へ写すので読書は続く。音声とページ画像だけが待ちになる。git がだめなら commit だけを残し、履歴の保存と配信を分けて直す | **M0** | B 0.5（iPad 側）＋D 0.25（Windows 側） | 0.75 |
| S4 | PKStrokeRecognizer の日本語対応と速度 | 実機で `supportedLanguages` を見て、手書きの日本語を認識させる。1 リージョン分の索引を作る時間も測る | 日本語に対応し、裏の索引作りが書く操作を妨げない（P6）。索引を引く検索が、1 万本で 500ms 以内 | (a) LLM による文字起こし（既定の代わり）、(b) ML Kit Digital Ink（日本語対応。外部 SDK になるので U-15 で承認を得てから） | M5 の前 | A | 0.25 |
| S5 | STT: DictationTranscriber と SpeechTranscriber の比較（ja_JP）、語彙のヒントの効き、確定までの時間、モデルの取得 | 本の用語を含む問い 30 文で比べる | 用語の誤りが少ない方を採る。確定 500ms 以内 | 旧来の SFSpeechRecognizer（端末内認識と語彙のヒント） | M2 の前 | B | 0.25 |
| S6 | 組版エンジン: Core Text／TextKit 2 で日本語、ルビ、行内の数式、囲み、図の回り込みを組めるか、速度 | C02 と C06 の見本で組む | 見た目が成り立ち、P22 を満たす | 囲みと回り込みを自前の行分割で実装する | **M0** | B | 0.5 |
| S7 | LLM: 平坦なスキーマの構造化出力が Fable 5.2 と Opus 5.5 で通るか、出力の妥当率、effort ごとの最初のトークンまでの時間、清書の思考トークン、キャッシュの効き | 実際の章 3 つで清書し、問い 20 問 | スキーマが通る。妥当率 90% 以上（再試行込みで 100%）。費用と遅延の実測値を §6.10・§6.11 に反映する | スキーマをさらに小さくする。強制のツール呼び出し（strict）に切り替える | **M0** | D | 0.5 |
| S8 | インクの遅延とヒッチの基準値 | 素の PKCanvasView と、M1 で作っている 5 層のステージを 240fps で撮る | P5 から P7 | タイルの描画を軽くする。プレーンの更新を間引く | M1 の途中 | A | 0.25 |
| S9 | 裏に回ったとき: ロック中の再生、端末内 TTS のファイル書き出し（1 章の所要時間）、章末の通知、BGContinuedProcessingTask | 実機で 1 章を通す | 章末まで止まらない。書き出しが 1 章 60 秒以内 | TTS をその場で読み上げる（AVSpeechSynthesizer の直接再生） | M2 の前 | B | 0.25 |
| S10 | メモリとコールド起動: 章リージョン単位の仮想化（§3.6）が動いた時点の M1 の実装で、ベンチのシート（12 リージョン・1 万本・図 200 点）を 4GB の端末で動かす | Instruments で、端から端までのスクロールと書き込みのピークを測る。割り当ての切り替えで `ink.del` が出ないことをログで確かめる。端末の再起動から 2 分後のコールド起動を 30 回測り、システムの分・起動用キャッシュを読む分・キャンバスを作る分に分けて記録する。起動用キャッシュの本数を 500・1,500・3,000 で比べる | P24。P1。誤った消去が 0 件 | メモリ: キャンバスをペン 1 枚・マーカー 1 枚に減らし、待機のリージョンを無くす。起動: `frame.png` にペンのインクも焼き込み、空のキャンバスで書き始めて、既存のインクは後から入れる | M1 の途中 | A | 0.5 |
| S11 | システムの SQLite で FTS5 が使えるか、バイグラムの検索速度 | 試作 | 使えて、P19 を満たす | SQLite の amalgamation を同梱する | M5 の前 | C | 0.25 |
| S12 | `renderGroupID` でマーカーの重なりが濃くならないか | 試作 | 同じ行のマーカーの重なりが均一 | 重なった部分を、1 本のストロークにまとめ直す | M4 の前 | A | 0.25 |
| S13 | Kindle のスクリーンショットの照合の精度 | 実際のスクリーンショット 20 枚 | 図と本文の照合で、適合率 90% 以上 | 照合のチップを出さず、画像のまま貼る | M4 の前 | D | 0.25 |
| S14 | ロック中の拾い（Control Center のコントロール、App Intent） | 実機 | 再生中にロック画面から拾える | 通知のアクション「拾う」 | M2 の前 | B | 0.25 |

**時期の決め方**（版 3.2。レビュー F-18）

| 時期 | スパイク | そこに置く理由 | A | B | C | D | 計 |
|---|---|---|---|---|---|---|---|
| M0 | S1・S2・S3・S6・S7 | S1 は op とインクの作り方、S2 は描画の土台、S3 は正本の置き場所、S6 は組版エンジン、S7 は LLM との受け渡しの形を決める。外れると、複数のレーンが作り直しになる | 1.25 | 1.0 | — | 0.75 | 3.0 |
| M1 の途中 | S8・S10 | 仮想化したキャンバスの実物が要る。使い捨ての試作ではなく、M1 の実装で測る。だめなときの代わりは RSCanvas の中だけで済み、形式もインターフェースも変わらない | 0.75 | — | — | — | 0.75 |
| M2 の前 | S5・S9・S14 | 聞く・拾う・問うで初めて使う | — | 0.75 | — | — | 0.75 |
| M4 の前 | S12・S13 | マーカーの重なりの見え方と、スクリーンショットの照合。縦串には要らない | 0.25 | — | — | 0.25 | 0.5 |
| M5 の前 | S4・S11 | 検索で初めて使う | 0.25 | — | 0.25 | — | 0.5 |
| **計** | 14 件 | | 2.5 | 1.75 | 0.25 | 1.0 | **5.5** |

- **M0 のレーン A**: 版 3.1 の 3.25 エージェント日（稼働率 0.8 で約 4.1 日。12/29 に始めても 1/2 まで M1 に入れない）から、1.25（約 1.6 日）に減る。
- **S10 を後ろに置く危険**: メモリ（P24）とコールド起動（P1）の答えが M1 の途中まで出ない。そこで M1 では、章リージョン単位の仮想化と起動用キャッシュを最初に作り、動いた時点ですぐ S10 を行う。
- **スパイクが不合格だったとき**: その日のうちに「だめなときの代わり」へ切り替え、§12.5 の見積もりを直す。

### 12.3 マイルストーン

12/28 を D0、12/29 を D1 とする。日付は、§12.5 のレーンごとの工数を稼働率 0.8 で割り、いちばん遅いレーンに合わせたものである（見積もりの中央値での計算。実績ではない）。着工が 1 日遅れれば、すべて 1 日ずつ後ろにずれる。

版 3.1 までの日程表は、M7 までを D7（1/4）に収めていて、「1/4 には縦串も終わらない」という §12.5 の計算と食い違っていた。版 3.2 では、2 つを同じ計算から作り直した。
- **第 1 期（D1〜D11、12/29〜1/8）**: 縦串（M0〜M3）を通す。
- **第 2 期（D8〜D21、1/5〜1/18）**: M4〜M7。手の空いたレーンから順に入る。
- **1/4（D7。もともとの期間の終わり）の姿**: 縦串はまだ通らない。M0 は終わり、M1（書ける・残る・届く）は残り約 1 日。聞く・拾う・問うの画面と LLM の部分はできているが、シートへの組み込みが残る。機能を落とさずに 1/4 に縦串を間に合わせる方法は、レーンを増やすことだけである（U-20）。
- **U-20 の決定との関係**: ここと下の表の日付は、4 レーンで計算したものである。Mac レーンを 1 つ追加した 5 レーンの見立ては、縦串 1/5 頃・全体 1/11 頃（§12.5）。足すレーンの持ち分と、マイルストーンごとの日付は、まだ割り直していない。

| M | 日 | 内容 | 出口の確認（実機で） | 署名・実機の予定 |
|---|---|---|---|---|
| M0 準備とスパイク | D1〜D2（12/29〜12/30。準備は D0 から） | Mac（Apple silicon、macOS 26.6 以降、Xcode 27.2）、ADP の申し込み、iPad の Developer Mode、「この iPad」の `ReadingSheet/`、MACBOOK-12 の Samba `/srv/data/books`、ノート用 GitHub private リポジトリ、API キー、リポジトリの骨組み（SPM パッケージ、Linux のビルド）。S1・S2・S3・S6・S7（§12.2）。C は待たずに RSFormat から始める。U-5・6・7・12・13・14・22 の判断 | 空のアプリが iPad で起動する（署名が通る）。5 件のスパイクの結果がそろい、代わりの案に切り替えるかが決まる | 初めての実機インストール。ADP が未承認なら無料チームで始める（7 日で失効。§12.6） |
| M1 書ける・残る・届く | D2〜D8（12/30〜1/5） | RSFormat、RSStore（ジャーナルと、Vault への移し替え。§4.20）、RSGit、RSCanvas の基本（5 層のステージ、章リージョン単位の仮想化、ペン・マーカー・消しゴム・投げ縄）、起動用キャッシュと合流（§4.16）、永続する undo、RKBooks の検証と取り込み、RKSheet、EntryPolicy。途中で S10・S8 | 書く → 強制終了 → 1.0 秒以内に書ける（P1・P23a）。Vault が使えなくても書けて、後から移る（P23b・V-9）。再起動後の undo（P14）。試しの配送からシートが自動でできる（P4）。S10・S8 の結果が出て、キャンバスの枚数と起動用キャッシュの大きさが決まる。Windows で ops が見える（V-1） | 毎日のビルド |
| M2 聞く・拾う・問う | D3〜D10（12/31〜1/7） | 始めに S5・S9・S14。RKListen（端末内 TTS の書き出し、プレーヤー、キュー、図トレイ、章末）、拾い帯、STT、RSLLM（ストリーム、キャッシュ、予算、ログ）、問答カードの差し込み | 聞き終わり → 0.5 秒以内（P3）。拾う 1 タップ（P11）。実際の章で問い、答えがシートに固定される（P12 を実測）。オフラインの待ち行列（V-6） | 毎日のビルド。ロック中の再生（V-4） |
| M3 初版を作る | D7〜D11（1/4〜1/8） | 組版エンジンの基本のブロック（title / h / p / lead / formula / fig / keep / space、囲み、ルビ）、清書のジョブ、検証、プレビュー、採用、付け替え、版の履歴 | 実際の本（3 章以上）で 1 周目 →「初版を作る」が通る。手書きと問答が失われない（不変条件の検査）。P22。**ここで縦串が通る** | 毎日のビルド |
| M4 書く機能一式 | D11〜D16（1/8〜1/13） | 始めに S12・S13。§5.9 の全機能、ズームの停止点、ミニマップ、意味ズーム、読む幅で開く、余白を開く、ズームウィンドウ | §9 の「持ってくる」の書く機能をすべて実機で示せる。P5〜P10、P15〜P17 | 240fps の撮影（ユーザー） |
| M5 PDF・検索・書き出し・Windows | D8〜D16（1/5〜1/13） | 始めに S4・S11（S4 は、A が M4 に入る前に済ませる）。RSPDF、RSSearch（FTS5 と手書き）、RSExport（ベクタ PDF、PNG、view/）、notectl | P18〜P21、P27。Windows で view/ を読み、notectl で書いた op が iPad に出る（V-1） | 毎日のビルド |
| M6 型・赤ペン・マインドマップ・音声解説 | D9〜D21（1/6〜1/18） | 残りのブロック（figtable / cases / strip / pair / linked / callout / ref / steps / example / list / figslot / link）、styles の較正、初期在庫の抽出と登録、型にする、一覧と適用、赤ペン（印の分類、ジョブ、ケース、提案）、マインドマップ、音声解説 | C01〜C20 の見本を実物と並べ、ユーザーが承認する（styles の確定）。型にするが 3 操作（P28）。赤ペン → 改訂の提案 → 承認 → 次の清書に効く、の一巡 | 毎日のビルド |
| M7 性能の関門と仕上げ | D18〜D21（1/15〜1/18） | P1〜P34 の測定と修正（M5 までの分から先に測り、M6 の分は最後に測る）。満たさない項目は数値と理由を示して承認を求める。署名の期限の記録とリマインダー。ADP なら TestFlight に上げる。実際の本 1 冊で受け入れ | §10 の関門。ユーザーの受け入れ | 証明書とプロファイルの期限を記録する。TestFlight からのインストールに切り替える |

ワークフロー層（§15、6.25 エージェント日）の配分（§15.11）: 縦串分 2.75 は M1〜M3 に含む（RKFlow の判定の本体の縦串分、運び方の配線、結論オブジェクトの表示、初期在庫データ）。残りは M6（パターンの差し替え・改訂まわり）と M7（仕上げ）に配分する。

### 12.4 レーンと依存関係

| レーン | 環境 | 担当 |
|---|---|---|
| A | Mac ＋ 実機 | アプリの骨組みと状態機械、RSCanvas、RSObjects、書く機能一式、運び方の配線、性能の関門、スパイク S1・S2・S4・S8・S10・S12 |
| B | Mac ＋ 実機（A と交代で使う） | RKTypeset のレイアウト（Core Text）、清書の画面とプレビュー、RSSpeech と RKListen（画面を含む）、問いの画面、RSStore と RSGit の iOS 側（ファイル協調、アプリ内 git）、RSPDF、RSExport、RKExtras、型と赤ペンの画面（§7.3 の登録／まとめて登録の段を含む。U-33）、スパイク S3（iPad 側）・S5・S6・S9・S14 |
| C | Linux（ユーザー側のパイプラインにある Linux。この設計セッションの VM ではない） | RSFormat、RSStore（ジャーナル、移し替えの判断と再開、キャッシュ。協調以外）、RKSheet、RKTypeset の DSL と検証、RKBible、RSSearch の索引ロジック、RKFlow の判定の本体、スキーマ、スパイク S11 |
| D | Windows（Pro 3）・Linux（どちらもユーザー側の環境とパイプライン。この設計セッションの VM ではない） | kocr の deliver、RKBooks、RSLLM、notectl、プロンプトとスキル文書、ゴールデンセットと評価の仕組み、初期在庫の抽出、較正の材料、ベンチの材料、スパイク S3（Windows 側）・S7・S13（照合の実機分は B に頼む） |

- **版 3.1 から移したもの**: RSSpeech・RKListen・問いの画面と S5・S9・S14 を A から B へ、RSLLM・RKBooks と S7・S13 を C から D へ。縦串の中での A の持ち分は 12.75 から 8.5 に下がる（§12.5）。S3 の iPad 側は、版 3.1 では Mac も実機も無い C と D だけに割り当てられていて実行できなかったので、B に置いた。
- **依存**:
  - M1 は C の RSFormat と RSStore を待つ → C は D1 に RSFormat から始め、A は §3.4 の仮の実装で進める。配送の確認は D の deliver を待つ → D は既存の起こしの成果から、試しの配送を先に作る。
  - M2 は D の RSLLM（D6 頃まで）を待つ → B は音声と再生を先に作り、問いの画面はその後にする。問答カードをシートに置くところは A の RSObjects を待つ。
  - M3 は B のレイアウトの基本と、C の DSL と検証を待つ → B は §4.9 の形に沿って手で書いた見本の DSL で先に組み、C の検証ができたらつなぐ。
- **実機の使い方**: 実機に載せる測定は A と B で同時に行わない。M0 では S3（同期の待ち時間が長い）を先に仕掛け、その間に S1・S2 の試作を作り、S1 → S2 の順に測る。S6 は Mac の上でほぼ済むので、実機では速度だけを測る。毎日の終わりのビルドの確認は A がまとめて行う。

### 12.5 作業の見積もり（WBS）

1 エージェント日 = AI エージェントが §3.4 のインターフェースに沿って実装し、テストまで書く 1 日分。実測値ではない。M0〜M1 の実績で見直す。

**モジュール別**（縦串 = M0〜M3、残り = M4〜M7）

版 3.3 で RSGit と Samba 経由の取り込みが加わったが、この表は版 3.2 時点の見積もりの基準線であり、Issue #1 の実装後の再見積もりはしていない。

| 作業 | レーン | 縦串 | 残り | 計 | 残りに回るもの |
|---|---|---|---|---|---|
| RSFormat | C | 2.5 | — | 2.5 | |
| RSStore（ジャーナルと移し替えを含む） | C 2.0、B 0.5（iOS 側） | 2.5 | — | 2.5 | |
| RKSheet | C | 1.0 | — | 1.0 | |
| RKTypeset の DSL と検証 | C | 0.5 | 0.25 | 0.75 | M6 で足すブロックの分 |
| RKBible | C | — | 1.25 | 1.25 | すべて（M6） |
| RSSearch のロジック | C | — | 0.75 | 0.75 | すべて（M5） |
| RSLLM | D | 1.75 | 0.25 | 2.0 | Batch |
| RKBooks | D | 0.75 | 0.25 | 1.0 | スクリーンショットの照合 |
| notectl | D | — | 0.75 | 0.75 | すべて（M5） |
| kocr の deliver と timing | D | 1.0 | 0.5 | 1.5 | timing（任意） |
| プロンプト・スキル・ゴールデンセット・評価 | D | 0.75 | 0.75 | 1.5 | 赤ペン・型・マインドマップ・音声解説の分 |
| 初期在庫と較正 | D | — | 1.0 | 1.0 | すべて（M6） |
| アプリの骨組み・状態機械・起動・パネル・ライブラリ・設定・初回設定 | A | 1.75 | 0.75 | 2.5 | ライブラリと設定の残り |
| RSCanvas | A | 3.0 | 2.0 | 5.0 | 図形補正、ズームの停止点、ミニマップ、余白を開くなど（M4） |
| RSObjects | A | 1.0 | 1.0 | 2.0 | テープ、リンク、録音など（M4） |
| RSSpeech と RKListen | B | 2.0 | — | 2.0 | |
| 問いの画面 | B | 1.0 | — | 1.0 | |
| レイアウトエンジン | B | 1.75 | 1.75 | 3.5 | M6 で足すブロック、mini 幅のリフロー |
| 清書のジョブ・プレビュー・採用・付け替え | B | 1.5 | — | 1.5 | |
| RSPDF | B | — | 1.5 | 1.5 | すべて（M5） |
| RSExport | B | — | 1.0 | 1.0 | すべて（M5） |
| RKExtras | B | — | 1.0 | 1.0 | すべて（M6） |
| 型と赤ペンの画面 | B | — | 1.5 | 1.5 | すべて（M6） |
| スパイク（§12.2） | A 2.5、B 1.75、C 0.25、D 1.0 | 4.5 | 1.0 | 5.5 | S4・S11・S12・S13 |
| 性能の関門と修正 | A | — | 2.0 | 2.0 | すべて（M7） |
| ワークフロー層（§15） | C 2.5、A 2.0、B 1.0、D 0.75 | 2.75（C 1.5、A 0.75、B 0.25、D 0.25） | 3.5 | 6.25 | 差し替え・改訂まわり、画面I、候補のパターン（§15.11） |
| **合計** | | **30.0** | **22.75** | **52.75** | 幅 40〜66（±25%） |

ワークフロー層の内訳: C は RKFlow の判定の本体（語彙、パターンの読み込みと検証、割り当ての解決、実行と op）、A は運び方の配線（事象の発行と操作の登録）と運び方のシート、B は画面I と結論オブジェクトの表示、D は初期在庫 WS1〜WS7 のデータと、conclude・flow_edit のプロンプトとゴールデンセット。

**レーン別**（日は、工数の累計 ÷ 稼働率 0.8 を切り上げたもの。D1 = 12/29）

| レーン | M0 | M1 | M2 | M3 | 縦串の計 | 縦串の分が終わる日 | 残り | 合計 | 終わる日 |
|---|---|---|---|---|---|---|---|---|---|
| A（Mac ＋ 実機） | 1.25 | 5.0 | 1.75 | 0.5 | 8.5 | D11（1/8） | 7.5 | 16.0 | D20（1/17）。最後の測定は B の M6 を待つので D21 |
| B（Mac ＋ 実機） | 1.0 | 0.5 | 4.0 | 3.25 | 8.75 | D11（1/8） | 7.5 | 16.25 | D21（1/18） |
| C（Linux） | — | 6.0 | 0.5 | 1.0 | 7.5 | D10（1/7） | 3.5 | 11.0 | D14（1/11） |
| D（Windows・Linux） | 0.75 | 1.75 | 2.25 | 0.5 | 5.25 | D7（1/4） | 4.25 | 9.5 | D12（1/9） |
| **計** | 3.0 | 13.25 | 8.5 | 5.25 | **30.0** | | **22.75** | **52.75** | |

- **期間内の容量**: 4 レーン × 7 日 × 稼働率 0.8 ≈ 22 エージェント日。見積もりの約 4 割にあたり、縦串の 30.0 にも届かない。
- **見込み**: 縦串が通るのは **1/8 頃**（幅 1/6〜1/11）。全体が終わるのは **1/18 頃**（幅 1/13〜1/23）で、もともとの期間から約 14 日（幅 9〜19 日）延びる。幅は、見積もりを ±25% 動かしたときのもの。
- **律速は Mac のレーン**: 縦串のうち 17.25、全体のうち 32.25 が A と B の分で、Linux では進められない。C と D は先に終わるが、Mac の仕事は引き取れない。空いた時間は、M5・M6 の自分の分を前倒しするのに使う。
- **レーンを増やしたとき**（仕事がレーンの間で均等に割れるとした計算。実機の順番待ちは入れていない）:

| 構成 | 縦串が通る日 | 全体が終わる日 |
|---|---|---|
| 4 レーン（Mac 2、Linux など 2） | D11（1/8） | D21（1/18） |
| 5 レーン（Mac 3、Linux など 2） | D8（1/5） | D14（1/11） |
| 6 レーン（Mac 3、Linux など 3） | D8（1/5） | D14（1/11） |
| 7 レーン（Mac 4、Linux など 3） | D6（1/3） | D11（1/8） |

- **この日程に入れていないもの**: 実機の順番待ち、人の確認待ち、レーンの間の手待ち。どれも遅れる側に働く。レビューの F-19（実機を使うレーンに係数を掛ける）と F-20（レイアウトエンジン・RSCanvas・RSPDF の見積もりが小さい）はこの版の対象外で、見積もりの値には反映していない。D7 に実績と比べて引き直す（§12.6）。
- **版 3.1 の増分**（設計者の見積もり）: 章リージョン単位の仮想化、マーカーとペンの 2 枚のキャンバス、起動用キャッシュで RSCanvas に ＋1.0。S1 と S10 の測定項目の追加で ＋0.5。
- **版 3.2 の増分**（同じく見積もり）: ジャーナルと、移し替えの判断・再開・照合で RSStore に ＋0.5。S3 の測定項目の追加で ＋0.25。どちらも縦串に入る。
- **扱い**: 黙って落とさない。期間を延ばし、上の表の 5 レーン（Mac 3）で進める（2026-12-29 に決定。U-20）。

### 12.6 署名と実機確認の予定

| 時点 | すること |
|---|---|
| D0 | ADP に申し込む（承認までの時間は【要確認】）。無料チームでもビルドできるようにしておく（この設計はクラウド系の capability を使わない。§4.20） |
| D1 | 初めての実機インストール。Developer Mode の確認。スパイクの実機分 |
| D2 以降の毎日 | 1 日の終わりにビルドを入れ、動くようになった分を確かめる。マイルストーンが終わる日（§12.3）には、その出口の確認を行う |
| D7（1/4） | もともとの期間の終わり。実績を §12.5 と比べて見積もりと日程を引き直し、U-20 で決めた 5 レーンの見立て（縦串 1/5 頃・全体 1/11 頃）と比べる。ADP が未承認なら、下の再署名の準備をする |
| M7（D21、1/18 頃） | 証明書とプロファイルの期限を `_system/devices/<device_id>.json` に記録し、30 日前と 7 日前のリマインダーを置く。ADP なら TestFlight に上げ、以後は TestFlight から入れる（日常で Mac を使わない） |
| 無料チームのまま D7 を越える場合 | 7 日目（12/29 に署名したなら 1/5）までに Mac で再署名し、上書きで入れ直す。M7 まで続くなら、その後も 7 日ごとに行う。上書きなので、見えるフォルダの正本と `.git` も、端末内のまだ移していないジャーナルも失われない（§14.4） |

---

## 13. 未決事項と推奨案

各項目に、論点・推奨案と根拠・決めない場合の既定を示す。BRIEF L29・L40 が求める「同期方式」と「正本形式の詳細」は U-1 と U-2。

| ID | 論点 | 推奨案と根拠 | 決めない場合の既定 |
|---|---|---|---|
| U-1 | **同期方式と正本の置き場所** | **再決定済み**（2027-01-01、Issue #1、ユーザー）。旧決定の iCloud Drive の通常フォルダは置き換えた。本の正本は MACBOOK-12 の Samba ライブラリ `/srv/data/books` とし、iPad アプリは Files／フォルダピッカーとセキュリティスコープ付きブックマークで読む。取り込みとシート変換は iPad アプリ内で行い、本文と図は端末内へ写し、音声とページ画像は配送フォルダに残す。ノートの正本は iPad 上のサンドボックス外の見えるフォルダとし、履歴・バックアップ・Windows との受け渡しはアプリ自身が回す git（GitHub private リポジトリ、トークンは Keychain）とする。commit は書き込みの切れ目に行い、push はオンラインのときに行う。オフラインでは commit を残して再試行し、`.jsonl` の競合は op id で重複を除く | —（閉じた） |
| U-2 | **正本形式の細部**。(a) 操作ログを JSON Lines にするか CBOR にするか。(b) インクを CBOR＋float16 にするか JSON にするか。(c) セグメントの分け方と、いつチェックポイントを作るか。(d) 版を不変ファイルにするか。(e) view/ をいつ作り直すか | (a) JSON Lines（読めること、Python で扱えることを優先。容量は問題にならない）。(b) CBOR＋float16（JSON だと 3〜4 倍になる。RFC で定義された標準形式）。(c) デバイス×起動回ごとに分け、1MB を超えたらそこで区切る（§4.20。1MB は S3 で見直す）。シートのセグメントが 500 を超えるか op が 20 万を超えたら、再生を速くするチェックポイントを `snapshots/` に作る。ログは畳まず、消さない（無制限の undo のため。§4.16）。(d) 不変にする（消さない原則と復元のため）。(e) 変更から 30 秒後と、アプリが裏に回るとき | 推奨のとおり |
| U-3 | シートの幅 | 595pt（A4 の幅）を既定にする。PDF と Windows での閲覧で、塾プリント並みの密度を保てる。mini を優先した 480pt は版ごとに選べる（§5.1.4） | 595pt |
| U-4 | 聞くときの音源 | 端末内 TTS で章の音声を先に作る（kocr の変更が要らない。キューが正確）。kocr の音声と timing は、あれば使う（timing を出すのは kocr 側の変更。U-16） | 端末内 TTS |
| U-5 | モデル・effort・予備のモデル | すべての役割で Fable 5.2、effort は high（既定値）。Opus 5.5 への切り替えは障害時だけで、カードに表示する。格下げと effort の引き下げは、ゴールデンセットで実測して承認を得た後（topic L16）。S7 で問いの最初のトークンまでの時間が P12c を満たさなければ、遅延を受け入れるか、問いだけ effort を下げるかを、数値を見て決めてもらう | 推奨のとおり（遅延は受け入れる） |
| U-6 | 予算の上限 | **値の確定は見送り**（2026-12-29、ユーザー）。後に挙げる提案値は採用しない。ユーザー見解: 上限自体が要るのか疑問（コメントは「いらないのでは」。per_ask のカードは承認されたが、コメントは「そんな上限いるのか」）。実 API 運用を見てから再判断する。それまで、コードのガード機構と現行のデフォルト値は変更しない。元の提案: per_ask $0.50、per_region_job $3、per_sheet_job $15、per_day $20、per_book $60、per_month $150。超えたら確認する（止めはしない）。版 3.0 の per_job $3 と per_day $10 では、12 章の初版（通常 $12、Batch $6）がいつも上限を超え、初版を自動にする WS4 が一度も自動で動かなかったので、章ごととシート全体に分けて上げた。§6.10 の見込み（1 冊 約 $49）に余裕を持たせた値 | 現行のデフォルト値とガード機構のまま（未決として残す） |
| U-7 | 支払いの経路 | API 直結。支払いはプリペイドか、Max／Ultra の API クレジット（月 $100／$200。Claude Code には使えない）。agent_session は任意で、一括の清書だけに使う | API 直結・プリペイド |
| U-8 | 問いの音声を残すか | 残さない（書き起こしだけ）。容量と、声をノートの git リポジトリに置くことを避けるため | 残さない |
| U-9 | 書き味の調整の差（PencilKit は手ぶれ補正・筆圧カーブ・ペン先の鋭さを公開していない） | PencilKit の書き味を受け入れる（ユーザーが「妥協っていうほどでもない」と判断済み。topic L34）。独自のインクエンジンは作らない（topic L34）。書き終えた後の補正は、要望が出たら試す | 受け入れる |
| U-10 | Goodnotes の判断保留の機能: 学習セット、プレゼンテーションモード | 判断保留（§9 と同じ）。落とす候補と考える理由は §9 の表のとおり（学習セットは行為との対応が弱い。プレゼンテーションモードは、個人の読書ノートの行為に「人に見せる」が無い）。ただし「落とす」は BRIEF L23 の 4 つだけと決まっているので、落とすかはユーザーが決める。判断されるまでは「持ってくる」扱いとする（網羅が既定） | 持ってくる（M7 の後に作る。網羅が既定） |
| U-11 | スクリーンショットを本の図や本文に置き換えるか | 自動では置き換えず、チップで提案する（1 タップ）。誤った照合で貼ったものが変わるのを避けるため | チップで提案 |
| U-12 | ビルド環境（Mac） | Apple silicon の Mac、macOS Tahoe 26.6 以降、Xcode 27 が必須。手元に無ければ、Mac を用意するか、クラウドの Mac を借りる | — （必須の前提。無いと始められない） |
| U-13 | Apple Developer Program | 加入する（年 99 USD）。無料チームでは 7 日ごとの再署名が要り、TestFlight も使えない。日常で Mac に依存しないためにも加入を推奨する | 無料チームで始め、7 日ごとに再署名する |
| U-14 | iPad mini の世代と Pencil の種類 | 性能の下限機を決めるのに要る。第 6 世代（A15）なら Pencil（第 2 世代）、A17 Pro 以降なら Pencil Pro。USB-C の Pencil は筆圧が無いので勧めない | 手元の機種で測り、A15 での余裕は「未確認」と記録する |
| U-15 | 外部ライブラリの採用 | 数式の描画に SwiftMath（MIT）を使う。手書きの日本語認識が S4 で使えなかった場合の ML Kit Digital Ink（外部 SDK）は採らず、LLM の文字起こしで代える（依存を増やさない） | SwiftMath は使う。ML Kit は使わない |
| U-16 | kocr 側の変更と配送の経路 | deliver の段を足し、Pro 3 から MACBOOK-12 の Samba `/srv/data/books` へ直接配送する（v3 の未決 4 にも答えられる）。timing・ページ画像・フィードバックの取り込みは任意 | deliver の段と Samba への配送 |
| U-17 | 型が増え、要約が 2 万トークンを超えたときの渡し方 | そのときに、条件の付け方を見直すか、上位だけを渡すかを決める（今は全件を渡す） | 全件を渡す |
| U-18 | 清書を自動で走らせるか | チップで提案し、ユーザーが起こす（費用が見えないまま使われることを避ける） | チップで提案 |
| U-19 | 外部に送るデータの範囲 | §6.12 のとおり（音声は送らない。本の抜粋・図・問い・手書きの画像は送る）。提供者の規約（学習への利用、保持期間）を確かめてから確定する。v3 の未決 6 と合わせて決める | §6.12 のとおり |
| U-20 | 見積もり（約 53 エージェント日。52.75、幅 40〜66。ワークフロー層の 6.25 を含む。§12.5）が期間内の容量（約 22）を超える。縦串（M0〜M3）までの 30.0 も容量を超える | **決定**（2026-12-29、ユーザーが承認）: 期間を延ばし、Mac レーンを 1 つ追加する進め方にする（後の (a) と、(b) の 5 レーンの併用）。見立ては縦串 1/5 頃・全体 1/11 頃。元の選択肢: (a) 期間を延ばす（4 レーンのままなら、縦串が 1/8 頃、全体が 1/18 頃。もともとの期間から約 14 日、幅 9〜19 日の延び）、(b) レーンを増やす。律速は Mac のレーンなので、Linux のレーンだけを増やしても早まらない。Mac のレーンを 1 つ足して 5 レーンにすると縦串は 1/5 頃、全体は 1/11 頃。Mac のレーンを 2 つと Linux のレーンを 1 つ足して 7 レーンにすると、計算の上では縦串が 1/4 までに入るが、4 つの Mac レーンが 1 台の実機を分け合うので、当てにしない方がよい（計算は §12.5）、(c) §12.3 の順番のまま、1/4 以降も続ける、(d) 落とす（ユーザーだけが決める）。推奨は (a) と、(b) の 5 レーンの併用 | —（閉じた） |
| U-21 | 将来の拡張候補（今は設計しない。A2） | 仕事用の手書き、本に結び付かない汎用のキャンバス、ほかの端末との役割分担。どれも継ぎ目（§3.2）から広げられる | 設計しない |
| U-22 | アプリ名と Bundle ID | 仮称「ReadingSheet」、Bundle ID は `<逆ドメイン>.readingsheet` | 仮称のまま |
| U-23 | ADDENDUM-8〜10 の反映 | **反映済み**（版 3.0 で閉じた）。ADDENDUM-8〜10 は本版ですべて反映した。反映した箇所は冒頭の「版 2.0 からの変更」に挙げたとおり（§0.2 の読了証跡、実装する場所の線引き、§15 のワークフロー層、§1〜§13 の関連箇所） | —（閉じた） |
| U-24 | 1 周目の運び方の既定（章ごとに止まって書くか、全章を通して聞いてから書き始めるか） | どちらもユーザーの発言に根拠がある（章ごと: topic L29、通し聞き: topic L33）。既定は今の設計の流れ（章ごとに止まる。§5.4 B）である WS1 とし、通し聞きの WS2 は候補として初期在庫に置き、1 回の差し替えで試せるようにする（§15.3.1・§15.5） | WS1（候補 WS2） |
| U-25 | 会話の結論の置き方（自動で仮置きするか、確かめてから置くか） | 自動で仮置きする WS5 を既定にする（手数 0。戻すのは 1 手、場所を変えるのは 2 手。§15.3.3）。置く前に確かめる WS6（薄い表示のまま「置く」「やめる」のチップを付ける）は候補として初期在庫に置く（§15.3.3・§15.5） | WS5（候補 WS6） |
| U-26 | 改訂したワークフローパターンを進行中の周回へ入れるか | ノンモーダルのチップで提示し、押せば次の区切りで乗り換える。放っておけば次の周回から新しい版を使う（割り当てが `latest` の場合）。黙って差し替えることはしない（§15.4） | 推奨のとおり |
| U-27 | 初期在庫の【新規提案】ステップの扱い | ステップの出所の印で区別して表示し、1 手で止められるようにする（§15.5） | 推奨のとおり |
| U-28 | ペンの破線・点線の作り方（PencilKit のインクに線種の属性が無い） | **解決済み**（2026-12-29、ユーザーの決定）。「持たない」案は却下され、決定の文言は「**pencilkitでできる範囲内でいい。でもサボってはいけない**」。**採用した方式**: 線は 1 本のまま、inkc に `ink.dash`（区切り方）を持たせ、見せるときに `PKStroke.mask` で描く所だけを切り抜く（§4.6）。書き出しは同じ区切り方からベクタの形を作る。以前の推奨（短いストロークに分け、`ink.tag` の `shape` に元の線を残す）は採らなかった。1 本の線が数十本に増え、選択・消しゴム・undo・差分の検出のすべてに、まとめ直す仕組みが要るため。**残る制約**: (a) 書いている間は実線で見える。`PKInkingTool` が持つのは種類・色・太さ・角度だけで、`PKTool` を自作の型で実装することは公式に禁じられているので、PencilKit の範囲では変えられない。(b) `mask` での見え方と速さは実機で確かめる（S1 (c)）。だめなときも、変わるのは見せ方だけで、保存の形は変わらない。(c) 書き終えた線の線種を後から変える操作は無い。根拠と比較は Packages/NOTES-decisions-2.md | —（閉じた） |
| U-29 | レビュー F-23 の残り: (a) `_system/` と view/ に iCloud の競合コピー（「 2」の付いたファイル）ができたときの扱い、(b) 同期はバックアップの代わりにならないこと | **決定**（2026-12-29、ユーザーが承認）: 現行既定で確定。競合コピーは検出して知らせるだけで触らない。世代バックアップは取らない。シートの op ログの競合コピーを読み合わせる動き（§4.20）は、この項の対象外で変わらない。**版 3.3 追記**: iCloud を経路から外したので、この競合コピーは通常運用には出ない。誤って File Provider を選んだ場合の退避ファイルだけを防衛し、実際の履歴の衝突は git のマージで扱う（§4.20）。採らなかった案: (a) 走査の対象を `_system/` と `library/` の全体に広げる。生成物の競合コピーは捨てて作り直し、型・スキル・設定・運び方は差分を見せて選んでもらう。(b) `_system/` を、変更のあった日に 1 日 1 回まとめて写し、14 世代残す。決めていない理由: 版 3.1 で扱う範囲（インクの座標、undo、起動直後の合流）の外で、世代の数や保管の場所はユーザーの判断が要る | —（閉じた） |
| U-30 | `view/` を作り直す周期（レビュー F-12 の残り）。今は変更の 30 秒後と、裏に回るとき。ops とインクの書き込みを減らしても（§4.20）、数 MB の `sheet.pdf` を何度も置き直せば、git の履歴と push、電池の負担が残る | **決定**（2026-12-29、ユーザーが承認）: シートが変わるたびに都度再生成する。**確認の追記**（2026-12-29、ユーザー）: 「都度」の実装は現行の「変更の 30 秒後と、裏に回るとき」でよい（いったん）。文字どおり変更の瞬間に毎回、とはしない。採らなかった案: F-12 の提案に沿い、`view/` は未反映の変更があるまま裏に回るときに 1 回と、前面では 5 分以上のアイドルのときだけ作る。決めていない理由: 版 3.2 の対象（F-08・F-18）の外で、Windows から見える `view/` がどれだけ遅れてよいかはユーザーの使い方による | —（閉じた） |
| U-31 | シート ID（§4.3 の `sheet_id`）を作る UUIDv5 の名前空間「RS」の値。§4.3 は名前だけを決めていて、値が無かった（レーン C の記録の要判断 7） | **解決済み**（2026-12-29、レーン E）。`6ee32fc4-42a7-5ecc-ba10-658dbdeea3d1` を正式値とする。正本は RSFormat の定数 `RSID.namespace`。**以後は変えない**（変えると全シート ID が変わり、既存のシートと結び付かなくなる）。レーン C が仮に固定した値をそのまま採用した。実在するユーザーのシートがまだ無く、付け替えの費用がゼロのうちに確定した。値の由来は `uuid5(NAMESPACE_URL, "rs://")`。照合用の例: `b0042` の `sheet_id` は `5546a631-49d9-5c5e-b9e1-7a3b5eb6e2d5`。notectl も同じ値を使う | —（閉じた） |
| U-32 | 続きの章チップ。アプリの外で聞いた後に起動したとき、「続きの章へ」のチップを出すか（§5.4 B。レーン E の記録の要判断 1） | **決定**（2026-12-29、ユーザーが却下）: チップは出さない。現状どおり前回の場所を開く | —（閉じた） |
| U-33 | 型の登録段（§7.3）。塾プリントの初期在庫を、ユーザーが登録する段をアプリに作るか（レーン H の記録の要判断 1、`App/NOTES-fix-appcore.md` の要判断 1・2） | **決定**（2026-12-29、ユーザーが承認）: 設計どおり、登録／まとめて登録の段を作り、実装対象に加える。画面自体は iOS 側なので、Mac レーンの仕事とする（§12.4 の B）。登録するまで、初期在庫は候補（`candidate`）として Vault に置き、清書には渡さない。§12.5 の見積もりは、この決定では変えていない | —（閉じた） |

### 13.1 リスク

| ID | リスク | 兆候 | 手当て |
|---|---|---|---|
| R1 | PencilKit の iOS 27 の API が想定と違う（ID の指定、選択の同期） | S1 の不合格 | ハッシュによる同一性判定に切り替える（§12.2） |
| R2 | 5 層の重ね合わせで、ずれや性能の低下が起きる | S2・S8 の不合格 | スクロールとズームの間だけ、キャンバスを写しに切り替える。タイルの描画を軽くする |
| R3 | Samba 共有とアプリ内 git の振る舞い（共有に届かない、権限不足、配送の途中、トークン失効、push 競合、Windows 側の書き込みとの衝突） | S3・V-1・V-2・V-9 の不合格 | 書く操作はジャーナルで受け、commit はローカルで先に残すので、通信の失敗がデータと書き味に響かないようにする。Samba に届かないときは取り込み済みの本文と図だけで読み、音声とページ画像は待つ。git の競合は `.jsonl` を op id で併合し、それ以外は remote 側を残す |
| R4 | 手書きの日本語認識が使えない | S4 の不合格 | LLM の文字起こし（費用は §6.10 の transcribe） |
| R5 | STT が本の用語を誤る | S5 で誤りが多い | 語彙のヒントを増やす。問いの文をタップで直せるようにする（済み） |
| R6 | 清書の出力の妥当率が低い。スキーマがコンパイルできない | S7 | スキーマを小さくする。検証と 1 回の再試行。strict なツール呼び出しへの切り替え |
| R7 | 費用が見積もりを超える（思考トークン） | 交換ログの実費 | 予算ガードの確認。Batch の利用。格下げは実測と承認の後（U-5） |
| R8 | effort が high のままでは最初のトークンまでが遅い | S7・P12c | 数値を示して U-5 で判断 |
| R9 | 期間の超過 | §12.5 | U-20 |
| R10 | ADP の承認の遅れ。無料チームの 7 日の期限が休み明けに切れる | D0 の申し込みの状況 | 無料チームで始め、期限を記録して 1/5 までに再署名する |
| R11 | kocr の deliver が間に合わない | M1 の試しの配送 | 既存の起こしの成果から、手で配送物を作る（notectl に変換コマンドを用意する） |
| R12 | 4GB の mini で大きなシートのメモリが足りない | S10・P24 | 章リージョン単位の仮想化は標準の構成にした（§3.6）。それでも足りなければ、キャンバスを 2 枚に減らし、待機のリージョンを無くし、写しのタイルのキャッシュに上限を置く |
| R13 | Mac と実機のレーン（A・B）が律速になり、実機の順番待ちや人の確認待ちで、さらに遅れる | M0 が D2 に終わらない。1 日の終わりに、実機待ちの測定が 2 件以上残る | 実機の測定を S1・S3 と出口の確認に絞って並べ直す。Mac のレーンを足す（U-20）。D7 に実績で日程を引き直す |

---

## 14. 前提条件

### 14.1 端末と OS

- iPad mini 第 6 世代（A15、4GB）以降。iPadOS 27 以降（iOS 27 の PencilKit の API を使うので、配布の最低バージョンも iPadOS 27 にする）。iPadOS 27 は 2026-09-14 に公開され、mini は第 6 世代・A17 Pro・A20 Pro（2026-11）が対応する。
- Apple Pencil: 第 6 世代なら Pencil（第 2 世代）、A17 Pro 以降なら Pencil Pro。USB-C の Pencil は筆圧が無いので勧めない。
- Apple Intelligence（A17 Pro 以降が必要）には依存しない。

### 14.2 ビルドの環境

- Apple silicon の Mac、macOS Tahoe 26.6 以降、Xcode 27（27.2 が 2026-10-29 に公開）。Xcode 27 が Apple silicon だけに対応するという情報は第三者の記事によるもので、Apple の要件ページでは確かめていない【要確認】。
- Xcode Cloud（ADP の加入者は月 25 時間まで含まれる）を使えば、ビルドと TestFlight への配布を自動にできる。ただし、プロジェクトの最初の設定には Xcode（Mac）が要る。
- Linux（Swift ツールチェーン）: Foundation だけに依存するパッケージのビルドとテスト（§3.3、§12.4）。ユーザー側のパイプラインにある Linux であり、この設計セッションの VM ではない。
- Windows（Pro 3）: kocr、notectl（Python 3.13 と uv は導入済み。topic L52）、git、GitHub へ送るための資格情報。MACBOOK-12 の Samba `/srv/data/books` への書き込み（U-16）。

### 14.3 署名と Apple Developer Program

| 項目 | 有料（ADP） | 無料（個人チーム） |
|---|---|---|
| 費用 | 年 99 USD（日本では税込 ¥12,980 との第三者の報告【要確認】） | 0 |
| 開発用の署名の有効期間 | 証明書もプロファイルも約 1 年 | 7 日 |
| TestFlight | 使える（ビルドは 90 日で失効） | 使えない |
| Xcode Cloud | 月 25 時間まで含まれる | 使えない |
| クラウド系の capability | この設計では使わない | この設計では使わない |
| 制限 | — | 1 台に入れられるアプリは 3 つまで、App ID は 7 日で 10 個まで【要確認】 |
| 実機での実行 | 開発用ビルドには Developer Mode が要る | 同じ |

### 14.4 証明書の期限と再署名の運用

1. **期限を記録する**: M7 で、証明書・プロファイル・TestFlight のビルドの期限を `_system/devices/<device_id>.json` に書き、カレンダーに 30 日前と 7 日前のリマインダーを置く。アプリは設定画面と起動時のバナー（期限の 14 日前から）で知らせる。
2. **ADP の場合（推奨）**:
   - TestFlight で入れる。ビルドは 90 日で失効するので、Xcode Cloud に月 1 回の定期ビルドを置き、新しいビルドを自動で TestFlight に上げる（日常で Mac を使わない）。
   - 開発用の証明書は年に 1 回、Xcode の自動署名で更新する。
   - ADP の更新も年に 1 回。会員が切れると TestFlight と開発用の署名が使えなくなる【要確認】。
3. **無料チームの場合**: 7 日ごとに Mac につないで Xcode からビルドし直して入れる。
4. **データへの影響**: 正本は iPad 上の見えるフォルダの Vault にあり、その `.git` が履歴を持つ。まだ移していない分だけが端末内のジャーナルにある（§4.20）。同じ Bundle ID で上書きして入れ直せば、ジャーナルもキャッシュも残る。アプリを**削除してから**入れ直すとジャーナルは消えるので、その前に、設定の「保存場所」で残りが 0 であることを確かめる。
5. **署名が切れてアプリが起動しないとき**: Vault に移し終えた分は、Windows の view/ と notectl で読み書きできる（読書は止まるが、データは使える）。移し残しがあれば、署名し直して上書きで入れた後の起動で移される。アプリは削除しない。

### 14.5 保守のコスト

| 種類 | 内容 | 目安 |
|---|---|---|
| お金 | ADP | 年 99 USD |
| お金 | LLM の API | 1 冊 約 $49（Fable 5.2。§6.10）。Max／Ultra の API クレジットで賄える範囲がある |
| 時間 | iPadOS の年 1 回の大きな更新（9 月）: ビルドし直し、PencilKit の API の変化を確かめ、性能を測り直す | 年 1〜3 日 |
| 時間 | Xcode の更新、証明書の更新、ADP の更新 | 年 0.5 日 |
| 時間 | TestFlight のビルドの更新（90 日ごと。Xcode Cloud で自動にすれば手間はほぼ無い） | ほぼ 0 |
| 時間 | モデルが更新されたとき、ゴールデンセットで清書と問いの品質を確かめる。プロンプトとスキル文書を直す | 更新ごとに 0.5〜1 日 |
| 時間 | kocr の deliver の保守（kocr の形式が変わったとき） | 変更ごとに 0.5 日 |

### 14.6 個人ビルドの制約

- App Store には出さない。自分の端末で使う前提である。
- Saber（GPLv3）は参考資料として読んだだけで、コードは写していない（§0.7）。したがって GPL の義務は生じない。

### 14.7 この設計書の範囲

この文書は設計の成果物である。実装・ビルド・署名・実機での確認は、ユーザーの環境（§14.2）で、§12 の計画に沿って行う。この設計セッションの VM 上で完結するのは本書（DESIGN.md）の作成までであり、実装は VM では行わない（ADDENDUM-8）。

---

## 15. ワークフロー層 — 読書の運び方（ADDENDUM-9・10）

この章は、読書の「運び方」を、ツール（§3〜§11 の書く・聞く・問う・組む機能）とは独立した設計対象として定める（A9 L6）。ツールの章は「何ができるか」を決める。この章は「いつ・誰が・何手でそれを行うか」と「失敗や中断のときにどうなるか」を決める。運び方の中身はデータ（ワークフローパターン）として持ち、アプリには、それを実行・支援する仕組みだけを作り込む（A10 L3）。

### 15.1 位置づけと前提

- **独立の設計対象とする理由（設計の前提）**: 「ツールだけ作ってワークフローを手作業に残すと、「準備が面倒で書き始められない」という元の問題（ユーザーがペンを使わなかった最大の理由）が再発する。」（A9 L13）。元の問題は、ユーザーの言葉では「ノートの準備めんどくて使わなかったのが大きい」（topic L31）である。したがって、運び方の自動化・半自動化はアプリの責務とし、ユーザーの手作業を前提にしない。
- **中身は固定しない**: 運び方は「やりながら」決まる（A10 L3）。ユーザー自身も、流れをまだ「バチバチにイメージできない」と述べている（topic L32）。だからコードに書くのは実行の仕組みだけにし、どの段で何をするかはパターン（データ）に書く。パターンは差し替えられ、実行中にもステップを足せ、良かった運び方は出所付きでパターンに昇格する（A10 L6〜L11）。
- **ツールとの境界**: ツールは「起きたこと」（事象）を知らせ、「できること」（操作）を公開するだけで、運び方を知らない。ワークフロー層は事象を受け、パターンに従って操作を呼ぶ。自分でインクを描いたり、版を組んだり、LLM を直接呼んだりはしない（どれもツールの操作を通す）。
- **抽象化の範囲**: 語彙（事象・操作・条件）は読書の運びに要るものだけに限る。汎用のワークフローエンジンにはしない（A2 L12）。

| 層 | 中身 | 置き場所 | 変え方 |
|---|---|---|---|
| 実行基盤（コード） | 事象・操作・条件の語彙、パターンの実行（RKFlow）、割り当ての解決、実行状態の記録、チップの出し方、安全柵 | アプリ（§15.7） | アプリの更新 |
| ワークフローパターン（データ） | 段（phase）、ステップ（いつ・何を・誰が・どの確かめ方で）、引数、出所、改訂履歴 | `_system/flows/`（§15.4） | 画面（§15.6）、声、Windows のテキストエディタ、notectl |
| 実行状態（データ） | どの本のどの周回で、どのパターンのどの版が動き、各ステップがどこまで進んだか。実行中の差し込み | シートの op（§15.4.6） | 運ぶたびに追記される |

**実行基盤が常に保証すること**（要件のマストと安全柵。パターンでは外せない）

| 保証 | 根拠 |
|---|---|
| 本が届いたら、シートを決まった場所に作る。ノートを準備する操作は無い | BRIEF L26 |
| 答えはその場でシートに固定する | BRIEF L25 |
| すべての拾い・問答・インク・版に周回を記録する | A5 L11 |
| 費用のかかる操作は予算ガードを通す。検証を通らない出力は採用しない | §6.8、§6.10 |
| 手書きと問答を消さない。自動で行った操作も undo できる | A5 L11、§4.17 |
| 型はユーザーの指名からしか生まれない。LLM は型を設計しない | A7 L3・L12、A6 L3 |
| iPad に常駐する処理を置かない | A4 L8 |
| 時間の予算（P1〜P4、P11、P12）を、どのパターンでも守る | §10 |

### 15.2 原則

1. **アプリが運ぶ**: 既定の運び方は、ユーザーが管理画面を開かなくても進む（A9 L17）。次の一手は、それが要る場面（章末、リージョンの見出し帯、周回の印）にノンモーダルのチップで出す。
2. **費用のかからないことは黙って行い、費用のかかることは 1 タップで頼む**: 画面の移動や先読みは自動で行う。LLM を呼ぶ操作は、既定ではチップで提案する（U-18）。パターンで自動にもできるが、予算ガードは外せない。
3. **実行中の周回は予測できる**: パターンの改訂は、進行中の周回を黙って変えない（§15.4.8）。
4. **出所を持つ**: パターンもステップも、誰の言葉・どの実践から来たかを持つ。要件に無いステップは【新規提案】と区別する（A6 L21 の区別を、運び方にも当てはめる）。
5. **データとして編集できる**: パターン・割り当て・実行中の差し込みは、どれも文書化された JSON と op のログで、アプリの外（Windows）からも読み書きできる（BRIEF L27）。

### 15.3 四つの運び方の設計（A9 の 1〜4）

A9 L16 の観点（発動条件、担い手、手数、失敗・中断）で設計する。ここに書く既定の流れは、§15.5 の初期在庫のパターンとしてデータで持つ。表の「手数」では、タップ・投げ縄・長押しを 1 手と数える（書くことと話すことは数えない）。

#### 15.3.1 読書の周回の運び方（聞く → 問う → 貼る → 書く）

周回の段は、1 周目＝通し（pass）、2 周目＝詰め（deepen）、3 周目以降＝再収穫（reharvest）とする（A5 L9、§2.2）。1 つの章の中の運びは「聞く → 問う → 貼る → 書く」である（A9 L7）。

| 観点 | 設計（既定の初期在庫 WS1） |
|---|---|
| 発動条件 | 1 周目: その本で最初に再生したとき（`chapter.play.started`、まだ周回が無い）に自動で始まる。章の運び: 章が始まったら（`chapter.play.started`）次の章の音声を裏で作り始め、章末の 10 秒前（`chapter.play.near_end`）にノートの場面を先に用意し、章末（`chapter.play.ended`）でノートを始める状態にする。周回の区切り: 全章を聞き終えたら（`lap.ended`）2 周目のチップ。2 周目に後ろの章から第 1 章へ戻ったら（`region.entered`）3 周目のチップ |
| 担い手 | アプリ: 周回の記録、章の音声の先読み、図キュー、章末の画面の移動（拾い帯の先頭）、図トレイ、マイクの準備、進み具合の表示。LLM: 問いへの答えだけ（`ask`）。ユーザー: 聞く・拾う・問う・貼る・書く、周回を進めるかの判断 |
| 手数 | 届いた本を聞き始める: 2（本棚のチップ → ▶）。起動したときに最新の本が開いていれば ▶ の 1。章末から書く・問うまで: 0。次の章: ▶ の 1。周回を進める: チップの 1 |
| 失敗・中断 | 章の途中でアプリが終了した → 実行状態は op にあるので、起動すると同じ章の同じ位置で待つ（▶ の 1 手で続く）。端末内 TTS の書き出しに失敗した → その場で読み上げる方式に切り替える（S9 の代わりの案）。章を飛ばした・順番を変えた → 章ごとのステップは章ごとに数えるので崩れない（進み具合は「聞いた章 / 全章」）。オフライン → 問いは待ち行列に入り（§6.9）、運びは止まらない。周回を途中でやめた → 何も失われない。最後の操作から 14 日たった周回は、本棚で「休み中」と表示するだけ |

1 周目に章ごとに止まって書くか、全章を通して聞いてから書き始めるかは、どちらもユーザーの発言に根拠がある（`read a chapter, think "what was that about again", paste a figure` topic L29 と、`listened through once (= "read once"). Right after listening he wants to start building` topic L33）。既定は今の設計の流れ（章ごとに止まる。§5.4 B）である WS1 とし、通し聞きの WS2 を 1 回の差し替えで試せるようにする（U-24）。

#### 15.3.2 シートの生成・清書（組み直し）の発動とフェーズ遷移

フェーズは 3 つの軸で持つ。

| 軸 | 状態と遷移 | 決め方 |
|---|---|---|
| 読みの段（周回の種類） | pass → deepen → reharvest（→ reharvest …） | 周回の運び方のパターンが `lap.start {kind}` で決める（§15.3.1） |
| リージョンの段 | 素材（版なし。拾い帯・カード・手書き）→ 初版（最初の版を採用した）→ 改版（2 回目以降の版を採用した） | 版の採用（`ed.adopt`）から決まる派生の状態。採用を undo すれば戻る |
| シートの段 | 下書き（どの章にも版が無い）→ 初版がそろった（全部の章リージョンに版がある）→ 育成中 | リージョンの段の集計。そろった時点で事象 `sheet.first_complete` を出す |

| 観点 | 設計（既定の初期在庫 WS3） |
|---|---|
| 発動条件 | **生成**: 配送の検証が通った（`book.delivered`）→ 実行基盤がシートを作る（パターンでは外せない。BRIEF L26）。**清書**: (1) 1 周目を聞き終えた（`lap.ended`、シートの段が下書き）→「初版を作る（全章）」（A5 L12）。下書きのまま 2 周目を聞き終えたときも、もう一度出す。(2) 版のあるリージョンで、前の版の後に拾い・問答・結論が 5 つ以上増えた → そのリージョンの見出し帯に「清書」。(3) 再収穫の周回に入った →「全体を清書」。(4) 赤ペンを書いたまま道具を戻した（`akapen.pending`）→ 見出し帯に「赤ペン n 件を反映」。(5) ユーザーはいつでも範囲を選んで「清書」できる（ツールの機能。§5.8） |
| 担い手 | アプリ: 発動の判定、見込み額、材料の収集、ジョブの実行（裏に回っても BGContinuedProcessingTask で続ける）、検証、レイアウト、プレビュー、付け替え、フェーズの更新。LLM: 印刷層の構造（`typeset`、`akapen`）。ユーザー: チップを押す、プレビューで採用する |
| 手数 | 初版・改版・全体の清書: 2（チップ → 採用）。赤ペンの反映: 2。シートの生成: 0 |
| 失敗・中断 | LLM の失敗・検証の不合格 → 1 回だけ再試行（§6.8）→ 前の版のまま、チップが「失敗しました（再試行）」に変わる。アプリが裏に回った・打ち切られた → リージョン単位で続きから（終わったリージョンはやり直さない。§6.9）。予算の超過 → 見込み額を出して確認する。オフライン → チップは残り、オンラインに戻れば送れる。採用後の不変条件の検査に失敗 → 採用を取り消す（§7.7）。プレビューを見ないまま放っておいた → 版は履歴に残り、見出し帯にチップ「プレビューを見る」が残る |

- **管理画面を既定にしない**（A9 L17）: 生成は自動で、清書の発動は、それが要る場面（周回の印・見出し帯）に出るチップで行う。版の履歴（画面F）や運び方の一覧（画面I）を開く必要は無い。
- 初版を自動で走らせる運び方（WS4。初版だけ自動で Batch に出す）も初期在庫に用意する。既定にしないのは、費用が見えないまま使われるのを避けるためである（U-18）。

#### 15.3.3 会話の結論がシートの該当箇所に落ちる流れ

答えは、聞いた瞬間に対象の直後へ固定される（BRIEF L25、§6.3）。この運び方が扱うのはその先で、何往復かした会話の**結論**を、それが本当に属するシートの場所へ落とし、次の清書で印刷層に織り込むまでの流れである。

- **スレッド**: 1 枚の問答カードと、その続きの問い（§5.6「続けて聞く」）を 1 つのスレッドとする。同じ対象への問いが 120 秒以内に続いた場合も、同じスレッドにまとめる（`qa.props.thread`）。
- **スレッドの区切り**（`thread.closed`）: 最後の答えが終わってから 90 秒、続きの問いが無く、カードも選ばれていない。または、別の対象への問いを始めた、次の章の再生を始めた、アプリが裏に回った、カードの⋯「結論を落とす」を押したか、声で「まとめて」と言った。
- **1 往復のスレッド**: 答えの 1 行目が結論である（§6.3 の書式で、1 行目に結論を一文で書く）。カードはすでに対象の直後にあるので、LLM は呼ばず、何も足さない。
- **2 往復以上、または対象が 2 つ以上のスレッド**: `conclude`（§15.8）が、結論と落とす場所の候補を返す。アプリは候補を検証して、結論オブジェクト（`concl`。§4.7）を置く。

**落とす場所の決め方**
1. アプリが候補を作る。スレッドの対象、その前後のブロック、問答に出てきた拾った用語の初出のブロック、`search_book` の上位から、最大 12 件の `{uri, kind, text}` を作る。
2. LLM は候補の中からだけ選び、理由と確度を付けて返す（候補に無い URI は検証で捨てる）。
3. 確度が 0.6 以上の第 1 候補に置く。版のあるリージョンでは、そのブロックの直後に `ed.insert {kind: obj}` で差し込む。版の無いリージョンでは、同じ出典の拾いの直後（なければ拾い帯の末尾）に置く。条件を満たさなければ、スレッドのカードの直後に置く。
4. 結論は細い 1 行（✓ 結論: …）で出し、元のスレッドのカードと相互にリンクする。トーストに「結論を〈第1章 定義〉に置きました」と出し、「見る」「戻す」「場所を変える」を付ける。
5. 次にそのリージョンを清書するとき、結論は材料として渡り（§6.7）、本文に織り込まれる（`state: woven`、`woven_into`）。織り込まれた結論は隠れるが、消えない（§7.7 の問答と同じ扱いで、§6.8 の保全の確認の対象になる）。

| 観点 | 設計（既定の初期在庫 WS5） |
|---|---|
| 発動条件 | `thread.closed`。かつ、往復が 2 以上か、対象が 2 つ以上 |
| 担い手 | アプリ: スレッドの区切りの判定、候補の作成、検証、配置、リンク、清書への受け渡し。LLM: 結論の文と場所の選択（`conclude`）。ユーザー: 何もしなくてよい。違っていれば戻すか動かす |
| 手数 | 0（自動で仮置き）。戻す: 1。場所を変える: 2（トーストの「場所を変える」→ 候補を選ぶ。またはドラッグ） |
| 失敗・中断 | オフライン・LLM の失敗 → 操作 `conclude.run` が、最後の答えの 1 行目を、スレッドのカードの直後に仮置きする（`state: provisional`、`xid` なし）。オンラインに戻ったら待ち行列が作り直し（§15.9）、ユーザーが手を入れていなければ置き換える。候補がすべて不正 → カードの直後に置く。対象のリージョンを清書している最中 → 採用が終わってから置く。会話の途中でアプリが終了した → 次に起動したとき、区切りの時間を過ぎたスレッドをまとめて処理する |

置く前に確かめる運び方（WS6）も初期在庫に用意する（U-25）。

#### 15.3.4 型の昇格（「これを型にする」）の運用

型は、ユーザーが指名したときにだけ生まれる（A7 L3）。この運び方は、指名の前後をアプリと LLM が支える部分を定める。

| 観点 | 設計（既定の初期在庫 WS7） |
|---|---|
| 発動条件 | **指名**: ユーザーが投げ縄で囲んで「型にする」を押す。または、指さしながら声で「これを型にして」と言う（問いと同じマイクで、文頭のこの言い回しを指名として扱う）。**整え**: 指名したときにオフラインだった型は、オンラインに戻った時点で待ち行列が整える（§15.9）。**改訂案**: 赤ペンのジョブが提案を出した（`proposal.created`）。**ふりかえり**【新規提案】: 周回を聞き終えた（`lap.ended`）。**条件の見直し**: 周回を聞き終えたとき、RKBible が採用率を集計し、§7.9 の規則に当たる型ごとに提案を作る |
| 担い手 | ユーザー: 指名、名前の確認、改訂案の承認か却下。アプリ: 出所の記録、骨格の決定論的な作成、保存、型の一覧への反映、統計、ふりかえりの集計。LLM: 名前・説明・適用条件の案（`nominate`）、赤ペンからの改訂案（`akapen`）。LLM が自分から型を作ることは無い |
| 手数 | 指名: 3（囲む → 型にする → 保存）。改訂案: 2（チップ → 承認）。ふりかえり: 0（見るだけ）。そこから指名するなら 2（型にする → 保存。範囲はふりかえりが選んである） |
| 失敗・中断 | オフライン → 骨格と出所だけで保存し、名前は既定の「〈章名〉の〈ブロックの種類〉」にする。整えは後で自動で行う。保存の衝突（別の端末が同じ型を直した）→ `writeSystemFile` のハッシュが一致しない → 読み直して変更を重ね、同じ項目がぶつかったときだけ確認を出す。指名を undo した → 型は `withdrawn` になる（ファイルは消さない）。改訂案のチップを放っておいた → 型タブの提案一覧に残る |

**周回のふりかえり**【新規提案。根拠: 指名の機会を見落とさないため。A7 の「良かった部分をユーザーが指名する」を、アプリが場面を用意して支える】: 周回を聞き終えたとき、周回の印にカードを 1 枚出す。中身は、その周回で使われた型と採用の数、赤ペンの入った型、「型なしで組まれ、直しなしに採用された節」の一覧で、各節に「型にする」が付く。押してもアプリが型を作るわけではない。§7.5 の指名のシートが、範囲を選んだ状態で開くだけである。

#### 15.3.5 手数のまとめ（既定の初期在庫の場合）

| 場面 | 既定の運び | 手数 |
|---|---|---|
| 本が届く → シートができる | 自動 | 0 |
| 届いた本を聞き始める | 本棚のチップ → ▶ | 2 |
| 章の聞き終わり → 書く・問う | 自動（拾い帯の先頭、図トレイ、マイク） | 0 |
| 次の周回に入る | チップ | 1 |
| 初版・改版・全体の清書 | チップ → 採用 | 2 |
| 赤ペンの反映 | チップ → 採用 | 2 |
| 会話の結論を落とす | 自動（戻すなら 1） | 0 |
| 型にする | 囲む → 型にする → 保存 | 3 |
| 型の改訂案 | チップ → 承認 | 2 |
| 運び方を差し替える | 周回の印 → 区分の「差し替える」→ パターン → 範囲 | 4 |
| 実行中にステップを足す | 周回の印 → ステップの間を長押し → ステップを選ぶ → 保存 | 4（引数を変えるなら +1） |
| 周回の運び方をパターンに残す | チップ → 保存 | 2 |

### 15.4 ワークフローパターンのデータモデル（A10）

#### 15.4.1 置き場所と形式

```
ReadingSheet/_system/flows/
├─ patterns/<flow_id>/  flow.json  revisions/<rev>.json     パターン（rs-flow/1）。flow.json は常に最新の版の写し
├─ bindings/<device_id>.jsonl                               割り当て（いつも・期間）。op の封筒（§4.5）と同じ形
├─ vocab.json                                               アプリが書き出す語彙（事象・操作・条件）とその版
└─ INDEX.md  CHANGELOG.md                                   人が読む一覧と変更履歴（生成物）
ReadingSheet/library/<書名> [<book_id>].sheet/ops/…           本と周回の割り当て、実行状態、差し込み（flow.* の op）
```

- 型（§7.4）と同じ考え方で、パターンは不変の版（`revisions/<rev>.json`）の連鎖として持つ。`flow.json` は最新の版の写しである。
- 本ごと・周回ごとの割り当てと実行状態は、その本のシートの op に書く。だから本と一緒に同期され、再生で復元でき、Windows からも読める。
- いつもの割り当てと期間の割り当ては本に属さないので、`_system/flows/bindings/` にデバイスごとのログとして書く（書き手ごとのファイルなので衝突しない。マージの規則は §4.16 と同じ）。

#### 15.4.2 flow.json（rs-flow/1）

初期在庫 WS1 の例（ステップは一部を省いた）:

```json
{"format":"rs-flow/1","id":"wf-20261229-0001","key":"WS1","slot":"lap","name":"螺旋読み（章ごとにノート）","rev":1,"status":"active",
 "requires":{"vocab":"rs-flow-vocab/1"},
 "origin":{"kind":"seed","source":"DESIGN.md §15.5","refs":["A5 L9","A9 L7","topic L29","topic L33"],
           "registered_at":"2026-12-29T09:00:00+09:00","registered_by":"ipad-3fa1c2d0"},
 "description":"章ごとに止まり、聞き終えたらすぐ拾い帯から書き・問う。全章を聞き終えたら詰めの周回へ",
 "params":{"after_chapter":"stop"},
 "phases":[{"id":"pass","lap_kind":"pass"},{"id":"deepen","lap_kind":"deepen"},{"id":"reharvest","lap_kind":"reharvest"}],
 "steps":[
  {"sid":"L1","title":"最初の再生で 1 周目を始める","actor":"app",
   "on":{"event":"chapter.play.started"},"if":{"eq":["$lap.n",0]},
   "do":[{"action":"lap.start","args":{"kind":"pass"}}],"confirm":"auto","repeat":"once",
   "origin":{"kind":"requirement","refs":["BRIEF L26"]}},
  {"sid":"L11","title":"次の章の音声を先に作る","actor":"app",
   "on":{"event":"chapter.play.started"},"if":{"ne":["$event.next_chapter_id",null]},
   "do":[{"action":"player.preload","args":{"chapter":"$event.next_chapter_id"}}],"confirm":"auto","repeat":"per_chapter",
   "origin":{"kind":"requirement","refs":["BRIEF L26"]}},
  {"sid":"L2","title":"章末の用意","actor":"app",
   "on":{"event":"chapter.play.near_end"},
   "do":[{"action":"player.set","args":{"after_chapter":"$params.after_chapter"}},
         {"action":"sheet.prefetch","args":{"rid":"$event.rid"}}],"confirm":"auto","repeat":"per_event",
   "origin":{"kind":"requirement","refs":["BRIEF L26"]}},
  {"sid":"L3","title":"聞き終わり → ノートを始める状態","actor":"app",
   "on":{"event":"chapter.play.ended"},
   "if":{"any":[{"eq":["$params.after_chapter","stop"]},{"eq":["$event.is_last",true]}]},
   "do":[{"action":"panel.set","args":{"height":"collapsed"}},
         {"action":"sheet.focus","args":{"rid":"$event.rid","at":"pick_strip"}},
         {"action":"tray.show","args":{"chapter":"$event.chapter_id"}},
         {"action":"mic.arm","args":{}}],
   "confirm":"auto","repeat":"per_chapter","origin":{"kind":"requirement","refs":["topic L29","BRIEF L26"]}},
  {"sid":"L4","title":"章を聞く","actor":"user","on":{"event":"chapter.play.started"},
   "done_on":[{"event":"chapter.play.ended","where":{"chapter_id":"$start.chapter_id"}}],"confirm":"none","repeat":"per_chapter",
   "origin":{"kind":"requirement","refs":["A9 L7"]}},
  {"sid":"L5","title":"問う・貼る・書く","actor":"user","on":{"event":"chapter.play.ended"},
   "done_on":[{"event":"chapter.play.started","where":{"chapter_id":{"ne":"$start.chapter_id"}}},
              {"event":"edition.adopted","where":{"rid":"$start.rid"}},
              {"event":"lap.started"}],"confirm":"none","repeat":"per_chapter",
   "origin":{"kind":"requirement","refs":["A9 L7"]}},
  {"sid":"L7","title":"2 周目（詰め）を始める","actor":"user",
   "on":{"event":"lap.ended"},"if":{"eq":["$lap.kind","pass"]},
   "do":[{"action":"lap.start","args":{"kind":"deepen"}}],
   "confirm":"chip","offer":{"text":"2周目（詰め）を始める","place":"lap_mark","ttl_h":168},"repeat":"per_lap",
   "origin":{"kind":"requirement","refs":["A5 L9"]}}],
 "changelog":[{"rev":1,"at":"2026-12-29T09:00:00+09:00","by":"app","reason":"初期在庫として登録","from":"seed"}],
 "parents":[],"superseded_by":null}
```

| 項目 | 意味 |
|---|---|
| `id` | `wf-<yyyymmdd>-<4桁>`。初期在庫も同じ規則で、`key`（WS1〜WS7）を添える |
| `slot` | 区分。`lap`（周回の運び方）、`typeset`（生成・清書の発動）、`landing`（結論の落下）、`promotion`（型の昇格）、`extra`（そのほか。複数を同時に割り当てられる） |
| `status` | `candidate`（初期在庫の候補。使うには有効にする）、`active`、`paused`、`retired`（`superseded_by` で後継を指せる）、`withdrawn` |
| `requires` | 必要な語彙の版。アプリが知らない大版なら、そのパターンは読み取り専用にする（§15.4.10） |
| `params` | 名前付きの引数と既定値。ステップから `$params.…` で読む。効く順は、差し込み（周回ごとの上書き）→ 段の `params` → パターンの `params` |
| `phases` | 段の並び。`lap` 区分では周回の種類と 1 対 1 に対応する。段ごとに `params` を持てる（例: 1 周目だけ `{"after_chapter":"continue"}`）。ほかの区分は段を持たず、条件で `$lap.kind` を読む |
| `steps` | ステップの並び（§15.4.3）。並びは画面での表示順で、実行の順序は `on` の事象で決まる |
| `origin`・`changelog`・`parents` | 出所と改訂履歴（§15.4.9） |

#### 15.4.3 ステップの表現

| 項目 | 意味 | 値 |
|---|---|---|
| `sid` | パターンの中で一意。**版をまたいで、同じステップは同じ sid** にする（改訂のときの対応づけに使う） | 文字列 |
| `title` | 画面に出す名前 | 文字列 |
| `actor` | 担い手 | `app` / `llm` / `user`（`llm` は費用のかかる操作を含むことを示す） |
| `phase` | このステップが働く段（省略すればすべての段） | 段の id |
| `on` | 発動のきっかけ。`{"event": 事象名, "where": {引数の一致}}`。`where` の値は、決まった値、`$start.…`、`{"ne": 値}` のどれか | §15.4.4 の事象。別のステップの後に続けるときは `step.ended` を使う |
| `if` | 条件（省略すれば常に真） | §15.4.4 の条件式 |
| `do` | 順に呼ぶ操作。引数に `$event.…`・`$start.…`・`$params.…`・`$run.…` を使える | §15.4.4 の操作 |
| `confirm` | 確かめ方 | `auto`（すぐ実行）、`chip`（チップで提案し、押されたら実行）、`ask`（はい／いいえのカード）、`none`（記録だけ。ユーザーのステップ用） |
| `offer` | チップの文言・場所・期限と、選択肢（任意）。費用のある操作には、見込み額をアプリが自動で添える | `{"text","place":"lap_mark / region_header / player / toast","ttl_h","options":[{"text","args":{…}}]}`。選択肢を押すと、その `args` が `do` の引数を上書きする |
| `done_on` | ユーザーのステップの完了。どれか 1 つが起きれば終わる。`$start.…` は、そのステップを始めた事象の引数 | `[{"event": …, "where": {…}}]` |
| `repeat` | 繰り返しの単位（key） | `once`、`per_lap`、`per_chapter`（章 ID）、`per_region_edition`（リージョンと版）、`per_thread`、`per_event` |
| `cooldown_s` | 同じ単位で次に発動するまでの最短の間隔 | 秒 |
| `catch_up` | 版を乗り換えたとき、すでに起きた状態に対しても 1 回だけ判定するか（§15.4.8） | 真偽 |
| `on_fail` | 失敗したとき | `{"retry": n, "then": "chip / skip / hold"}` |
| `enabled` | 無効にしたステップは残るが働かない | 真偽 |
| `origin` | 出所 | `{"kind":"requirement / proposal / practice","refs":[…],"note"}`（§15.4.9） |

- ユーザーのステップ（`actor: user`）は、アプリが代わりにできない行為（聞く、書く、拾いを見直す など）を表す。`do` を持たないか、支える操作（マイクの準備など）だけを持ち、`done_on` の事象で終わる。運び方のシートの進み具合に出る。
- アプリにできない細かいステップをユーザーが足したいときは、`checklist.show`（その場面でカードを出し、ユーザーがチェックすると終わる）を使う。例:「章末に、拾いを 3 つ選んで残す」。

#### 15.4.4 語彙（事象・操作・条件）

語彙は閉じた一覧で、アプリが版付きで持つ（`rs-flow-vocab/1`）。パターンは一覧にある名前しか使えない。任意のコードや式は実行しない。

**事象**（ツールが出す。引数は主なものだけ）

| 事象 | 出す側 | 引数 |
|---|---|---|
| `book.delivered` | RKBooks（取り込みが終わった） | `book_id` |
| `sheet.opened` | RKSheet | `sheet_id` |
| `chapter.play.started` / `chapter.play.near_end` / `chapter.play.ended` | RKListen | `chapter_id`、`rid`、`index`（1 から）、`is_last`、`next_chapter_id`、`next_rid`（最後の章では null） |
| `region.entered` | RKSheet（ビューポートの中心が入った） | `rid`、`index`、`from_index` |
| `pick.added` | RKListen・RKSheet | `oid`、`rid`、`pk` |
| `ask.done` | RSLLM | `oid`、`rid`、`thread` |
| `thread.closed` | RKSheet（§15.3.3 の規則） | `thread`、`turns`、`targets` |
| `region.material.changed` | RKSheet | `rid`、`picks`、`qas`、`concls`（前の版の後に増えた数） |
| `job.preview.ready` / `edition.adopted` | RKTypeset | `job`、`rid`、`eid`、`first`（`parent` が無い版か）、`reason`（§4.9 の列挙） |
| `sheet.first_complete` | RKSheet | — |
| `akapen.pending` | RKBible（未反映の赤ペンを残して道具を戻した） | `rid`、`marks` |
| `proposal.created` / `pattern.nominated` | RKBible | `proposal_id`、`source`（`akapen` / `adoption`） ／ `pattern_id`、`tidy_pending` |
| `lap.started` / `lap.ended` | RKFlow（`lap.start`・`lap.end` の操作の結果） | `lap`、`kind` |
| `app.foreground` / `app.background` | RSApp | — |
| `online` | RSLLM（接続が戻った） | —（失敗した LLM の操作の再送には使わない。再送は待ち行列が行う。§15.9） |
| `step.ended` | RKFlow（ステップが終わりの状態になった） | `sid`、`key`、`state`（`done` / `failed` / `skipped` / `dismissed` / `expired`）、`result`。**加えて、そのステップを始めた事象の引数（`thread`・`rid`・`chapter_id` など）をそのまま引き継ぐ** |
| `flow.signal` | RKFlow（パターンの `flow.emit`） | `name`、`args` |

**操作**（ツールが公開する。費用が「LLM」のものは予算ガードを通る）

| 操作 | 担当 | 費用 | 内容 |
|---|---|---|---|
| `lap.start {kind}` / `lap.end` | RKSheet・RKFlow | 0 | `lap.start` の op を出す ／ その周回の聞き通しを終えたことにする（`lap.ended` を出す） |
| `player.preload {chapter}` / `player.set {after_chapter}` | RKListen | 0 | 章の音声を先に作る ／ 今の章が終わったときに止まるか（`stop`）続けるか（`continue`） |
| `sheet.prefetch {rid}` / `sheet.focus {rid, at}` | RKSheet・RSCanvas | 0 | タイルと材料の先読み ／ 画面の移動（`pick_strip`・`header`・`end`） |
| `tray.show {chapter}` / `panel.set {height}` / `mic.arm` | RSApp・RSSpeech | 0 | 図トレイ、パネルの高さ、STT の準備 |
| `notify.local {text}` | RSApp | 0 | 裏にいるときだけ通知する |
| `typeset.run {scope, batch}` | RKTypeset | LLM | 清書のジョブ（§7.7）。`scope` は `{"kind":"sheet"}`、`{"kind":"region","rid"}`、`{"kind":"section","rid","sid"}` のどれか。版の `reason` は、いつも `typeset` になる（§4.9） |
| `typeset.open_preview {job}` / `typeset.adopt {job}` | RKTypeset | 0 | プレビューを開く ／ そのまま採用する（パターンで `adopt: auto` にした場合だけ。不変条件の検査は必ず通す） |
| `akapen.run {rid}` | RKBible | LLM | 赤ペンのジョブ（§7.8） |
| `conclude.run {thread}` / `conclusion.place {thread, mode}` | RSLLM・RKSheet | LLM ／ 0 | 結論の取り出し（結果は `flow.step` の `result` に残る） ／ その結果を置き、トーストを出す（`mode` は `provisional` か `ghost`。`ghost` は「置く」「やめる」を付ける） |
| `mindmap.update` / `commentary.make {rid}` | RKExtras | LLM | §5.11 |
| `pattern.tidy {pattern_id}` / `pattern.review {lap}` | RKBible | LLM ／ 0 | 型の名前・説明・条件の案（`nominate`） ／ 採用率を集計し、§7.9 の規則に当たる型ごとに提案を作る（1 件ごとに `proposal.created` を出す） |
| `proposal.show {id}` / `digest.show {lap}` | RKBible・RSApp | 0 | 改訂案を開く ／ ふりかえりのカード |
| `checklist.show {text}` | RSApp | 0 | ユーザーのステップのカード |
| `flow.emit {name, args}` / `flow.offer_save` | RKFlow | 0 | 自前の事象を出す ／「運び方を残す」チップ |

**条件**: 式は JSON で書く（`all`・`any`・`not`・`eq`・`ne`・`gte`・`lte`・`in`）。使える変数は `$event.*`、`$start.*`、`$params.*`、`$lap.n`（周回が始まる前は 0）、`$lap.kind`、`$chapters.listened`、`$chapters.total`、`$region.phase`（material / first / revised）、`$region.material_since_edition`、`$sheet.phase`（draft / first_complete / growing。§15.3.2 の「下書き」「初版がそろった」「育成中」）、`$thread.turns`、`$thread.targets`、`$online`、`$budget.day_left`、`$run.patched`、`$today` である。例: `{"all":[{"ne":["$region.phase","material"]},{"gte":["$region.material_since_edition","$params.material_threshold"]}]}`。

**時間のかかる操作の後に続ける**: LLM の操作は、事象を処理した時点では終わっていない。操作が終わるとステップが `done` か `failed` になり、RKFlow が `step.ended` を出す。続きのステップは `"on":{"event":"step.ended","where":{"sid":"D1","state":"done"}}` と書く。引き継いだ引数があるので、続きのステップも同じ単位（スレッドなど）で数えられる。前のステップが終わった直後にアプリが終了しても、次の起動で「前が終わっていて、続きがまだ始まっていない」実例を実行状態から見つけ、`step.ended` を出し直す。

**1 件ずつ事象にする**: 対象が複数あるとき（区切れたスレッド、提案、指名した型）は、ツールが 1 件ごとに事象を出す。パターンに繰り返しの構文は持たない。

#### 15.4.5 差し替えと適用範囲（本ごと・周回ごと・期間ごと）

割り当て（binding）は、「どの区分に、どのパターンのどの版を、どの範囲で使うか」の記録である。

```json
{"v":1,"id":"ipad-3fa1c2d0.20270105T081500-m2q8.3","hlc":"2027-01-04T23:15:02.118Z~0000~ipad-3fa1c2d0","grp":"…g3","op":"flow.bind",
 "bind_id":"fb-20270105-0003","slot":"lap","flow":"wf-20261229-0002","rev":"latest",
 "scope":{"kind":"period","from":"2027-01-05","to":"2027-01-11"},"note":"今週は通し聞きで試す"}
```

| 範囲 | 書く場所 | 例 |
|---|---|---|
| `lap`（周回ごと） | その本のシートの op（`"scope":{"kind":"lap","lap":2}`） | この本の 2 周目だけ WS2 |
| `book`（本ごと） | その本のシートの op | この本は初版を自動に（WS4） |
| `period`（期間ごと） | `_system/flows/bindings/<device_id>.jsonl` | 1/5〜1/11 は WS2 |
| `default`（いつも） | 同上 | ふだんの既定 |

- **解決の順序**: 周回 → 本 → 期間（今日を含むもの。重なっていれば新しいもの）→ いつも → 初期在庫の既定（WS1・WS3・WS5・WS7）。`rev` には `latest` か版の番号を書く。
- **解決するとき**: 周回を始めるときと、割り当てが変わったとき（作った、取り消した、期間に入った・出た）。期間の出入りは、前面に来たときに判定する（常駐しない）。
- **進行中の周回への反映**: 解決の結果が変わったら、その区分の実行を新しいパターンに乗り換える（`flow.run.switch`）。乗り換えは次の区切り（章の境目、ジョブの終わり、ジョブが動いていないときの前面）で行い、§15.4.8 の規則で状態を引き継ぐ。ユーザーが範囲を選んで差し替えた場合は、その意思どおり今の周回から効かせる。
- **取り消し**: `flow.unbind {bind_id}`（墓石）。

#### 15.4.6 実行状態（run）と op

実行（run）は「本 × 周回 × 区分」ごとに 1 つ作る（`extra` は割り当てごとに 1 つ）。1 周目の実行は、周回が始まる前の事象も扱えるよう、シートを作ったときに作る。2 周目以降は `lap.start` のときに新しい周回の実行を作り、前の周回の実行を終える。

| op | ペイロード | 意味・マージ規則 |
|---|---|---|
| `flow.bind` / `flow.unbind` | §15.4.5 | 和集合 ／ 墓石 |
| `flow.run.start` | `{"run":"fr-2-lap-k3x9","slot","flow","rev","lap","binding":"fb-… / default / seed"}` | 和集合 |
| `flow.phase` | `{"run","phase"}` | 後勝ち |
| `flow.step` | `{"run","sid","key","state","by":"app / user","result?":{…},"xid?","cost_usd?"}` | 実例（run・sid・key）ごとに、状態の順序（下記）で先へ進んでいる方を採る |
| `flow.run.patch` / `flow.run.unpatch` | `{"run","patch_id","edits":[…],"reason","via":"ui / voice / notectl"}` ／ `{"run","patch_id"}` | 和集合 ／ 墓石（§15.4.7） |
| `flow.run.switch` | `{"run","to":{"flow","rev"},"mode":"boundary / now","cause":"binding / revision / user","map?":{"旧sid":"新sid"}}` | HLC 順 |
| `flow.run.end` | `{"run","reason":"next_lap / switched / abandoned"}` | 和集合 |
| `flow.saved` | `{"run","flow","rev","as":"new / revision","patches":[…]}` | 和集合（運び方を残した記録。§15.4.9） |

- **ステップの状態**: `armed`（条件がそろった）→ `offered`（チップを出した）→ `running` → `done` / `failed`。ほかに `skipped`、`dismissed`（ユーザーが閉じた）、`expired`（期限が切れたか、条件が成り立たなくなった）、`cancelled`（改訂で取り下げた）がある。終わりの状態（done・failed・skipped・dismissed・expired・cancelled）から戻ることは無い。オフラインで待ち行列に入った操作は `running` のまま待つ（`result` に `"queued":true`）。実行が終わるとき（`flow.run.end`）に残っていたユーザーのステップは `expired` にする。`lap.started` は、終わる側の実行に渡してから、新しい実行を作る。
- **実例の単位（key）**: `repeat` で決まる。例: 章ごとなら `ch03`、リージョンと版なら `r-ch03@e-…`、スレッドなら `th-…`。同じ（run・sid・key）は 1 回しか発動しない。だから、再生のときや 2 台の端末で事象が重なっても、二重には動かない。費用のかかる自動の操作は、きっかけの事象が起きた端末だけが実行する。
- **undo との関係**: ステップが作った内容（版の採用、結論の配置など）は、ツールの op として普通の undo の単位になる。`flow.step` の op は実行の記録なので undo の対象にしない。したがって、自動で置いた結論を戻しても、同じステップがまた発動することは無い。
- **派生の状態**: 実行状態は op の再生（§4.16）で決まる。ローカルには、再生済みの水位と、ステップの実例の表だけをキャッシュする。

#### 15.4.7 実行中へのステップの追加・変更（差し込み）

「ここにはこの詳細ステップが要る」（A10 L8）は、実行中の周回への**差し込み**（`flow.run.patch`）として記録する。パターンのファイルは変えない。

```json
{"v":1,"id":"ipad-3fa1c2d0.20270103T201100-p7c2.41","hlc":"2027-01-03T11:12:40.502Z~0000~ipad-3fa1c2d0","grp":"…g12","lap":2,
 "op":"flow.run.patch","run":"fr-2-lap-k3x9","patch_id":"fp-20270103-0007",
 "edits":[{"edit":"insert","after":"L3","step":{"sid":"u-0007","title":"章末に拾いを 3 つ選んで残す","actor":"user",
           "on":{"event":"chapter.play.ended"},"do":[{"action":"checklist.show","args":{"text":"拾いを 3 つ選んで残す"}}],
           "confirm":"auto","repeat":"per_chapter","origin":{"kind":"practice","refs":["fp-20270103-0007"]}}},
          {"edit":"set","path":"params.after_chapter","value":"stop"}],
 "reason":"詰めの周回では、章末に拾いを絞りたい","via":"voice"}
```

| 編集 | 意味 |
|---|---|
| `insert {after, step}` | ステップを足す（sid は `u-<番号>` の形にして、パターンの sid と重ならないようにする） |
| `set {sid, path, value}` / `set {path: "params.…", value}` | ステップの項目か、引数を変える |
| `disable {sid}` / `enable {sid}` | ステップを止める・戻す（「このチップを今後出さない」もこれで行う） |
| `move {sid, after}` | 表示順を変える |

- 実行の有効なステップは、パターンの版に、その実行の差し込みを HLC 順に重ねたものである。差し込みは検証（§15.4.10）を通らなければ採用しない。
- 差し込みはその周回だけに効く。続けて使いたいときは「パターンにも入れる」で改訂する（§15.4.9）。
- 声で足す場合は、2 段階にする。
  1. 言った文をそのまま `checklist.show` のステップにする。端末内の STT だけで済むので、待ち時間も費用も無く、オフラインでもできる。ユーザーは文を見て保存する。
  2. オンラインなら、`flow_edit`（§15.8）が裏で「アプリが行う形」（例:「章末に図トレイを開いて」→ `tray.show`）を案にし、できたら「アプリに任せる」チップを出す。押したときだけ置き換える。
- Windows からは `notectl flow patch <sheet> --run <run> --file edits.json` で、自分のログに同じ op を追記できる（データの編集としてできる。A10 L8）。

#### 15.4.8 改訂と進行中の周回（改訂の影響）

- 実行は、始まったときのパターンの版（`flow`・`rev`）を固定して持つ。パターンが改訂されても、進行中の周回は黙って変わらない。
- 改訂があると、その版で動いている周回の印に、ノンモーダルのチップ「運び方『…』が rev 4 になりました（変更 2 件）。この周回にも入れる」を出す。押せば次の区切りで乗り換える。放っておけば、次の周回から新しい版を使う（割り当てが `latest` の場合。版の番号で割り当てていれば変わらない）（U-26）。
- その周回の差し込みから作った改訂（「パターンにも入れる」）は内容が同じなので、その場で乗り換えて、差し込みを片付ける（振る舞いは変わらない）。

乗り換えのときの状態の引き継ぎ（割り当ての変更による乗り換えも同じ規則に従う）:

| 乗り換えの時点のステップ | 扱い |
|---|---|
| 終わっている（done・skipped・dismissed・failed・expired） | 記録として残す。やり直さない |
| 実行中（running。清書のジョブなど） | 古い定義のまま終える。次の実例から新しい定義を使う |
| チップを出している（offered） | 新しい版に同じ sid があれば、チップを作り直す。無ければ取り下げる（`cancelled`、理由は「改訂」） |
| まだ発動していない | 新しい版の定義に従う |
| 新しい版で増えたステップ | 乗り換えより前の事象では発動しない。`catch_up: true` のステップだけ、乗り換えの時点の状態で 1 回だけ判定する（例:「材料が 5 つ以上なら清書を提案」） |
| 周回の段 | 同じ id の段に移る。無ければチップ「段を選ぶ」を出す（選ぶまでは、段を指定していないステップだけが働く） |
| その周回の差し込み | 新しい版の上に重ねる。対象の sid が無くなった差し込みは無効にし、運び方のシートで知らせる |

#### 15.4.9 出所・改訂履歴と、運び方の昇格

型（§7.4）と同じ持ち方をする。

| 出所の種類（`origin.kind`） | 中身 | 例 |
|---|---|---|
| `seed`（初期在庫） | `source`（本書の節）、`refs`（根拠にしたユーザーの発言と要件の行）、登録の日時と端末 | WS1〜WS7（§15.5） |
| `practice`（実践から昇格） | `book_id`、`book_title`、`sheet_id`、`lap`、`lap_kind`、`run`、`base {flow, rev}`、`patches`、`saved_at`、`saved_by` | 「この周回の運び方を残す」 |
| `copy`（複製して編集） | `from {flow, rev}` | 画面I の「複製」 |

```json
"origin":{"kind":"practice","book_id":"b0042","book_title":"…","sheet_id":"6b0e…","lap":2,"lap_kind":"deepen",
          "run":"fr-2-lap-k3x9","base":{"flow":"wf-20261229-0001","rev":1},"patches":["fp-20270103-0007"],
          "saved_at":"2027-01-03T22:10:00+09:00","saved_by":"ipad-3fa1c2d0"}
```

- **改訂履歴**: `changelog` に `{rev, at, by, reason, from}` を積み、各版の全体を `revisions/<rev>.json` に不変の写しとして残す。`from` は改訂のもとで、差し込みからなら `{"run","sheet_id","lap","patches"}`、画面での手の編集なら `"manual"` を書く。変更のたびに CHANGELOG.md と INDEX.md を作り直す。
- **ステップの出所**: 各ステップの `origin.kind` は、`requirement`（ユーザーの発言・要件。`refs` に行を書く）、`proposal`（設計側の【新規提案】。理由を `note` に書く）、`practice`（差し込みから入ったもの。差し込みの ID を書く）のどれかである。運び方のシートでは小さな印で区別する。
- **昇格（運び方を残す）**: 周回を聞き終えたとき、その周回に差し込みがあれば、周回の印にチップ「この周回の運び方（変更 2 件）を残す」を出す（WS1 の L10）。押すと、(a) 新しいパターンとして保存する（名前を付ける。出所は `practice`）か、(b) もとのパターンの改訂として保存する（`rev` が上がる）かを選べる。運び方のシートからは、いつでも同じことができる。どちらの場合も `flow.saved` の op を残す。
- **引退**: `retired` にし、`superseded_by` で後継を指せる。ファイルは消さない。

#### 15.4.10 検証と形式の版

- `Schema.validate(json, kind: flow)`（§3.4）に、意味の検査を足す。語彙にある名前か、引数の型、`$` 変数の名前（その事象が持つ引数か）、`step.ended` の `sid` が実在するか、段の参照、引数の既定値、ステップが 200 件以内か。同じ実例は 1 回しか発動しないので、`step.ended` が輪になっても止まらなくなることは無い。
- **初期在庫の自己検査**: WS1〜WS7 をこの検証に通し、さらに筋書き（事象の列。最後の章、オフライン、途中の終了を含む）を流して、期待したステップが期待した引数で動くことをテストで確かめる。語彙を変えたら必ずやり直す。初期在庫が自分の語彙で書けない状態を、二度と作らないためである。
- 不正なパターン（Windows での手の編集の誤りなど）は採用しない。直前の有効な版で続け、バナーで知らせる。不正な差し込みも同じく採用しない。
- **語彙の版**: アプリは `_system/flows/vocab.json` に、知っている事象・操作・条件とその版を書き出す。パターンの `requires` がアプリの知らない大版なら、そのパターンは読み取り専用にし、その区分は初期在庫の既定で運ぶ。知らない操作を使うステップだけを止め、残りは動かす（止めた理由を表示する）。
- 形式の版は §4.18 の規則に従う（`rs-flow/1`、`rs-flow-vocab/1`）。

#### 15.4.11 フックテーブルへの簡素化案との比較（レビュー F-21）

レビューは、条件式と `flow_edit` をやめ、「固定された数個の読書イベントのフックに、引数と、操作・チェックリストの配列だけを持つ」形にする案を出した。製品の目的（A9・A10）から比べた。

| 観点 | 今の形（事象駆動の rs-flow/1、版 3.1 で直したもの） | フックテーブル案 |
|---|---|---|
| パターンの差し替え、出所、改訂、残す（A10 L7・L12） | できる | できる |
| 初期在庫の中身を書けるか | 書ける（§15.5） | 一部は書けない。「版があり、材料が 5 つ以上増えたら清書を提案」（T2）、「第 1 章に後ろから戻ったら 3 周目」（L8）などの条件は、アプリのコードに移すことになる。A10 L13「固定フローとして直書きする設計にしないこと」に反する |
| 実行中にステップを足す（A10 L8） | 操作もチェックリストも足せる | 足せる。ただし声で足したものは、いつもチェックリストになる。アプリにできること（図トレイを開くなど）までユーザーの手作業になり、A9 L13「ユーザーの手作業前提で設計しないこと」に反する |
| 仕組みの大きさ | 条件式の演算子 8 つと変数の一覧 | 条件式が無い分だけ小さい |
| F-14 の破綻の原因 | 事象・引数・変数の不足と、責務の混在。条件式そのものではない | 起きにくい（非同期の連鎖を表せないので、ツールの中に作る） |

**決定**: 事象駆動の rs-flow/1 を残す。フックテーブルにすると、要件が求めた 2 点（直書きしない、手作業に残さない）が崩れ、小さくなるのは条件式の評価器だけだからである。提案のうち、製品の目的を損なわずに簡素になるものは採った。
- `after`（ステップの依存の指定）をやめ、`step.ended` の 1 つにまとめた。
- オフラインの再送と採用率の集計を、パターンの条件からツールの中に移した（§15.9）。
- 声で足したステップは、まず LLM を使わずにチェックリストとして入れる（§15.4.7）。`flow_edit` は、アプリに任せる形へ直す提案だけを受け持つ。

割り当てのログが 2 か所（本のシートと `_system/flows/bindings/`）にあるのも残す。本と周回の割り当ては本と一緒に運ばれるべきで、期間といつもの割り当ては、どの本にも属さないためである。

### 15.5 初期在庫 — ADDENDUM-9 の 4 つの位置づけ直し（A10 L13）

A9 の 4 つのワークフローは、固定の流れとしては書かない（A10 L13「固定フローとして直書きする設計にしないこと」）。それぞれを、コードに作る**実行基盤**と、データで持つ**初期在庫のパターン**に分ける。

| A9 の項目 | 実行基盤（コード） | 初期在庫（データ。既定と候補） | 根拠にしたユーザーの発言・要件 |
|---|---|---|---|
| 1 周回の運び方 | 周回の op、プレーヤーとキュー、画面の移動、マイク、事象 | WS1 螺旋読み（章ごとにノート）。候補 WS2 | A5 L9、A9 L7、topic L29・L33 |
| 2 生成・清書の発動とフェーズ遷移 | シートの自動生成（外せない）、清書のジョブ、リージョンの段、予算ガード | WS3 清書は提案して 1 タップ。候補 WS4 | BRIEF L26、A5 L10・L12、A9 L8・L17 |
| 3 結論の落下 | 答えの固定（外せない）、スレッド、結論オブジェクト、清書の材料への受け渡し | WS5 結論は自動で仮置き。候補 WS6 | BRIEF L25、A9 L9、topic L29 |
| 4 型の昇格の運用 | 指名の op、型の保存、清書での参照、赤ペンの提案 | WS7 指名・整え・改訂案・ふりかえり | A7 L3・L6〜L8、A9 L10 |

| key | 区分 | 名前 | 初回の状態 | 出所 |
|---|---|---|---|---|
| WS1 | lap | 螺旋読み（章ごとにノート） | active（既定） | A5 L9、A9 L7、topic L29。本書 §2.2・§5.4 の流れ |
| WS2 | lap | 1 周目は通し聞き | candidate | A5 L9「1周目は用語を拾って止まらず通す」、topic L33 の `listened through once` |
| WS3 | typeset | 清書は提案して 1 タップ | active（既定） | A5 L10・L12、A9 L17、本書 §7.7 |
| WS4 | typeset | 初版だけ自動（半額） | candidate | 【新規提案】根拠: A9 L13（手作業に残さない）。費用は予算ガードの中 |
| WS5 | landing | 結論は自動で仮置き | active（既定） | BRIEF L25、A9 L9・L13 |
| WS6 | landing | 結論は確かめてから置く | candidate | 【新規提案】根拠: 自動の配置が合わない場合の選択肢 |
| WS7 | promotion | 指名・整え・改訂案・ふりかえり | active（既定） | A7 L3・L6〜L8、A9 L10。ふりかえりのステップだけ【新規提案】 |

- active の 4 つは、初回の起動で実行基盤が登録する（`registered_by` はアプリ）。準備ゼロ（BRIEF L26）のためで、ユーザーの登録を待たない。候補の 3 つは、運び方の一覧（画面I）で有効にすると使える（型の初期在庫の候補と同じ扱い。§7.3）。
- 初期在庫の中の【新規提案】のステップは、ステップの出所の印で区別して表示し、1 手で止められる（U-27）。

**WS1 螺旋読み（章ごとにノート）**（lap。段: pass / deepen / reharvest。引数: `after_chapter: stop`）

| sid | きっかけ → 条件 | 操作 | 担い手・確かめ方 | 出所 |
|---|---|---|---|---|
| L1 | `chapter.play.started` → まだ周回が無い | `lap.start {pass}` | app・auto | BRIEF L26 |
| L11 | `chapter.play.started` → `next_chapter_id` がある | `player.preload {chapter: $event.next_chapter_id}` | app・auto | P3。1 章の書き出しに最大 60 秒かかる（S9）ので、章の始めに作り始める |
| L2 | `chapter.play.near_end` | `player.set {after_chapter: $params.after_chapter}`、`sheet.prefetch {rid: $event.rid}` | app・auto | P3（§5.4 B） |
| L3 | `chapter.play.ended` → `after_chapter` が stop、または最後の章（`is_last`） | `panel.set {collapsed}`、`sheet.focus {rid: $event.rid, at: pick_strip}`、`tray.show {chapter: $event.chapter_id}`、`mic.arm` | app・auto | topic L29、§5.4 B |
| L4 | `chapter.play.started` | （聞く。`done_on`: 同じ章の `chapter.play.ended`） | user・none | A9 L7 |
| L5 | `chapter.play.ended` | （問う・貼る・書く。`done_on`: 別の章の `chapter.play.started`、同じリージョンの `edition.adopted`、`lap.started` のどれか） | user・none | A9 L7 |
| L6 | `chapter.play.ended` → `$chapters.listened` が `$chapters.total` 以上、または `is_last` | `lap.end` | app・auto | A5 L9 |
| L7 | `lap.ended` → `lap.kind` が pass | `lap.start {deepen}` | user・chip（周回の印） | A5 L9、§2.2 |
| L8 | `region.entered` → `lap.kind` が deepen、`index` が 1、`from_index` が 2 以上 | `lap.start {reharvest}` | user・chip（見出し帯） | A5 L9「冒頭に戻って再収穫する」、§2.2 |
| L9 | `lap.started` → `$lap.n` が 2 以上 | `mindmap.update` | llm・chip（周回の印） | BRIEF-6、§5.11 |
| L10 | `lap.ended` → `$run.patched` が真 | `flow.offer_save` | user・chip（周回の印） | A10 L11 |

- L5 の完了に `lap.ended` を使わない理由: 最後の章では、聞き終わりと同時に L6 が `lap.ended` を出す。それで終わりにすると、書き始める前に「済み」になってしまう。次の周回を始めたとき（`lap.started`）か、その章の版を採用したときに終わりとする。

**WS2 1 周目は通し聞き**（WS1 との違いだけ書く）: ステップは同じで、pass の段の引数だけを変える（`"phases":[{"id":"pass","lap_kind":"pass","params":{"after_chapter":"continue"}},…]`）。章末の 10 秒前に L2 がプレーヤーへ伝えるので、章が終わる前に設定が済んでいる。L3 は途中の章では動かず（条件が偽）、最後の章を聞き終えたときにだけノートを始める状態にする（topic L33 の `Right after listening he wants to start building`）。L7 のチップの文言は「ノートを作り始める（2周目）」。詰めの段からは WS1 と同じ。

**WS3 清書は提案して 1 タップ**（typeset。引数: `material_threshold: 5`、`adopt: preview`、`first_batch: false`）

| sid | きっかけ → 条件 | 操作 | 担い手・確かめ方 | 出所 |
|---|---|---|---|---|
| T1 | `lap.ended` → `lap.kind` が reharvest でない、`$sheet.phase` が draft | `typeset.run {scope: {kind: sheet}, batch: $params.first_batch}`（選択肢「急がない（半額）」は `batch: true`） | llm・chip（周回の印） | A5 L12 |
| T2 | `region.material.changed` → `$region.phase` が material でなく、`$region.material_since_edition` が `$params.material_threshold` 以上 | `typeset.run {scope: {kind: region, rid: $event.rid}, batch: false}` | llm・chip（見出し帯） | §7.7（5 という値は【新規提案】） |
| T3 | `lap.started` → `lap.kind` が reharvest | `typeset.run {scope: {kind: sheet}, batch: false}`（選択肢は T1 と同じ） | llm・chip（周回の印） | A5 L9、§7.7 |
| T4 | `akapen.pending` | `akapen.run {rid: $event.rid}` | llm・chip（見出し帯） | §7.8（チップで促すことは【新規提案】） |
| T5 | `job.preview.ready` → `$params.adopt` が preview | `typeset.open_preview {job: $event.job}` | user・chip | §7.7 |
| T6 | `job.preview.ready` → `$params.adopt` が auto | `typeset.adopt {job: $event.job}` | app・auto | §7.7（不変条件の検査は必ず通す） |

- T1 を 1 周目に限らない理由: 提案を押さないまま 2 周目を始めると、T1 のチップは 1 周目の実行と一緒に片付く。1 周目に限ると、版の無いまま 2 周目が終わっても提案が無い。そこで、2 周目の終わりにも、まだ下書きなら提案する。再収穫では始めに T3 が全体の清書を提案するので、重ねない。1 周目の終わりに T1 を見落とさないように、チップは L7 より先に見せる（§15.6）。

**WS4 初版だけ自動（半額）**（WS3 との違いだけ書く）: T1 の確かめ方を `auto` にし、`first_batch: true`（Batch で半額）にする。T1 の条件は `$lap.n` が 1 のときに限る（自動なので、採用を待つ間に 2 周目が終わっても、もう一度頼まないため）。結果は次に前面に来たときに取りに行き、プレビューのチップを出す（採用はユーザーが行う）。12 章の本なら見込みは 約 $6 で、`per_sheet_job`（$15）と `per_day`（$20）に収まるので、確認なしで走る（§6.10）。上限を超える場合だけ確認に変わる。

**WS5 結論は自動で仮置き**（landing。引数: `idle_s: 90`、`join_s: 120`、`min_turns: 2`、`min_confidence: 0.6`）

| sid | きっかけ → 条件 | 操作 | 担い手・確かめ方 | 出所 |
|---|---|---|---|---|
| D1 | `thread.closed` → `$event.turns` が `$params.min_turns` 以上、または `$event.targets` が 2 以上 | `conclude.run {thread: $event.thread}` | llm・auto（per_ask の予算の中で） | A9 L9・L13 |
| D2 | `step.ended` → `sid` が D1、`state` が done | `conclusion.place {thread: $event.thread, mode: provisional}` | app・auto | A9 L9 |

- どちらも単位は `per_thread`。オフラインのときは、D1 の中で仮置きが先に済み、D1 は待ち行列の中で待つ。オンラインに戻って取り出しが終わると D1 が `done` になり、D2 が仮置きを置き換える。版 3.0 の D3（`online` で作り直す）は要らなくなったので廃止した。

**WS6 結論は確かめてから置く**（WS5 との違いだけ書く）: D2 を `conclusion.place {mode: ghost}` にし、薄い表示のまま「置く」「やめる」のチップを付ける。

**WS7 指名・整え・改訂案・ふりかえり**（promotion）

| sid | きっかけ → 条件 | 操作 | 担い手・確かめ方 | 出所 |
|---|---|---|---|---|
| P1 | `pattern.nominated` | （指名の記録だけ） | user・none | A7 L3・L6 |
| P2 | `pattern.nominated` → `$event.tidy_pending` が真 | `pattern.tidy {pattern_id: $event.pattern_id}` | llm・auto | §7.5。オフラインなら待ち行列に入る（§15.9） |
| P3 | `proposal.created` → `source` が akapen | `proposal.show {id: $event.proposal_id}` | user・chip（見出し帯） | §7.8 |
| P4 | `lap.ended` | `digest.show {lap: $event.lap}` | user・chip（周回の印） | 【新規提案】§15.3.4 |
| P5 | `lap.ended` | `pattern.review {lap: $event.lap}` | app・auto | §7.9 |
| P6 | `proposal.created` → `source` が adoption | `proposal.show {id: $event.proposal_id}`（条件の見直し） | user・chip（周回の印） | §7.9 |

### 15.6 画面と操作（iPad mini）

- **周回の印**: パネルを畳んだ状態のミニプレーヤーの左端に「1周 5/12」（周回と、聞いた章の数）を出す。パネルの取っ手の中なので、常設の UI は増えない（§5.1.1 の画面の予算のまま）。タップで運び方のシートが開く。チップがあれば、印に数が付く。
- **運び方のシート**（下から出るシート。中の高さ）:
  - 上段: 本、周回と段（例「2周目・詰め」）、進み具合（聞いた章 5/12、版のある章 3/12）。
  - 区分の 4 行（周回／清書／結論／型）: パターンの名前、版、出所の印、「差し替える」。
  - 次の一手: 出ているチップの一覧。タップで実行し、左へスワイプで閉じる（`dismissed`）。
  - ステップの一覧（区分の行をタップすると開く）: 今の位置の印と、ステップの出所の印（要件・提案・実践）を付ける。ステップの間を長押しすると「ここにステップを足す」。ステップをタップすると、引数の変更か「この周回だけ止める」。
  - 下段: 「この周回の運び方を残す」。
- **チップの出し方**: 置き場所（周回の印、見出し帯、プレーヤー、トースト）ごとに、見えるのは 1 つまで。残りは待ち行列にし、印に数を出す。並びは古い順だが、LLM に作らせるチップ（「初版を作る」など）は、同じ場所に出ている周回を進めるチップ（「2周目を始める」など）の前に出す。周回を進めると、その周回のほかのチップは片付くからである。書いている点の近くには出さない（§5.1.2 の、作業面を圧迫しない規則）。期限（`ttl_h`）が過ぎるか、条件が成り立たなくなったら消える。
- **差し替え**（「今度はこれで試す」）: 周回の印 → 区分の行の「差し替える」→ パターンを選ぶ（その区分のものだけを、出所の印と説明付きで並べる）→ 範囲を選ぶ（この周回／この本／期間〔今日から 7 日、または日付を指定〕／いつも）。4 手。
- **ステップを足す**: 周回の印 → ステップの間を長押し → 語彙から選ぶ（担い手ごとにまとめ、平易な説明を付ける。例「章末に図トレイを開く」「章末にチェックのカードを出す」）→ 保存（既定は「この周回だけ」。「パターンにも入れる」に切り替えられる）。4 手。声なら、長押しの後にマイクで言うと、その文がすぐにチェックリストのステップになる。アプリにできることなら、後から「アプリに任せる」チップが出る（§15.4.7）。
- **画面I 運び方の一覧**（画面G の型の一覧と同じ作り）: 区分ごとの一覧（初期在庫の候補を含む）。詳細には、ステップ（出所の印付き）、版の履歴と差分、使った本と周回、割り当て、名前・説明・引数の編集、ステップの有効・無効、一時停止・引退、複製、「初期在庫に戻す」がある。管理はここでできるが、ふだんの運びのために開く必要は無い。

画面の一覧（§5.3）に画面I を、画面B の状態に Flow（運び方のシートを開いている。閉じると Write に戻る）を加えた。

### 15.7 実行基盤のモジュールとインターフェース（RKFlow）

RKFlow は ReadingKit の中の新しいモジュールで、ツールのモジュールの上に乗る。ツールのモジュールは RKFlow を import しない（事象を流し、操作を登録するだけ）。コア層との継ぎ目（§3.2 の 4 つのプロトコル）は変えない。

| 操作 | 出力・振る舞い | 実行文脈・制約 |
|---|---|---|
| `FlowStore.patterns(slot)` / `load(id, rev)` | `[FlowPattern]` ／ `FlowPattern` | 前面に来たときに読み直す（ハッシュの変化を見る） |
| `FlowStore.save(pattern, expectedHash)` | 新しい `rev`。`revisions/` に写しを書く。ハッシュが一致しなければ `.conflict` | 楽観的な並行制御（§3.4 の `writeSystemFile`） |
| `FlowStore.bind(binding)` / `unbind(bindID)` | op を書く（範囲によってシートか `_system/flows/bindings/`） | — |
| `FlowResolver.resolve(sheet, lap, slot, today)` | `(flow, rev, binding)` | 周回の開始と、割り当ての変化のとき |
| `FlowRunner.attach(sheetSession)` | その本の実行を復元し、事象の購読を始める。`running` のステップは、同じ鍵で操作を呼び直す。出しそびれた `step.ended` を出し直す | シートを開いたとき |
| `FlowRunner.handle(event)` | `[StepDecision]`（発動・チップ・完了）。op を出し、操作を呼ぶ | バックグラウンドのアクター。判定は 50ms 以内 |
| `FlowRunner.accept(offer)` / `dismiss(offer)` | 操作の実行 ／ `dismissed` | タップから呼ぶ |
| `FlowRunner.patch(run, edits, via)` | `patch_id`。検証を通らなければ `[Issue]` | — |
| `FlowRunner.switchTo(run, flow, rev, mode)` | 乗り換え（§15.4.8） | 区切りで実行する |
| `FlowRunner.save(run, as: .new(name) / .revisionOf(flow))` | `(flow, rev)`。`flow.saved` の op を出す | — |
| `FlowVocab.events` / `actions` / `conditions` | 語彙と引数のスキーマ。`vocab.json` を書き出す | 起動時 |
| `FlowValidate.check(pattern / edits)` | `[Issue]` | — |
| プロトコル `FlowActionHandler.perform(action, args, context)` | `ActionResult`（async）: `done(result)` / `queued` / `failed(理由)`。`queued` は、後で `done` か `failed` になる。ツールのモジュール（RKSheet、RKListen、RKTypeset、RKBible、RKExtras、RSLLM、RSApp）が実装する | 費用のある操作は `Budget.check` を通す。`context` に鍵 `{run, sid, key}` があり、同じ鍵で 2 度呼ばれたら、済んだ結果を返すか、続きを待つ（2 度は課金しない） |
| プロトコル `FlowEventSource.events` | ツールのモジュールが事象を流す | — |

- 判定の本体（パターンの読み込み、検証、解決、状態の遷移、差し込みの重ね合わせ、乗り換えの規則）は Foundation だけに依存する。Xcode を使わずにビルドとテストができる（§3.3 の「Xcode 不要」欄が○）。
- 事象から判定までは、純粋な関数（状態 × 事象 → 決定と op）として作る。同じ op の列からは同じ状態になるので、再生と、2 台の端末のマージに耐える。

### 15.8 LLM の関与

運び方そのものを LLM が決めることは無い。LLM が関わるのは、運びの中で呼ばれる役割（ask・typeset・akapen・nominate・mindmap など）と、次の 2 つの役割だけである。

| 役割 | 入力 | 出力（wire。構造化出力） | 検証 |
|---|---|---|---|
| `conclude` | スレッドの問いと答え（各答えの最初の 3 行まで、合計 1,500 字以内）、対象、落とす場所の候補（最大 12 件の `{uri, kind, text}`）、周回の種類 | `{"conclusion_smd","kind":"definition / correction / example / relation / open","targets":[{"uri","reason","confidence"}],"open_question"}` | URI は候補にあるものだけ。結論は 200 字以内。確度は 0〜1。種類は列挙のどれか |
| `flow_edit`（声で足したステップを、アプリに任せる形に直す案。§15.4.7） | ユーザーの言葉、今の有効なステップ（sid・題・きっかけ・担い手）、足す位置、語彙の要約（事象・操作・条件の 1 行の説明）、引数 | `{"edits":[{"edit","after","sid","path","value","step"}],"explain"}` | rs-flow/1 のスキーマと語彙で検証する。保存はユーザーが確かめてから。LLM は言葉を編集の形に直すだけで、自分から運び方を作ることは無い |

- routing.json（§4.14）に `conclude` と `flow_edit`（どちらも max_tokens 3,000、effort high）を加えた。プロンプトは `prompts/conclude@1.md`、`prompts/flow_edit@1.md`。
- 費用（§6.10 に加えた）: conclude は 1 回 約 $0.072（Fable 5.2。入力 4,000、出力 1,000〔本文 400＋思考 600〕）で、1 冊 15 回なら約 $1.08。flow_edit は 1 回 約 $0.108 で、1 冊 2 回なら約 $0.22。
- 予算: conclude は `per_ask` の範囲で自動で走る。flow_edit も予算ガードを通る（少額なので、ふつうは確認が出ない）。どちらも `per_day` と `per_book` に数える。

### 15.9 失敗・中断の共通規則

| 状況 | 振る舞い |
|---|---|
| アプリが終了した（実行中のステップがあった） | 再生で状態を戻す。`running` のままのステップは、ジョブの状態（§6.9）を見て、続けるか `failed` にする。`failed` にしたものは `on_fail` に従う（既定はチップ「再試行」） |
| 事象を取りこぼした（アプリが終了していた間の章末など） | 状態から判定できる条件（聞いた章の数、材料の数）は、前面に来たとき（`app.foreground`）に見直す。過ぎた事象を作り直すことはしない |
| パターンのファイルが不正・読めない | 直前の有効な版で続け、バナーで知らせる（§15.4.10） |
| 知らない操作を使うステップがある | そのステップだけを止め、理由を表示する |
| 同じチップが繰り返し出る | 実例の単位（key）と `cooldown_s` で抑える。ユーザーが閉じたら、その単位では二度と出さない |
| 2 台の端末で同じ本を開いている | 実例は 1 回しか発動しない（§15.4.6）。費用のかかる自動の操作は、きっかけの事象が起きた端末だけが行う。同期が遅れて両方で動いた場合も、結果は版として両方残り、消えない |
| オフライン | 自動の LLM の操作は、担当のツールの待ち行列に入り、ステップは `running` のまま待つ（下の「責務の境界」）。チップのものは、チップのまま残る |
| 予算を超える | 自動の操作も確認に変わる（`on_exceed: confirm`）。パターンでは外せない |

**責務の境界**（運び方と、オフラインからの復帰）

| 仕事 | 担当 | やり方 |
|---|---|---|
| いつ、何を頼むか | ワークフローパターン | 事象と条件（§15.4） |
| 送れるまで待つ、再送する、順番と予算を守る | RSLLM の待ち行列 | 前面にいてオンラインのとき、1 件ずつ送る。問い（`queued` のカード）もここを通る（§6.9） |
| 何が残っているか | それぞれの正本の状態 | `queued` の問い、`xid` の無い仮置きの結論、`"tidy":"pending"` の型。待ち行列は別のファイルを持たず、起動時にこれらから作り直す |
| LLM が使えない間の代わり | 頼まれた操作 | `conclude.run` は最後の答えの 1 行目を仮置きし、`pattern.tidy` は既定の名前のままにする |
| 記録からの集計と、提案の作成 | RKBible | `pattern.review`（採用率）、赤ペンのジョブ。結果は `proposal.created` で知らせる |

パターンが再送や集計を条件式で書くことは無い。そのため、対象が何件たまっていても、運び方の側に繰り返しは要らない。

### 15.10 性能目標と検証（§10・§11 への追加分。P32〜P34・V-8 は本節に置く）

| ID | 項目 | 目標 | 測り方 |
|---|---|---|---|
| P32 | 事象 → チップの表示、または自動の操作の開始 | 100ms 以内 | signpost `flow.event` → `flow.offer` / `flow.dispatch` |
| P33 | 割り当ての変更 → 乗り換えの完了（区切りの事象から） | 300ms 以内。運び方のシートを開くのは 150ms 以内 | signpost `flow.switch` |
| P34 | スレッドの区切り → 結論が置かれる | p50 15 秒以内（Wi-Fi、LLM の時間を含む）。1 往復のスレッドは LLM を呼ばないので対象外 | 交換ログ ＋ signpost `flow.land` |

- 運びの op は、全再生の目標（P31）に含めて測る。手数（§15.3.5）は UI テストで数える（P28 と同じ方法）。
- V-8（§11.2）: 運び方の発動に常駐が要らないことを確かめる。発動が起きるのは、前面にいる間、裏で音声を再生している間（章末の事象）、ユーザーが起こした BGContinuedProcessingTask の中、のどれかだけである。期間の出入りは、前面に来たときに判定する。

### 15.11 実装計画への組み込み（§12）

- 既存の流れ（章末の準備、周回のチップ、初版のチップ）を先にコードで直書きし、後から作り直すことはしない。最小の実行基盤を M1 から作り、縦串の流れを最初から初期在庫のパターンとして動かす（A10 L13）。
- M1: 語彙の骨組み、パターンの読み込みと検証、実行と op、WS1 の L1・L4。M2: WS1 の L2・L3・L5〜L7・L11、`step.ended`、スレッドと WS5（conclude と結論オブジェクト）。M3: WS3。M6: WS7、運び方のシート（差し替え・差し込み・残す）、画面I、乗り換えの規則、候補の WS2・WS4・WS6、flow_edit。M7: P32〜P34、V-8。
- 見積もりは §12.5 の表に「ワークフロー層」の行として加えた（6.25 エージェント日。C 2.5、A 2.0、B 1.0、D 0.75。うち縦串の M1〜M3 の分は 2.75）。これを含めた合計は約 53 エージェント日（52.75。幅 40〜66）で、縦串（M0〜M3）までは 30.0 になる。4 レーンのままなら、縦串が通るのは 1/8 頃、全体が終わるのは 1/18 頃になる（§12.3・§12.5）。扱いは U-20。

---

## 付録 A. 用語

| 用語 | 意味 |
|---|---|
| Vault | 正本を置くフォルダ `ReadingSheet/` の全体（§4.2） |
| シート | 本 1 冊に 1 つの、縦に伸びる面。パッケージ `<書名> [<book_id>].sheet/` |
| リージョン | シートの区画。章ごとに 1 つ、ほかに見出しと付録 |
| 周回（lap） | 本を通る回数。pass（通し）、deepen（詰め）、reharvest（再収穫）（§2.2） |
| 拾い・拾い帯 | 聞きながら拾った用語・文・図と、それが並ぶ帯（§4.11） |
| 版（edition） | 清書 1 回でリージョンごとにできる不変の印刷層（§4.9） |
| 印刷層 | LLM が構造を返し、端末が組む層。DSL は rs-print/1 |
| wire | API に渡す平坦なスキーマ（rs-print-wire/1 など。§6.7） |
| SMD | Sheet Markdown。行内の記法（§4.10） |
| op・grp | 操作ログの 1 行と、undo の単位（§4.5、§4.17） |
| HLC | ハイブリッド論理時刻。op の全順序を決める |
| 余白置き場 | 清書で行き先を失った手書きやオブジェクトを移す場所（消さない。§7.7） |
| アンカー | 手書きやオブジェクトが何に付いているか。シート上の位置を決める、ただ 1 つの情報（§4.8） |
| ローカル座標・ローカル変形 | ストロークの左上を原点にした点列と、その回転・拡縮（§4.6） |
| 写し | キャンバスを割り当てていないリージョンのインクを、タイルの画像にしたもの（§3.6） |
| 起動用キャッシュ | コールド起動で最初に読む、最後の画面とその周りだけの軽いデータ（§3.6） |
| チェックポイント | 再生を速くする派生ファイル。ログは畳まない（§4.16） |
| ジャーナル | 書いたものを 1 秒以内に残す、端末内の追記ファイル（`RSJournal/`。§4.20） |
| 移し替え | ジャーナルの中身を、書き込みの切れ目にまとめて Vault へ書くこと（§4.20） |
| セグメント | 操作ログとインクのファイル 1 つ。デバイスと session_id ごとに分かれる（§4.3・§4.20） |
| 型・型コレクション | フォーマットのパターンとその集まり。フォーマットの聖書の本体（§7） |
| 初期在庫 | 塾プリント 2 点から抽出し、ユーザーが登録した型（§7.3） |
| 型にする（指名・昇格） | ユーザーがシートの部分を型として保存する操作（§7.5） |
| 赤ペン・ケース・提案 | 組版への直しの書き込み、その 1 回の記録、型やスキルへの改訂案（§7.8） |
| kocr・kocr-note/1 | Kindle OCR のシステムと、その配送の契約（§8） |
| T0〜T4 | 問いの文脈の層（§6.4） |
| P・S・U・R・V・M | 性能目標・スパイク・未決事項・リスク・iPadOS の検証項目・マイルストーンの番号 |

## 付録 B. 出典（取得日はすべて 2026-12-28）

**入力（このフォルダ）**: BRIEF.md、ADDENDUM-1〜10.md、kindle-ocr-topic.md、kindle-design-v3.md、handout-notes.md、handout1-juku.pdf、handout2-juku.pdf。

**Saber**: https://github.com/saber-notes/saber（commit `1dd4da6b92f423112669c820e3e1d0395f15722c`）、https://github.com/saber-notes/saber/discussions/1

**Apple**
- WWDC26 セッション 203（PencilKit）: https://developer.apple.com/videos/play/wwdc2026/203/
- 手書きの認識とテキスト変換: https://developer.apple.com/documentation/PencilKit/recognizing-handwriting-and-converting-to-text
- PencilKit の API（iOS 27 SDK の差分）: https://raw.githubusercontent.com/dotnet/macios/main/src/pencilkit.cs、https://miniswift.run/whats-new/pencilkit/
- インクの種類: https://developer.apple.com/documentation/pencilkit/pkink-swift.struct/inktype-swift.typealias
- WWDC22「What's new in PDFKit」: https://developer.apple.com/videos/play/wwdc2022/10089/
- WWDC25「Finish tasks in the background」: https://developer.apple.com/videos/play/wwdc2025/227/
- DictationTranscriber: https://developer.apple.com/documentation/speech/dictationtranscriber
- Xcode のシステム要件: https://developer.apple.com/xcode/system-requirements/
- Developer Mode: https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device
- 証明書: https://developer.apple.com/support/certificates/
- Xcode Cloud: https://developer.apple.com/xcode-cloud/
- iPadOS 27 の対応機種: https://support.apple.com/guide/ipad/ipad-models-compatible-with-ipados-27-ipad213a25b2/ipados

**Anthropic**
- 料金: https://platform.claude.com/docs/en/about-claude/pricing
- サブスク加入者向けの API クレジット: https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers
- 画像の入力: https://platform.claude.com/docs/en/build-with-claude/vision
- 構造化出力: https://platform.claude.com/docs/en/build-with-claude/structured-outputs、スキーマの規則: https://platform.claude.com/docs/en/build-with-claude/structured-outputs/schema-rules
- effort: https://platform.claude.com/docs/en/build-with-claude/effort

**Goodnotes**: https://support.goodnotes.com/hc/en-us/articles/7353756785679-Using-the-Pen-tool、https://support.goodnotes.com/hc/en-us/articles/7353718249231-Erasing-handwriting-and-highlighting

**規格**: CBOR（RFC 8949）、CBOR シーケンス（RFC 8742）、CBOR の型付き配列（RFC 8746）、JSON Canvas 1.0（https://jsoncanvas.org/spec/1.0/）

**第三者の資料（裏付けが弱いものは本文で【要確認】を付けた）**
- Xcode 27 が Apple silicon だけに対応: https://blakecrosley.com/blog/xcode-27-drops-intel
- ADP の日本円の料金: https://hkdocs.com/en/blog/2026/10/29/apple-developer-organization-sole-proprietor/
- 無料チームの制限: https://expo.dev/blog/apple-developer-program-explained-free-vs-paid
- SpeechTranscriber の対応ロケール: https://github.com/Averyy/apple-dev-docs/blob/main/documentation/Speech/speechtranscriber/supportedlocales.md
- ML Kit Digital Ink の対応言語: https://developers.google.com/ml-kit/vision/digital-ink-recognition/base-models
- libgit2: https://libgit2.org/docs/、GitHub REST API のリポジトリ取得: https://docs.github.com/rest/repos/repos#get-a-repository
