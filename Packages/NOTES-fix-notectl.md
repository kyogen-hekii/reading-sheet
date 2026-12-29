# 修正の作業記録 — notectl の試験 3 件（レーン H の在庫変更への追随）

- 作業日: 2026-12-29
- ブランチ: `fix-notectl-c06`（main の 080376d から）
- 結論: **データ（C06 の骨格）が正しく、試験が古かった。** 直したのは `Tools/notectl/tests/test_bible_flow.py` だけで、在庫・notectl 本体・DESIGN.md は変えていない。

## 1. 原因

落ちた 3 件の原因は 1 つではなく、2 つだった。どちらもコミット 2b5a4a6（レーン H）による。

| 落ちた試験 | 原因 |
|---|---|
| `test_skeleton_problems` の `blocks[0].repeat` と `blocks[1].items[0].cond_smd` | C06 の骨格の並びが `callout → cases` から `cases → callout → cases` に変わった。試験は 0 番を `callout`、1 番を `cases` と決め打ちしていた |
| `test_commit_refuses_broken_patterns` | 骨格の並びとは関係ない。在庫が `active` になり、版の写し `revisions/1.json` が最初から付いた。試験は「断られたら `revisions/1.json` は無い」を確かめていた |

切り分け: リポジトリの写しの上で、C06 を部分的に変更前へ戻して `test_bible_flow.py` を走らせた。

| C06 の状態 | もとの 3 件のうち落ちるもの |
|---|---|
| 今のまま | 3 件 |
| `skeleton.json` だけ変更前 | `test_commit_refuses_broken_patterns` だけ |
| `revisions/` だけ無し | `test_skeleton_problems` の 2 件だけ |
| 両方 | 無し |

## 2. データが正しいとした根拠

- **実物（H1 p.3〜4 を画像にして目視。PDF の sha256 は在庫の `doc_sha256` と一致）**: (1)、(2) の後、「(3) … のとき」の見出しと**同じ行**に「（ツボ!） 液体が蒸発できる空間があるかないかに注目、場合分けする。」がある。その下に ❶（空間があるとき、p.3）と ❷（空間がないとき、p.4）が続く。ツボは (1)(2)(3) の前には無く、❶❷ を分ける着眼点である。p.5 にツボは無い。
- **§0.6 の H1 p.3 の行**: 場合分け (1)(2)(3)、容器図、ツボ、❶ の順に挙げており、実物と合う。同じ表の p.4 の行に ❷ がある。
- **§7.3 の表の C06 の行**: 「`callout`(着眼点) → `cases`((1)(2)(3)。…)」で、**今のデータとは合わない**（古い試験の側と合う）。ただし同じ節に「骨格（skeleton）と出所の矩形（bbox）は、M6 で `pattern_extract` が実物のページ画像から作る」とあり、表の列名も「構成（骨格の要約）」である。要約と実物が違うときは実物を採る、と読んだ。レーン H の判断（NOTES-lane-h.md §3）と同じ。

## 3. 直したこと

1. `test_skeleton_problems`: 指す番号を今の並びに合わせた（`callout` は 1 番、`cases` は 0 番）。確かめる規則は同じ。
2. `test_commit_refuses_broken_patterns`: 「写しが無いこと」の代わりに、断られた前後で型のフォルダの全ファイルが変わらないことを確かめる。
3. `test_commit_makes_a_revision`（**落ちてはいなかった**）: 最初の commit は「写しの無い型から写しを取る」経路の試験だったが、写しが付いてからは何もせずに通っていた。先に写しを外し、写しを取った旨の表示も確かめるようにした。この経路を通る試験はほかに無い。

## 4. 検証

| 対象 | 結果 |
|---|---|
| `Tools/notectl` の pytest | 130 件すべて合格（修正前は 3 件が失敗） |
| `Packages/RKTypeset` の `swift test` | 45 件、失敗 0。`testRenderSamples` の 1 件は `RK_SVG` を指定したときだけ動く試験なので飛ばされる |
| `Packages/RKBible` の `swift test` | 9 件すべて合格。`RK_MATERIALS` でレーン H の `Materials/` を指し、実物 PDF との照合も走らせた |

- Swift は Linux で `rs-swift test --build-system native`（NOTES-lane-b.md §1）を使った。iOS・macOS では試していない。
- 直した試験が見張りになっていることを、写しの上で notectl を壊して確かめた（`repeat` の検査を外す、写しを取らない、断る前に書く）。どれも、直した試験が落ちる。

## 5. 要判断

- **DESIGN.md が C06 の古い並びのまま**: §7.3 の表の C06 の行と、§7.4 の `skeleton.json` の例・`description` の例が `callout → cases` になっている。今回のような取り違えのもとになるので、直すか「表は要約で、骨格の正本は在庫」と書き添えるのがよい。設計の正本なので、ここでは触っていない。レーン H が骨格を直したほかの 5 件（C02・C03・C08・C11・C14）も、NOTES-lane-h.md §3 によれば表と違う。
