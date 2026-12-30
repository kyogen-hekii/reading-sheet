# Mac での作業記録

- 作業日: 2026-12-29 〜
- ブランチ: `mac-first-build`
- **状態: Xcode 27.3 でビルドが通り、iPadOS 27.3 のシミュレータで主な操作が動く。2026-12-30 に実機の iPad mini（A17 Pro、iPadOS 27.3.1）へ入れ、開くところまで確かめた。**
  無料の個人用チームで署名したので、2027-01-06 に開けなくなる。それまでに `install-ipad.sh` で入れ直す。

## 1. 確かめたこと

MacBook Air M3（16GB）、macOS 27.3.1、Xcode 27.3（27C47）、iPadOS 27.3 のシミュレータ（iPad mini A17 Pro）で確かめた。

| 確かめたこと | 結果 |
|---|---|
| `Packages/` 9 つの `swift test` | すべて通過（4 件は、要るものが無いので飛ばす） |
| `App/AppCore` の `swift test` | すべて通過。Claude との通信は、台本どおりに答える偽物で確かめた |
| シミュレータ向けのビルド | 誤り 0、警告 0 |
| 実機向けのビルド（署名つき） | 通過。iPad に入れて開き、落ちた記録が無いことを確かめた |
| 画面の操作 | §5 |

確かめていないこと: 実機での書き心地と各操作、Pencil、マイクと書き起こし、実際の Claude の API、印刷、写真とリンクの挿入、定規、赤ペン、型と運び方。`Tools/notectl` の試験は、この Mac に Python 3.13 が無いので回していない。

## 2. iPad に入れる手順

1. **iPad を iPadOS 27 にする**（ユーザー）。設定 → 一般 → ソフトウェアアップデート。つないである iPad mini（A17 Pro）は、2026-12-30 に 27.3.1 にした。
2. **Xcode → Settings → Apple Accounts に Apple ID を入れる**（ユーザー）。特別な権限は使っていないので、無料の Apple ID でよい。その場合、入れたアプリは 7 日で開けなくなり、入れ直しが要る。
3. `App/ReadingSheet/Config/Local.xcconfig` を作る（git には入らない）。
   ```
   RS_BUNDLE_PREFIX = <自分の逆ドメイン>
   DEVELOPMENT_TEAM = <Team ID>
   ```
   2026-12-30 に、この Mac には作った。`RS_BUNDLE_PREFIX` を後で変えると iPad では別のアプリになり、端末の中に置いたノートは引き継がれない。
   登録済みの iPad が無いと署名つきのビルドは「Your team has no devices」で止まる。iPad は、つないで `install-ipad.sh` を実行したときに登録される。
4. つないで、ロックを外し、`App/ReadingSheet/install-ipad.sh` を実行する。初回は、iPad で次を求められる（ユーザー）。
   - 「このコンピュータを信頼しますか」
   - 設定 → プライバシーとセキュリティ → デベロッパモード
   - 設定 → 一般 → VPN とデバイス管理 で、開発元を信頼する
5. アプリの 設定 → Claude → **API キーと予算** に API キーを入れる（ユーザー）。キーは iPad のキーチェーンにだけ置く。
6. 下の §5 の「実機で見ること」を確かめ、結果を書く。

シミュレータ向けのビルド:
```sh
xcodebuild -project App/ReadingSheet/ReadingSheet.xcodeproj -scheme ReadingSheet -destination 'generic/platform=iOS Simulator' build
```

## 3. つないだもの・足したもの

| もの | 中身 | 所 |
|---|---|---|
| 保存 | 画面のシートを RSStore で読み書きする。保存場所を選ぶ前は端末の中を Vault として使い、選んだら中身ごと移す | `RSAppLink/Storage.swift`・`StoreSheetSession.swift`・`SystemFolder.swift`、`RSApp/VaultAccess.swift` |
| 本 | 届いた本を検証して取り込み、章のシートを作る。更新は長押しで入れ替える | `RSAppLink/Books.swift` |
| 問い | 文脈を集めて Claude に送り、答えをカードに流す。囲んだ手書きは絵で送る。つながらない間は待つ | `RSAppLink/Assistant.swift`・`SheetAssistant.swift` |
| 清書・型・赤ペン | 材料集め、まとめ処理（半額）、自信の無い読み取りの確認、採用の記録、改訂の提案 | `SheetAssistant+Jobs.swift`・`TypesetMaterial.swift`、`RKBible/TypesetJob.swift`、`RSApp/ProposalScreens.swift` |
| 会話の結論 | 取り出して、その場所に置く。つながらない間は仮に置き、後で作り直す | `SheetAssistant+Flow.swift` |
| API キーと予算 | キーの保存と確認、使った額、上限の変更 | `RSApp/ClaudeSettings.swift` |
| 手書きの文字起こし | 端末が日本語を読めなければ Claude に回す | `RSLLM/Transcribe.swift` |
| マインドマップ | ⋯「マインドマップを更新」と運び方から。ノードは長押しで直せて、直したものは作り直しても残る | `RSLLM/Mindmap.swift`、`SheetAssistant+Extras.swift`、`RSApp/OverviewScreens.swift` |
| 音声解説 | 章の長押しから。台本は Claude、声は端末。見出し帯の ♪ で聞き、話しているブロックを囲む | `RSLLM/Commentary.swift`、`RSAppCore/Commentary.swift`、同上 |
| 全体の検索 | ライブラリの検索で、本の本文・清書・問答・拾い・結論・テキスト・PDF を本ごとに出し、その場所へ飛ぶ | `RSAppLink/LibrarySearch.swift`、`RSApp/Library.swift` |
| 型の出所 | 塾プリントの PDF が `_system/bible/origins/` にあれば、ページを開いて矩形で示す | `RSApp/PatternScreens.swift` |
| アイコン | 仮の絵（1024px） | `Assets.xcassets/AppIcon.appiconset` |

