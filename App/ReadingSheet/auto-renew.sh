#!/bin/sh
# 無料の Apple ID で入れた ReadingSheet を、7 日の期限が切れる前に、この Mac が自動で入れ直す。
#   auto-renew.sh on      始める。先に install-ipad.sh で入れておく
#   auto-renew.sh off     やめる。写しは ~/Library/Application Support/ReadingSheet-renew に残る
#   auto-renew.sh status  期限と、最後の記録を見る
# 30 分ごとに起き、残りが 5 日を切っていて、iPad がつながり、使われていないときだけ入れる。
# 残りが 2 日を切っても入れられなければ、1 日 1 回、画面で知らせる。
# 入れるのは、最後に install-ipad.sh で入れたときのコミットの写し。コミットしていない変更や、Xcode から直接入れた変更は、次の更新で戻る。
set -eu
cd "$(dirname "$0")"
label=local.readingsheet.renew
home="$HOME/Library/Application Support/ReadingSheet-renew"
agent="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
day=86400

installed() {  # 入れた直後に呼ばれる。同じものを入れ直せるように、期限とソースの写しを残す
    [ -d "$home" ] || return 0
    root=$(git rev-parse --show-toplevel)
    if [ "$root" != "$(cd "$home" && pwd -P)/source" ]; then
        [ -d "$home/source" ] || git init -q "$home/source"
        git -C "$home/source" fetch -q "$root" HEAD
        git -C "$home/source" checkout -q --detach FETCH_HEAD
        cp Config/Local.xcconfig "$home/source/App/ReadingSheet/Config/"
        [ -z "$(git status --porcelain)" ] || echo "コミットしていない変更は、自動更新の写しに入っていません。"
    fi
    until=$(security cms -D -i "$1/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - -)
    date -j -u -f %Y-%m-%dT%H:%M:%SZ "$until" +%s >"$home/expires"
}
until_text() { date -r "$(command cat "$home/expires")" '+%Y-%m-%d %H:%M'; }
tell() {
    [ -z "$(/usr/bin/find "$home/told" -mtime -1 2>/dev/null)" ] || return 0
    touch "$home/told"
    osascript -e 'on run a' -e 'display dialog (item 1 of a) with title "ReadingSheet" buttons {"OK"} default button 1 giving up after 3600' -e 'end run' "$1" >/dev/null || true
}

case ${1:-status} in
installed)
    installed "$2" ;;
on)
    app="$HOME/Library/Developer/Xcode/DerivedData/ReadingSheet-install/Build/Products/Debug-iphoneos/ReadingSheet.app"
    [ -d "$app" ] || { echo "先に install-ipad.sh で iPad に入れてください。" >&2; exit 1; }
    mkdir -p "$home" "$(dirname "$agent")"
    installed "$app"
    launchctl bootout "$domain/$label" 2>/dev/null || true
    plutil -create xml1 "$agent"
    plutil -insert Label -string "$label" "$agent"
    plutil -insert ProgramArguments -array "$agent"
    for word in /bin/sh "$home/source/App/ReadingSheet/auto-renew.sh" run; do
        plutil -insert ProgramArguments -string "$word" -append "$agent"
    done
    plutil -insert StartInterval -integer 1800 "$agent"
    plutil -insert RunAtLoad -bool true "$agent"
    launchctl enable "$domain/$label"
    launchctl bootstrap "$domain" "$agent"
    echo "自動更新を始めました。今の期限は $(until_text) です。" ;;
off)
    launchctl bootout "$domain/$label" 2>/dev/null || true
    launchctl disable "$domain/$label"
    echo "自動更新をやめました。" ;;
status)
    launchctl print "$domain/$label" >/dev/null 2>&1 || { echo "自動更新: 切"; exit 0; }
    echo "自動更新: 入"
    echo "今の期限: $(until_text)"
    [ ! -s "$home/log" ] || tail -n 1 "$home/log" ;;
run)
    left=$(($(command cat "$home/expires") - $(date +%s)))
    [ "$left" -lt $((5 * day)) ] || exit 0
    code=0
    RS_BUILD_DIR="$home/build" ./install-ipad.sh --renew >"$home/last" 2>&1 || code=$?
    case $code in
    0) result="入れ直した。期限は $(until_text)" ;;
    3) result="iPad からアプリが消されているので、何もしない" ;;
    75) result="見送り（iPad がつながらないか、使用中）" ;;
    *) result="失敗（$code）。詳しくは $home/last" ;;
    esac
    echo "$(date '+%Y-%m-%d %H:%M') $result" >>"$home/log"
    [ "$left" -lt $((2 * day)) ] || exit 0
    case $code in
    0 | 3) ;;
    75) tell "iPad の ReadingSheet が、もうすぐ開けなくなります。iPad をこの Mac にケーブルでつなぎ、画面をロックして置いてください。自動で延長します。ノートは消えません。" ;;
    *) tell "iPad の ReadingSheet の自動更新に失敗しました。Xcode の Settings → Apple Accounts で、Apple ID のサインインが切れていないか見てください。ノートは消えません。" ;;
    esac ;;
*)
    echo "使い方: auto-renew.sh on | off | status" >&2; exit 2 ;;
esac
