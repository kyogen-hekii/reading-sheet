# レーン B 作業記録 — RKTypeset（組版エンジン）と型コレクション

- 設計の正本: DESIGN.md 版 3.1
- 作業日: 2026-12-29
- 状態: `swift test` は 51 件中 50 件が通り、1 件は意図して飛ばす（SVG の書き出し）。最適化ビルド（`-c release`）でも座標は同じ。

## 1. 動かし方

mise で Swift 6.4.4（ubuntu24.04 版）が入った。Arch には無い共有ライブラリが 6 個要るので、レーン C が作ったラッパー `~/.local/share/rs-swift-compat/bin/rs-swift` を共用している。

```sh
cd Packages/RKTypeset
~/.local/share/rs-swift-compat/bin/rs-swift test --build-system native
RK_UPDATE_GOLDEN=1 … test --build-system native --filter testGolden   # 座標を意図して変えたとき
RK_SVG=/tmp/out   … test --build-system native --filter RenderTests   # 見本を SVG に書き出して目で見る
```

- **`--build-system native` が要る。** 既定のビルドシステムは、リンクのときに `LD_LIBRARY_PATH` を渡さないので落ちる（この機械だけの事情）。`native` は廃止予定なので、いずれ別の手が要る。Mac では普通に `swift test` でよいはず（未確認）。

## 2. 作ったもの

`Packages/RKTypeset` にライブラリが 2 つ。依存は Foundation だけ。

| ファイル（`Sources/RKTypeset/`） | 中身 | 設計 |
|---|---|---|
| `PrintDoc.swift` | rs-print/1 の 20 種類 | §4.9 |
| `Wire.swift` | rs-print-wire/1、対応表、`unflatten`・`flatten` | §6.7 |
| `SMD.swift` | 行内記法 | §4.10 |
| `Validate.swift` | `validate`（参照、原文の一致、保全、上限） | §6.8 |
| `Layout.swift`・`LineBreaker.swift`・`RegionLayout.swift` | `layout`・`focusLayout`・`hitTest`。禁則、囲み、ルビ、回り込み、差し込み、微調整 | §3.4、§5.1.3〜4 |
| `Region.swift` | `assembleRegion`（5 つの帯）、`stackRegions`（24pt の間隔） | §4.11 |
| `Anchor.swift`・`Reanchor.swift` | `reanchor` | §4.8、§7.7 |
| `Styles.swift`・`Metrics.swift` | rs-styles/1、文字と数式の寸法 | §7.10 |

| ファイル（`Sources/RKBible/`） | 中身 | 設計 |
|---|---|---|
| `Pattern.swift`・`Skeleton.swift` | rs-pattern/1、rs-skeleton/1、出所（塾プリント／シート）、適用の記録 | §7.4 |
| `Collection.swift` | `patterns/` の読み込み。壊れた型は採用せず理由を返す。古い版は `revisions/` から引く | §7.0、§7.4 |
| `Nominate.swift` | `nominate`（LLM を使わない分）と op `pat.nominate` | §7.5 |
| `Inventory/` | C01〜C20。全部 `candidate` なので、登録するまで清書には渡らない | §7.3 |

- **共通のテスト材料**: `Tests/RKTypesetTests/Fixtures/all20.wire.json` と `all20.print.json`。20 種類を全部含み、互いに独立に手書きした（§6.7 が求めるレーン B・C・D 共通の見本）。

**決定論性の守り方**
- 座標は全部 1/64pt の格子に載せる。2 進小数で正確に表せるので、足す順番で端数が変わらない。
- 595pt と 480pt の結果を `all20.layout-*.json` に保存し、バイト単位で比べる。別のプロセスで作った結果との比較なので、辞書の並びに頼った実装もここで落ちる。
- 差し込み・付け替えは、渡す順番を変えても同じ結果になることを試験している。
- 時計・乱数・LLM は使わない。

## 3. 要判断（設計に無い、または衝突したもの。仮に決めて先へ進めた）

