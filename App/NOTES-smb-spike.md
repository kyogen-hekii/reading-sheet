# SMB 共有スパイク（Issue #1 ステップ 1）

- 作業日: 2026-12-31
- 対象: iPad アプリから Samba ライブラリ `/srv/data/books` を走査・読み取りする経路
- **状態: ローカルフォルダでの代替検証は通過。SMB 実物・実機固有の部分は未検証。ステップ 2 へ進む前に、図・音声・ページ画像の置き方を決める必要がある。**

## 1. 結論

SMB をアプリが直接話す経路は使わない。iPadOS の Files / `UIDocumentPickerViewController` に乗せる。

1. ユーザーが Files 内の SMB 共有で `books` フォルダ（`books/<book_id>/` を含むフォルダ）を選ぶ。
2. アプリは選ばれたフォルダのセキュリティスコープ付きブックマークを保存し、起動時と前面復帰時に解決する。
3. ブックマークから得た URL を、ノートの Vault とは別の「本の配送ルート」として `BookLibrary` に渡す。
4. 走査・検証・取り込みは必ず裏のキューで行う。共有が消えたときは「空」とは別に「届かない」として扱い、次の走査で復帰を待つ。
5. 読み取りは `NSFileCoordinator` 経由にそろえる。大きなファイルの読み取りで画面を止めない。

Apple の公式資料では、iOS 13 以降のフォルダピッカーはフォルダのセキュリティスコープ付き URL を返し、その配下を再帰的に読めること、その URL をブックマークに保存して次回起動時に解決できることが示されている。WWDC19 の File Management の講演では、iOS 13 で SMB サーバーが Files / document picker から使えること、SMB では接続が切れてボリュームが消えること、ファイル操作をバックグラウンドキューで行うことが示されている。

- Providing access to directories: https://developer.apple.com/documentation/uikit/providing-access-to-directories
- UIDocumentPickerViewController: https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller
- WWDC19 What's New in File Management and Quick Look: https://developer.apple.com/videos/play/wwdc2019/719/

## 2. 今の実装との差

今の実装は、本の配送ルートが Vault の中の `books/` である前提になっている。

- `RSStore.Scanner` は `vault.books` を走査する。
- `BookShelf` は `store.openedVault?.books` から `BookLibrary` を作る。
- `BookLibrary` は `delivery.json`・`book.json`・`blocks.jsonl` だけを端末内キャッシュに写し、図・音声・ページ画像は配送フォルダ側を指したまま読む。
- `VaultPicker`・`BookmarkResolver` には、フォルダ選択とブックマーク解決の土台がある。これはノート Vault 用だが、SMB の本ルートでも同じ形を使える。

ステップ 2 では、`books` の場所を Vault から分ける口が要る。ノートの Vault と、本の SMB ルートは別のブックマークにする。

また、今の `BookLibrary.scan()` はルート自体に届かない場合も単に空の結果になる。SMB では「共有が空」と「サーバー・ネットワーク・権限の失敗で届かない」を分けないと、利用者が次にやることを選べない。

## 3. ローカルフォルダでの代替検証

環境: Devin の macOS VM（macOS 26.6.2、Swift 6.3.3、arm64）。実 SMB ではなくローカルフォルダ。計測は release ビルド。

追加したスパイク試験: `Packages/RKBooks/Tests/RKBooksTests/LibrarySpikeTests.swift`

| 検証 | 結果 |
|---|---|
| 8MB の図を含む新しい配送を 20 回走査 | すべて `new` で安定。20 回で 0.591s |
| 8MB の図を読み切って SHA-256 | 0.030s。ハッシュ一致 |
| 取り込み後の走査 50 回 | すべて `current`。0.002s |
| 共有相当フォルダを退避（消失の模擬） | 例外や落ちは無く、取り込み済み本文はキャッシュから読めた。図は共有側なので読めない |
| 共有相当フォルダを戻す | 同じ配送を `current` として再検出できた |
| 既存ベンチ（5,100 ブロック、100MB） | 検証 0.377s、取り込み 0.479s、変化なし走査 0.0004s、キャッシュから開く 0.016s |

実行コマンド:

```sh
cd Packages/RKBooks
swift test
RS_SPIKE=1 swift test -c release --filter LibrarySpikeTests.testRepeatedScanAndLargeFigureReadOnLocalShare
RS_BENCH=1 swift test -c release --filter DeliveryTests.testBench
```

この数値はローカル SSD のもので、SMB / Wi-Fi / Tailscale の遅延を示さない。示せるのは「RKBooks の走査・検証・取り込みの手順自体は、ローカルフォルダ越しには破綻しない」「大きなファイルを扱っても、取り込み後の定常走査は目録比較で軽い」ことまで。macOS の非サンドボックスのテストなので、セキュリティスコープ付きブックマークの作成・失効・再解決はここでは検証できていない。

## 4. 実機で残す確認

1. Files で SMB 共有の `books` フォルダを選び、ブックマーク化した後、アプリ再起動で解決できるか。
2. iPad の Wi-Fi 切断・MACBOOK-12 停止・Tailscale 経由への切り替えで、URL 解決と列挙がどう失敗するか。失敗が長時間ブロックしないか。
3. 権限を設定アプリから無効にしたとき、ブックマーク解決・列挙・読み取りのどこで失敗するか。
4. 100MB 級の配送で、初回検証と大きな図の読み取りに何秒かかるか。
5. セキュリティスコープを 1 つのルートで保持し続けた場合と、走査ごとに付け直す場合で、再読み込みや切断後の挙動が変わるか。
6. `NSFileCoordinator` を通した読み取りが SMB 上で正しく失敗・再開するか。
7. ブックマーク作成オプション（現行の Vault 用コードは no-option、Apple の文書は security scope / minimal bookmark の両方の記述がある）のどれが SMB フォルダで再起動後も安定するか。

## 5. ステップ 2 へ進む前に決めること

**図・音声・ページ画像をどこへ置くか。** 今の `BookLibrary` は、これらを配送フォルダ側に残したまま読む。SMB 前提では、家の外・サーバー停止中にはそれらを開けない。

候補:

1. 図だけ取り込み時に端末内へ写し、音声とページ画像は SMB 側に残す。
2. 図・音声・ページ画像を全部端末内へ写す。
3. 全部 SMB 側に残し、届かないときは本文だけ読める状態にする。

スパイクとしての提案は 1 である。図は読書体験の本体なので端末に残し、音声は端末内 TTS で作り直せ、ページ画像は任意で大きいので SMB 側に残す線が、容量とオフライン利用の折り合いが付きやすい。ただし決定はしない。

シートに貼った図は既にシートのアセットへ複製されるが、`prepareRegions` は図を自動でシートに貼らない。したがって「本文と図をオフラインで読める」ことを求めるなら、シートへの貼り付けとは別に取り込み時の複製を決める必要がある。端末内の容量と、外出先での利用性に直接効くので、ここはユーザー判断が要る。
