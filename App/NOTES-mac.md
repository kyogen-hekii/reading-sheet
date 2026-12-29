# Mac での作業記録

- 作業日: 2026-12-29 〜
- ブランチ: `mac-first-build`
- **状態: 部品はすべて画面につながった。Xcode でのビルド・シミュレータ・実機は、まだ 1 度も試していない。**
  この Mac（MacBook Air M3、16GB）は macOS 14.5 で、Xcode 27 は macOS 26.6 以降でしか動かないため。macOS の更新と Xcode の導入は、ユーザーが行う。

## 1. 確かめたこと

Swift 6.4.4（Linux、公式の Docker イメージ）で確かめた。

| 確かめたこと | 結果 | 何が言えるか |
|---|---|---|
| `Packages/` 9 つの `swift test` | すべて通過 | 部品は動く |
| `App/AppCore` の `swift test` | 205 件、すべて通過 | 判断と、保存・本・Claude のつなぎは動く。Claude との通信は、台本どおりに答える偽物で確かめた |
| iOS のモジュール・コントロール・殻の型検査 | 誤り 0、警告 0 | 公開ドキュメントから作った写しと型が合う。**Xcode で通る証明にはならない**（`NOTES-lane-a.md` §2） |
| `pbxcheck.py` | 通過（部品 36、ターゲット 2） | 参照切れが無い |

確かめていないこと: Xcode でのビルド、画面の見た目、Pencil、音声、実際の API の呼び出し。`Tools/notectl` の試験は、この Mac に Python 3.13 が無いので回していない（notectl と、その試験が読むファイルは変えていない）。

## 2. Mac を更新した後の手順

1. **macOS を 26.6 以降にする**（ユーザー）。先に Time Machine などでバックアップを取る。
2. **App Store から Xcode 27 を入れて、1 度開く**（ユーザー）。iOS 27 のプラットフォームも入れる。2026-12-29 の空きは約 38GB で、macOS の更新と Xcode を合わせると足りないおそれがある。先に空けておく。
3. **Xcode → Settings → Accounts に Apple ID を入れる**（ユーザー）。Team ID はここで分かる。
4. `App/ReadingSheet/Config/Local.xcconfig` を作る（git には入らない）。
   ```
   RS_BUNDLE_PREFIX = <自分の逆ドメイン>
   DEVELOPMENT_TEAM = <Team ID>
   ```
5. シミュレータ向けにビルドする（スキームは、Xcode で 1 度開くと自動で作られる）。
   ```sh
   xcodebuild -project App/ReadingSheet/ReadingSheet.xcodeproj -scheme ReadingSheet -destination 'generic/platform=iOS Simulator' build
   ```
   誤りが出やすいのは、写しを手で書いた `Shared/`・`Controls/`（App Intents・WidgetKit）と、actor の隔離。
6. **iPad**: iPadOS 27 にして、設定 → プライバシーとセキュリティ → デベロッパモード を入れる（ユーザー）。つないだ iPad を選んで実行する。初回は、設定 → 一般 → VPN とデバイス管理 で開発元を信頼する。
7. アプリの 設定 → Claude → **API キーと予算** に API キーを入れる（ユーザー）。キーは iPad のキーチェーンにだけ置く。
8. `NOTES-lane-a.md` §5 の 13 か所を確かめ、下の §5 に結果を書く。続けて S1・S2・S1(c)。

- つないである iPad は、USB の機種名（iPad16,2）から iPad mini（A17 Pro）とみられる（U-14）。iPadOS の版は、ここからは読めない。
- Mac でもコアの試験ができる: `swift test --package-path App/AppCore`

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

## 5. 実機での結果

まだ無い。`NOTES-lane-a.md` §5 の 13 か所と、S1・S2・S1(c) の合否をここに書く。

## 6. 残っていること

- 裏で長く続けること（`BGContinuedProcessingTask`）。今は `beginBackgroundTask` なので、画面を離れて 30 秒ほどで止まりうる。まとめ処理の清書は止まらない。登録の仕方が実機でしか確かめられないので、入れていない。
- 手書きを自動で文字にして、問い・清書の文脈と全体の検索に入れること。S4 の結果で方式が決まる。今は、囲んだ手書きだけを絵で送る。
- PDF 文書を保存場所に移すこと（§4 の 4）。
- アプリを起動し直した後の「送信待ち」の問いと、キーが無くて失敗した問いは、カードの「送る」「もう一度」を手で押す。
- 出力の上限で切れた答えの印。
- ライブラリのフォルダのタブ、署名の期限の知らせ（§14.4）、`.sheet`・`.pdfdoc` をほかのアプリから開くこと。
- 数式の本式の組版（U-15 の承認待ち）。
- S5・S14・S10 の起動の代わりの経路（`NOTES-lane-a.md` §3）。スパイクに落ちたら作る。