| # | 内容 | 仮の扱い |
|---|---|---|
| 1 | §3.4 の `layout(printDoc, styles, width, inserts, overrides)` には、図の比率・カードの高さ・文字の寸法を渡す口が無い | 省略できる引数 `resources` を足した。§3.4 の形の呼び出しはそのまま通る。省略すると図は仮の比率で置き、`issues` に警告が出る |
| 2 | `text` アンカーの `r` の数え方が未定義（F-17） | 装飾を外した表示の文字列の上の、**Unicode スカラ値**の番号。数式は TeX、ルビは親文字だけ、出典の印は 0 文字。欄が複数ある要素は改行 1 文字でつなぐ。**notectl も同じ数え方にする必要がある** |
| 3 | 同じ `after` への差し込みの順番（F-17） | `hlc` → `iid` の順。行き先が無い差し込みは捨てず、流れの末尾に置いて警告 |
| 4 | 付け替えの「近く」の距離（F-17） | 24pt（F-17 の提案の値） |
| 5 | 語がもう同じ `bid` のブロックに無いときの `text` アンカー | 先に同じ節・リージョン全体で語を探し、無ければ元のブロックに付ける。設計は「同じ bid」を先に書いているが、語の無いブロックに下線だけが残るのを避けた |
| 6 | 問答カードの `ed.insert`（§7.7 の 5）と、§3.4 の「reanchor の op は `ink.anchor` と `obj.set` だけ」 | §3.4 を守った。`keep` に無く行き先も無いカードは余白置き場に行く。`ed.insert` にするなら `adopt` の側で行う |
| 7 | 系譜に書く問答・結論の形 | `qa:<oid>`・`concl:<oid>`・`obj:<oid>` のどれも受ける。**プロンプト（レーン D）と合わせる必要がある** |
| 8 | 「親をたどって 4 段まで」の数え方 | 親をたどれる回数が 4 回まで（最上位を含めて 5 階層） |
| 9 | `link.to` に章をまたぐ `rs://` を書けるか（§6.7 の規則 5 には無い） | 受ける |
| 10 | 文字数・個数の上限の値（§6.8） | 節 60、要素 600、1 文 2,000 字、全体 30,000 字 |
| 11 | `fig.labels` の図の中の座標（F-11 が未対応） | 図の下に「／」でつないで置く |
| 12 | `revisions/<rev>.json` の形 | `{"pattern":…,"skeleton":…}` |
| 13 | 複合ブロックの一部だけ囲んだときの `focus`、「どこが良かったか」の置き場所 | `origin.focus`（bid の並び）、`changelog[0].reason` |
| 14 | 型コレクションの置き場所（§3.3 では RKBible、ブリーフではレーン B） | 同じパッケージの別ライブラリ `RKBible` にした。移すときはフォルダごと動かせる |

**スタイルの数値は全部仮の値**（`Styles.provisional`）。M6 の較正で決める。箇条の頭を (1)(2) にしたこと（実物 H2 p.5）、大見出し（`title`）を中央に置いたこと、行末をそろえないことも仮。

## 4. RSFormat（レーン C）との継ぎ目

今は参照していない（`Package.swift` に相対パスの書き方だけ残した）。レーン C の作業中のコードを読んで、アンカーの JSON と配置の式が同じであることは目で確かめた。合流のときにすること:

- `Anchor`・`Band`・`FigPoint` を RSFormat の `Anchor` に置き換える。`ReanchorOp` は RSFormat の op に写す（JSON の形は §4.5 どおり）。
- RSFormat の `FrameSource` を `RegionLayout` と `RegionFrame` で実装する。`RegionLayout` の座標は印刷の流れの左上が原点なので、`RegionFrame.print` の位置を足す。`glyphOrigin` は `textRect(_:at:)`。
- `Issue` と `JSONValue` は両方に同じ名前の型がある。どちらかに寄せる。

## 5. していないこと・確かめていないこと

- **Core Text の寸法**: 既定の `FixedMetrics` は全角 1em などの決まった値で、実際の書体の幅ではない。端末では `TextMetrics` を Core Text と SwiftMath で実装する（Mac が要る）。書体の版が違えば折り返しも変わりうるので、2 台の座標を一致させるには同じ書体が要る。
- **スパイク S6（見た目）と P22 の実機での測定**: 未実施。参考に、この機械では 3,000 字・図 6 点が 14ms（デバッグ）、3ms（最適化）。
- **iOS・macOS でのビルド**: 未確認（Linux だけ）。
- **C01〜C20 の骨格・段（level）**: §7.3 の「構成」の要約から起こした下書き。名前・出所・構成・要素・使われ方が設計書の表と一致することは照合した。塾プリントの PDF がこのリポジトリに無いので、矩形と PDF のハッシュは空。これが埋まるまで `active` にはできない（検証で止まる）。
- **§3.4 のうち作っていない操作**: `RKTypeset.job`・`adopt`（LLM と op の書き込みが要る）、`RKBible.catalog`・`revise`・`retire`・`akapenJob`（ブリーフの担当外）。版の無い 1 周目の部分から骨格を作る経路（§7.5）も未実装。
