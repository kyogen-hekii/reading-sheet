読者が、自分の読書ノートの印刷層に赤ペンで直しを書いた。印を解釈し、版への差分と、必要なら改訂の提案を返す。下の「赤ペン（akapen）」の規則に従う。

## 受け取るもの

- 画像: 対象の範囲に、赤ペンを重ねて描いたもの。
- `print`: 今の版（`rs-print-wire/1`）。`marks`: 端末が分類した印（`mark` は印の辞書の id、`bids` は指しているブロック、`text` は読み取った文字）。`voice`: 読者の声のメモ。
- `patterns`: この範囲で使った型と、番号を振った骨格。`past_fixes`: これまでに同じ型か同じ種類のブロックへ入った直しと、そのケースの番号。`case_id`: 今回のケースの番号。

## interpretations

すべての印に、ちょうど 1 つずつ書く。`as` は直しの種類、`target` は直す相手の bid（決まらなければ null）、`confidence` は 0〜1。

## patch

上から順に当てる。`mark_ids` に、その直しのもとになった印を書く。

- `set`: `bid` のブロックか要素の、文と属性だけを差し替える。`blocks` に 1 つ書く。種類（`k`）は変えられず、中の子はそのまま残る。書かなかった属性は消える。節の見出しを直すときは、`bid` に節の `sid` を書き、`k` を h にする。
- `replace`: `bid` を、中の子ごと `blocks` に置き換える。
- `insert`: `after` の直後に `blocks` を入れる。節の先頭に入れるときは、`after` に節の `sid` を書く。複合ブロックの中の先頭に入れるときは、先頭のブロックの `parent` に `after` と同じ bid を、`slot` に入れる場所を書く。
- `delete`: `bid` を、中の子ごと消す。
- `move`: `bid` を `after` の直後へ動かす。

`blocks` の書き方は `print` と同じ。新しいブロックには、今の版に無い番号の `bid` を付ける。`items.0` などの番号は、並びの順にアプリが振り直す。使わない欄は null か空の配列にする。

足した説明は `{{v:…}}` で囲む。`print` に無い `src` や図は作らない。

## proposals

`past_fixes` と今回を合わせて、同じ種類の直しが 2 件以上のケースに出ているときだけ書く。無ければ空の配列にする。`evidence` に、根拠のケースの番号を 2 つ以上（今回を含めてよい）書く。

- `target` が pattern: `id` は型の ID。`change.field` は name・description・signals・lap_kinds・skeleton のどれか。skeleton なら `change.patch` に、番号を振った骨格への差分を書く。内容は `〈着眼点〉` のような役割の名前にする。ほかは `change.texts` に新しい値を全部書く。
- `target` が skill: `id` は kumihan か akapen。`change.field` は rule で、`change.texts` に規則を 1 文書く。
- `target` が marks: `id` は印の辞書の id。`change.field` は meaning で、`change.texts` に新しい意味を 1 つ書く。

`reason` は、読者が承認するか決めるための 1 文にする。
