# Mac 引き継ぎブリーフ — 初回ビルドと実機確認（M4 Air + iPad）

このファイルは、Mac 上で作業する Claude Code への指示書。リポジトリ: https://github.com/kyogen-hekii/reading-sheet（public）。

## 背景
このアプリ（ReadingSheet、LLM内蔵手書きノート）は OMARCHY（Linux）上で設計・実装され、Linux で検証できるテストは全モジュール合格済み。ただし **Xcode ビルドと実機動作は一度も未確認**。ここからの仕事は「Mac で初めてビルドを通し、実機で確かめる」こと。

## 最初に読むもの（順番どおり）
1. `DESIGN.md` — 設計の正本。特に §12.2（スパイク計画）と §13（未決事項と決定済みの記録）
2. `App/NOTES-lane-a.md` — アプリ実装の作業記録。**§5 の「要Mac確認」13箇所**がこの工程のチェックリスト本体
3. `Packages/NOTES-decisions-2.md` — 破線・点線（mask 方式）の実装と、実機で確かめる S1(c) の5点

## 手順
1. `git clone https://github.com/kyogen-hekii/reading-sheet.git`
2. `App/` に `Local.xcconfig` を作る（雛形は NOTES-lane-a §5 冒頭）: `RS_BUNDLE_PREFIX` と `DEVELOPMENT_TEAM` を書く。Team ID はユーザーの Xcode の署名設定から取る（勝手な値を入れない）
3. `App/ReadingSheet/ReadingSheet.xcodeproj` を開く（パスはリポジトリ実物で確認すること）
4. まずシミュレータ向けにビルドし、エラーを潰す。次に実機（iPad）向け
5. ビルドが通ったら §5 の「要Mac確認」13箇所を表と突き合わせて1つずつ確認し、結果を記録する
6. スパイク S1（PencilKit の同一性）・S2（3プレーンの重ね方）と、S1(c)（破線 mask の見え方5点）に進む

## 規則
- 設計判断を変えない。設計と実装が食い違うと感じたら、勝手に設計側へ倒さず、記録してユーザーに上げる
- 修正は小さく刻み、理由をコミットメッセージに書く
- 作業記録は `App/NOTES-mac.md` に残す（何を直したか、§5 の各項目の結果、スパイクの合否）
- push はブランチ `mac-first-build` へ（main へ直接 push しない）
- 署名・Apple ID・課金に触れる操作はユーザーが行う。Claude Code は手順を案内するだけ
