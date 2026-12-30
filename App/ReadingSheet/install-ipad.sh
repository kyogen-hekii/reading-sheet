#!/bin/sh
# つないだ iPad に ReadingSheet を入れて、開く。
# 前もって: Xcode → Settings → Apple Accounts に Apple ID、Config/Local.xcconfig に Team ID、iPad は iPadOS 27 でデベロッパモードを入れておく。
# 無料の Apple ID で入れたものは 7 日で開けなくなる。もう一度これを実行すれば、中身を残したまま入れ直せる。
set -eu
cd "$(dirname "$0")"
[ -f Config/Local.xcconfig ] || { echo "Config/Local.xcconfig がありません。書き方は Config/App.xcconfig の先頭にあります。" >&2; exit 1; }

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
xcrun devicectl list devices --json-output "$work/devices.json" >/dev/null
set -- $(python3 -I - "$work/devices.json" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw, dev = d.get("hardwareProperties", {}), d.get("deviceProperties", {})
    if hw.get("deviceType") == "iPad" and hw.get("reality") != "simulated":
        print(hw["udid"], dev.get("osVersionNumber") or "0", d.get("connectionProperties", {}).get("pairingState"))
        break
PY
)
[ $# -eq 3 ] || { echo "iPad が見つかりません。ケーブルでつないで、ロックを外してください。" >&2; exit 1; }
udid=$1; version=$2; pairing=$3
[ "${version%%.*}" -ge 27 ] || { echo "iPad は iPadOS $version です。iPadOS 27 以降にしてください。" >&2; exit 1; }
[ "$pairing" = paired ] || xcrun devicectl manage pair --device "$udid"

build=${RS_BUILD_DIR:-$HOME/Library/Developer/Xcode/DerivedData/ReadingSheet-install}
xcodebuild -project ReadingSheet.xcodeproj -scheme ReadingSheet -destination "id=$udid" -derivedDataPath "$build" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build
app="$build/Build/Products/Debug-iphoneos/ReadingSheet.app"
xcrun devicectl device install app --device "$udid" "$app"
if ! xcrun devicectl device process launch --device "$udid" "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")" >"$work/launch.log" 2>&1; then
    if grep -q 'explicitly trusted' "$work/launch.log"; then
        echo "アプリは入りました。初めてのときは、iPad の 設定 → 一般 → VPN とデバイス管理 で開発元を信頼してから開いてください。"
    else
        cat "$work/launch.log" >&2
        echo "アプリは入りましたが、開けませんでした。iPad のロックを外して、アイコンから開いてください。" >&2
        exit 1
    fi
fi
