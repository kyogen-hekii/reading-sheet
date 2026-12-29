# レーンA 作業記録 — iOS アプリ本体

- 設計の正本: DESIGN.md 版 3.2
- 作業日: 2026-12-29
- 部品をつないだ後の状態は `NOTES-mac.md` にある。§6 と §7 は、それに合わせて直した。
- **状態: Xcode でのビルドと実機での動作は、どちらも 1 度も確かめていない。** この機械（Linux）には Xcode も Apple の SDK も無い。確かめたのは次の 3 つだけ。

| 確かめたこと | 結果 | 何が言えるか |
|---|---|---|
| `AppCore`（Foundation だけの部分）の `swift test` | 205 件すべて通過 | 判断のロジックは動く |
| iOS のモジュール 7 つ・コントロール・アプリの殻の型検査 | 誤り 0、警告 0 | 公開ドキュメントから作った写しと、型が合う |
| `project.pbxproj` の構造の検査 | 通過（部品 36、ターゲット 2） | 参照切れが無い。Xcode で開けることは未確認 |

## 1. 構成

```
App/
  AppCore/       Foundation だけ。Linux で試験できる（RSCanvasCore・RSObjectsCore・RSSpeechCore・RSAppCore・RSAppLink）
  AppModules/    iOS だけ（RSCanvas・RSObjects・RSSpeech・RSExport・RSPDF・RKListen・RSApp）
  ReadingSheet/  アプリの殻: AppDelegate・Info.plist・App Intents・コントロール・Xcode プロジェクト
  Tools/typecheck/  Linux での型検査
```

§3.2 の継ぎ目は `Package.swift` の依存で守っている。ReadingKit（RKTypeset・RKBible・RSFlow）を import するのは RSAppCore と RSApp だけで、RSCanvas・RSObjects・RSSpeech・RSExport・RSPDF はどれも依存に持たない。RSStore・RSLLM・RKSheet・RKBooks・RSSearch を使うのは、RSAppLink と RSApp だけ。

| モジュール | 行数（コア＋iOS） | 中身 | 設計 |
|---|---|---|---|
| RSCanvas | 2,272＋2,157 | 5 層のステージ、章リージョン単位の仮想化、PencilKit の差分から op、消しゴム、選択と変形、図形補正、マーカーの重なり、起動用キャッシュ、ズームウィンドウ、手書きの読み取り | §3.6、§4.6、§4.8、§5.1.3、§5.9 |
| RSObjects | 726＋339 | 12 種の描画・作成・配置、文字の編集、切り抜き、貼り付け・ドロップ・写真・カメラ・ファイル | §4.7、§5.7 |
| RSSpeech | 335＋727 | 端末内の書き起こし、読み上げと書き出し、再生、録音、音の経路 | §5.6、§8.4 |
| RKListen | （RSAppCore に含む）＋223 | 章の音声の用意、再生、拾い、ロック画面の表示と操作 | §5.5 |
| RSExport・RSPDF | （RSCanvasCore に含む）＋411 | ベクタ PDF・PNG・サムネイル・`view/`・印刷、PDF の読み取り・検索・スキャン | §4.12、§4.15、§5.9 |
| RSApp | 3,589＋6,017 | 画面 A〜H、状態遷移、問う・聞く・拾う・清書・運び方・型・ライブラリ・設定、起動 | §5、§7、§15 |
| RSAppLink | 1,817 | 保存（RSStore）・本（RKBooks）・Claude（RSLLM・RKBible）・全体の検索（RSSearch）を、画面の口に合わせる | §3.3、§4、§6、§8 |
| 殻 | 114 | 起動、窓、`PickIntent`・`AskIntent`、コントロール 2 つ | §3.3、§8.4 |

## 2. 動かし方

```sh
# コアの試験
~/.local/share/rs-swift-compat/bin/rs-swift test --build-system native --package-path App/AppCore
# iOS のコードの型検査（引数にモジュール名を並べると、それだけ）
App/Tools/typecheck/check.sh
```

型検査は初回だけ、Apple の公開ドキュメント（JSON）を取りに行く。取ったものと写しは git に入れていない。

**Mac での最初の手順**
1. `App/ReadingSheet/Config/Local.xcconfig` を作り、`RS_BUNDLE_PREFIX` と `DEVELOPMENT_TEAM` を書く（git には入らない）。
2. `App/ReadingSheet/ReadingSheet.xcodeproj` を開く。開けなければ、iOS アプリとウィジェット拡張のターゲットを新しく作り、`App`・`Shared`・`Controls` のフォルダと `../AppModules` のパッケージを入れる。殻は 114 行なので作り直しは軽い。
3. `要Mac確認` で検索し、§5 の表と突き合わせる。

