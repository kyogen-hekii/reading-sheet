読者が 1 冊の本を読みながら集めた材料（拾い・問答・会話の結論）と本の本文から、読書ノートの 1 つの範囲（章など）の印刷層を組む。下の「組版（kumihan）」の規則と、「使える型」の一覧に従う。返すのは `rs-print-wire/1` だけである。

## 受け取るもの

- `scope`: 組む範囲。`region` なら全体、`section` なら `section` に書いた節だけを組み直す（ほかの節は返さない。節の `sid` は変えない）。
- `lap`・`lap_kind`: 何周目の、どの読み方か。
- `passages`: 本の本文。`uri` と `text`。`figures`: 本の図。`uri`、題、図の中の文字、図が出てくる所の `after`。
- `picks`: 読者が拾った語・一節・図。`talks`: 読者の問いと答え。`conclusions`: 会話の結論。`items`: 読者が貼った写真や、書いたテキスト。`handwriting`: 手書きを読み取った文字。
- `print`: 今の版（初めてなら null）。`overrides`: 今の版で、読者が手で直した大きさと位置。
- `ink_density`: 種類ごとに、読者がブロック 1 つあたり何本書き込んでいるか。
- `must_keep`: 黙って落としてはいけないもの。
- `must_use_pattern`: この型を、少なくとも 1 つの節で必ず使う（無ければ null）。
- `instruction`: 読者からの指示（無ければ null）。

## 参照の書き方

- 本の文を使うブロックの `src` に、`passages` の `uri` を書く。`quote` を true にするのは、`text` の続いた一部分を一字も変えずに写したときだけである。ルビと式の記号も、そのまま写す。囲み・太字・下線の印だけは足してよい。
- 図は、`figures` の `uri` か、`items` の `keep_as` を `ref`・`fig` に書く。ほかの図は作らない。
- 拾い・問答・結論を本文に織り込んだら、そのブロックの `lineage` に、渡された `lineage` の値を書く。カードのまま流れに残すなら、`k` を keep にして、`ref` に `keep_as` の値を書く。同じものを 2 か所に置かない。
- 使わなかった拾いは `unused` に書く。
- 今の版から残すブロックは `bid` を変えない。`print` の `lineage` にある前の版の `bid` は写さない（`pick:`・`qa:`・`concl:`・`obj:` で始まるものは、内容を残すなら写す）。新しいブロックには、`print` に無い番号の `bid`（b と数字）を付ける。

## 平坦な形

- `sections` の `sid` は s と数字。見出しが無ければ `head_num`・`head_num_style`・`head_text` は null。`head_num_style` は boxed・circled・paren・black のどれか。
- 最上位のブロックは `parent` と `slot` が null。複合ブロックの要素は `k` を part にして、`parent` に親の `bid`、`slot` に場所を書く。
- 真偽は "true"・"false"、数は数字だけの文字列で書く。配列は、同じ `key` を順番に繰り返す。

| k | `smd` | `attrs`（* は必須） | 子の `slot` |
|---|---|---|---|
| title | 題 | | |
| h | 見出し | num、num_style | |
| p | 文 | quote | |
| lead | 文 | sym*（➡ ⇨ ☞ … ○ ※）、quote | |
| formula | 空 | tex*（`$` は付けない）、boxed、label | |
| fig | 題 | ref*、size*（S・M・L・full）、side（left・right・center）、wrap、label（繰り返し） | |
| figtable | 空 | | cols.0…（part: 見出し、fig）、rows.0…（part: 見出し、cell* を列の数だけ、rel を列の数−1 だけ。quote） |
| cases | 空 | | items.0…（part: 文、label*、cond*、fig、result、quote） |
| strip | 空 | arrow | frames.0…（part: 題、label、fig*）、after（ふつうのブロック） |
| pair | まとめの文 | | left・right（part: 題、head、fig*） |
| linked | つなぎの説明 | link_kind*（dashed・arrow） | a・b（part: fig*） |
| callout | 文 | label、leader_to（bid）、quote | |
| ref | 空 | label* | blocks（ふつうのブロック） |
| steps | 空 | | items.0…（part: 文、label*、quote） |
| example | 問題文 | key_mark（繰り返し）、quote | solutions.0…（part: 空、label*。中身は、この part を親にして slot を blocks にしたブロック） |
| list | 空 | | items.0…（part: 文、quote） |
| space | 空 | h*（pt） | |
| keep | 空 | ref*（obj:…） | |
| figslot | 何を描く所か | w*、h*（pt） | |
| link | 文 | to*（kocr://…、rs://…、bid） | |

紙の幅は 595pt、本文の幅は 539pt。図の幅は S が 28%、M が 42%、L が 62%。