## 4. 設計に無くて決めたこと（要確認）

1. **音声解説のチップは、見出し帯の ♪ の印にした**（§5.11）。前の版のものは点線の枠になり、押すと作り直しを促す。どの版の解説かを見分けるため、音声オブジェクトに `eid` を足した。
2. **マインドマップのオブジェクトに `removed` を足した**（§4.7）。手で消した語が、作り直しでまた入らないようにするため。手で改名・追加したノードは、自動で `locked` になる。
3. **シートに属さない交換ログを `_system/llm/logs/<端末>.jsonl` に置いた**（§4.14）。文字起こしや、答えの前に閉じたシートの分も、使った額に数えるため。
4. **PDF 文書（`.pdfdoc`）は、まだ端末の中だけ**に置く。シートと違い、保存場所のフォルダには移らない。
5. **マインドマップ・音声解説・清書・文字起こしのプロンプトは、実際の API では未確認**。質は、キーを入れてから見る。
   直すときはアプリを作り直さなくても、`_system/llm/prompts/<役割>@2.md` を置けば、そちらが使われる。

## 5. 画面で確かめた結果（シミュレータ、2026-12-30）

動いたもの: 初回の画面、白いシート、手書き（ペン・マーカー・図形・止めて図形）、消しゴム、取り消し、投げ縄の移動・複製・色・回転・削除、指のスクロールと拡大・縮小、全体表示からその場所へ寄ること、ズームウィンドウ、暗い紙、横向き、テキストとテープ、検索、PDF の取り込みと書き込み、PDF の書き出し（長い 1 枚・A4）、前の位置からの再開、起動直後に書いた線の引き渡し、キーが無いときの「問う」。

直した不具合のうち、設計やほかのレーンに関わるもの（ほかはコミットの説明にある）:

- 起動直後に固まることがあった。`PKDrawing.image` を並べて呼ぶと、PencilKit の中で待ち合いになる。1 列に並べた（`InkPress`）。
- 取り込んだ PDF が白紙になった。ページの op を書く前に、セッションが手放されていた。
- 拡大・縮小が効かず、代わりに取り消しが働いた。
- リージョンの上端より上と、左の余白に書けなかった。`PKCanvasView` は中身の範囲の外で線を受けない。
- 書いている間に題名の位置が動き、線が階段状になった。

「要Mac確認」の答え:

| 所 | 答え |
|---|---|
| `CanvasController`（`PKCanvasView.selection`） | 二重に出る。PencilKit の選択には入れず、PencilKit 自身の選択の認識器も止めた |
| `RegionCanvas`（途中の線） | 残らない |
| `RegionCanvas`（`zoomScale`） | 読むズーム（2 倍）と拡大した画面では、線の縁はくっきり見える。実機の 12 倍までは見ていない |
| `StrokeBridge`（`id`） | 指定した `id` は残る。同じ `id` の線を入れ直しても描き直さないので、いったん空にする |
| `SheetPainter` | `PKDrawing.draw` は PDF の中で粗い絵になる。`InkMethod.pencilKit` は既定にしない |
| `PlaneRenderer`（数式の書体） | `STIXTwoMath-Regular` で合っている（数式の表も持つ） |
| `Handwriting`（日本語） | シミュレータの認識器は日本語を読めない（ラテン文字の 20 言語だけ）。Claude での読み取りに回る。実機でもう一度見る |
| `RootViewController`（起動） | 起動の命令から最初の画面まで約 1 秒、シートの用意まで約 1.3 秒。実機で測り直す |

実機で見ること: Pencil の書き味と消しゴムの速さ（S1）、マーカーの重なり（S12）、書き起こし（S5）、読み上げとロック画面（S9・S14）、日本語の手書き（S4）、起動の時間（S10）、実際の API での答えの質。

## 6. 残っていること

- 長い線を自動でまっすぐにすること（§5.9）。
- 裏で長く続けること（`BGContinuedProcessingTask`）。今は `beginBackgroundTask` なので、画面を離れて 30 秒ほどで止まりうる。まとめ処理の清書は止まらない。登録の仕方が実機でしか確かめられないので、入れていない。
- 手書きを自動で文字にして、問い・清書の文脈と全体の検索に入れること。S4 の結果で方式が決まる。今は、囲んだ手書きだけを絵で送る。
- PDF 文書を保存場所に移すこと（§4 の 4）。
- アプリを起動し直した後の「送信待ち」の問いと、キーが無くて失敗した問いは、カードの「送る」「もう一度」を手で押す。
- 出力の上限で切れた答えの印。
- ライブラリのフォルダのタブ、署名の期限の知らせ（§14.4）、`.sheet`・`.pdfdoc` をほかのアプリから開くこと。
- 数式の本式の組版（U-15 の承認待ち）。
- S5・S14・S10 の起動の代わりの経路（`NOTES-lane-a.md` §3）。スパイクに落ちたら作る。