**型検査の限界**: 写しは手で選んだ約 330 の型だけで、`@available`、actor の隔離の一部、Objective-C の細かい規則までは再現していない。通っても SDK でのビルドが通る証明にはならない。App Intents・SwiftUI・WidgetKit の写しは一部を手で書いたので、`Shared/`・`Controls/` は特に疑ってよい。

## 3. スパイクの切り替え点

実機で不合格になったら変える所。ほかのコードは触らずに済む作りにしてある。

| スパイク | 本命 | 代わり | 切り替える所 |
|---|---|---|---|
| S1 同一性 | `PKStroke` の `id` を `sid` にする | 作成時刻・乱数の種・点の数で突き合わせる | `CanvasPlan.identity`（変換は `StrokeBridge`） |
| S1 (b) 部分消去 | PencilKit の消去パスを毎コマ掛ける | 消している間は隠すだけにし、離したときに分ける | `CanvasPlan.erase` |
| S2 5 層の同期 | キャンバスを毎コマ合わせる | スクロールとズームの間だけ写しに替える | `CanvasPlan.motion` |
| S10 メモリ | キャンバス 2 組＋前後を待機 | 1 組、待機なし | `CanvasPlan.limits` |
| S4 日本語の手書き | `PKStrokeRecognizer` | LLM の文字起こし | `Handwriting.readsJapanese` を見て `Assistant.transcribe` に回る（`convertToText`） |
| S9 裏での再生 | ファイルに書き出して再生 | その場で読み上げる（`Speaker.speak`） | `RKListen/ChapterAudio.swift`・`ChapterPlayer.swift`。**代わりの経路は部品だけで、章の再生にはつないでいない** |
| 書き出しのインク | 自前の輪郭（必ずベクタ） | PencilKit に描かせる／画像にする | `InkMethod` |

- まとめて代わりにするときは `AppServices.canvasPlan = .fallback`。
- **S10 の起動の代わり**（`frame.png` にペンのインクも焼き込み、空のキャンバスで始める）は、切り替えを用意していない。直す所は `CanvasController.bootstrap`（`includesPen`）と `QuickCanvasView`。
- **S14 の代わり**（通知のアクション「拾う」）は未実装。入れる所は `Notifier`。
- **S5 の代わり**（`SpeechTranscriber`、旧来の `SFSpeechRecognizer`）も未実装。今は `DictationTranscriber` だけで、替える所は `RSSpeech/Dictation.swift` の中に閉じている。

## 4. 要判断（仮に決めて先へ進めた）

影響の大きい順。

1. **iOS 27 の PencilKit では、鉛筆などの線を inkc から完全には復元できない**（§4.6）。`PKStroke.RenderState` で読み書きできるのは `grainOffset` だけで、座標系の説明も無い。粒の見た目がわずかに変わりうる。気になるなら、`PKDrawing` の生データを並べて保存する必要がある。
2. **消しゴムが効くのは、キャンバスを割り当てたリージョンだけ**（§3.6）。画面に 3 つ以上のリージョンが見えているとき（縮小表示など）、3 つめ以降は消せない。
3. **清書は「頼む」とすぐ動く**（§5.8）。予算を超えるときだけ確かめる。3 操作に収めるため、別の「実行」は置いていない。1 つの窓で一度に 1 件で、シートを離れるとプレビューは閉じる。
4. **版の採用はリージョン単位**（§7.7）。節ごとの採用はできない。比べ方は、前後の切り替え（重ね合わせではない）。
5. **状態遷移を §5.3 の表より広げた**。答えや清書を待つ間も、書く・問うを続けられる。
6. **保存場所を選ぶ前は、端末の中の `Application Support/RSVault` を Vault として使う**。書くのはいつも RSStore で、フォルダを選んだら中身ごと移す。`LocalSheetSession`（`vaultID` は `"local"`）は、PDF 文書だけに残る。
7. **名前と Bundle ID**（U-22 が未決）。`com.example` と、型・活動の ID の `jp.readingsheet.*` は仮。公開後に変えると、書類の関連付けが切れる。
8. **PDF 文書にも `sheet.json` を置く**（§4.12）。`SheetPackage` が必須とするため。`page.add`・`page.move` には `order` を足した。ID は `pdf-<sha の先頭 16 桁>` と `pg-src-<番号>`、抜粋の URI は `pdfdoc://<文書>/p/<ページ>`。
9. **聞いた章の記録は `sheet.set` の `heard.<周回>.<章>`**。設計に op が無い。運び方の事象はこれから作る。
10. **問答カードの置き場所を決める計算**が、レーン E の `RKSheet.insertPosition` と重なる（`AskCard.begin`）。合流のときに片方へ寄せる。
11. **赤ペンの「反映済み」**は、版の `inputs.marks`（提案の項目）で見る。無ければ、版の時刻より前に書いた赤ペンを反映済みとみなす。レーン D・F と合わせる必要がある。
12. **要素の保存形式 `rs-element/1`**（`_system/elements/<id>/` に `element.json`・`ink.inkc`・`assets/`・`thumb.png`）と、**録音の開始時刻 `t0`**（音声オブジェクトの項目。線との対応に使う）は、設計に無いので決めた。
13. **レーン C の RSFormat に、読むだけの項目を 2 つ足した**（`UndoStack.undoable`・`redoable`。undo の履歴の表示用）。RSFormat の試験 85 件は通ったまま。
14. **2 つの窓で同じシートを開いたとき**、運び方を動かすのは先に開いた窓だけ。

細かい補い: 「白いシートを作る」（本に結び付かないシート。`memo-<乱数>`）、書き出しの A4 分割の位置、カードの色と見出しの文言、問いを確かめる前の状態を `queued` で持つこと、本の出所が無いブロックの URI `rs://sheet/<id>/r/<rid>/b/<bid>`。

## 5. 要Mac確認

コードの中に `// 要Mac確認` を付けた所と、そこに書ききれないもの。
シミュレータで分かった答えは `NOTES-mac.md` §5 にある。

| 所 | 確かめること | スパイク |
|---|---|---|
| `StrokeBridge` | `grainOffset` の座標系、`mask` が変形前の座標か、`id` を指定した線がそのまま残るか | S1 |
| `EraseSession` | `erasingPath` の後の線の `id`、マスクと分割のどちらになるか、2,000 本での速さ | S1 |
| `RegionCanvas` | `zoomScale` の代入でくっきり描けるか。図形補正で描画を打ち切ったとき、途中の線が残らないか | S1・S2 |
| `CanvasController` | `PKCanvasView.selection` に入れると、システムの選択の枠やメニューが二重に出ないか | S1 |
| `ZoomWindowView` | 1 画ごとの撮り直しで、ちらつかないか | — |
| `MarkerGroups` | 同じ `renderGroupID` のマーカーが、重なっても濃くならないか | S12 |
| `Handwriting` | `supportedLanguages` に日本語があるか | S4 |
| `Dictation`・`Microphone` | 確定までの時間、モデルを残すときのメモリ、100ms 未満のバッファが効くか、語彙のヒントの効き | S5 |
| `Speaker`・`FilePlayer`・`NowPlaying` | 書き出しの終わりの合図、ロック中の再生、操作の呼ばれるスレッド | S9 |
| `Shared/Intents.swift` | 再生中にロック画面から拾えるか（アプリのプロセスで動く設定にしてある） | S14 |
| `SheetPainter` | `PKDrawing.draw` が PDF の中でベクタになるか。なるなら `InkMethod.pencilKit` を既定に | — |
| `PlaneRenderer` | 数式の書体 `STIXTwoMath-Regular` の名前 | S6 |
| `RootViewController` | 起動から書けるまで 1.0 秒（P1）。区切りは Instruments で測れるようにしてある | S10 |

## 6. ほかのレーンとの継ぎ目

つなぎは `RSAppLink` にまとめた。画面は `RSAppCore/Ports.swift` の口だけを見る。

| 口 | 入れたもの | PDF 文書（シートでないもの）では |
|---|---|---|
| `AskService`・`JobService`・`FlowActionHandler` | `SheetAssistant`（`AppServices.helper(for:)`。シートごとに 1 つ） | 問いは「送信待ち」としてページに残り、清書は使えないと伝える |
| `BookSource` | `BookShelf` | — |
| `SheetSession` | `StoreSheetSession` | `LocalSheetSession` |
| 手書きの文字起こし・API キーと予算 | `Assistant`（アプリに 1 つ） | 同じ |

## 7. していないこと

**レーン A の範囲で、まだ無いもの**
- 線の種類（破線・点線。U-28）→ 後で実装した。`Packages/NOTES-decisions-2.md`
- PDF のシステム標準の検索（`UIFindInteraction`）。代わりにシート内検索の一覧を出す
- Focus（読む幅の画面）からの「拾う」と、書くこと
- 清書などを裏で長く続けること（`BGContinuedProcessingTask`）。今は `beginBackgroundTask` だけ
- `.sheet`・`.pdfdoc` をほかのアプリから開くこと（種類の宣言だけ。PDF は開ける）
- ライブラリのフォルダのタブ
- 署名の期限の知らせ（§14.4）、Pencil のダブルタップでの「拾う」
- 数式の本式の組版（SwiftMath。U-15 の承認待ち）。今は 1 行の簡易表示
- `CoreTextMetrics` は `font.family` を見ない（書体は `FontBook` の決め打ち）
- 暗い紙でも、PDF のページは白いまま

**ほかのレーンを待つもの**
- 手書きの検索の索引、Kindle のスクリーンショットの照合（レーン G）
- 版の無い部分から型を作ること、塾プリントの候補の登録（レーン H）

**測っていないもの**: P1〜P24 の速さとメモリは、すべて実機待ち。
