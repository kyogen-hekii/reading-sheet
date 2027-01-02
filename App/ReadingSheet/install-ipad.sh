#!/bin/sh
# つないだ iPad に ReadingSheet を入れて、開く。
# 前もって: Xcode → Settings → Apple Accounts に Apple ID、Config/Local.xcconfig に Team ID、iPad は iPadOS 27 でデベロッパモードを入れておく。
# 無料の Apple ID で入れたものは 7 日で開けなくなる。もう一度これを実行すれば、中身を残したまま、そこからまた 7 日使える。
# auto-renew.sh on にすると、切れる前にこの Mac が自動で行う。そのときは --renew で呼ばれ、iPad が使われていないときだけ入れて、開かない。
#   --renew の終了コード: 75 = 今は入れられない（つながらない・使用中）、3 = iPad からアプリが消されている
set -eu
cd "$(dirname "$0")"
renew=; [ "${1:-}" != --renew ] || renew=1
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

bundle=$(sed -n 's/^RS_BUNDLE_PREFIX *= *//p' Config/Local.xcconfig).readingsheet
idle() {  # ロック中で、ノートも録音も 10 分以上書かれていない
    xcrun devicectl device info lockState --device "$udid" --timeout 30 --json-output "$work/lock.json" >/dev/null 2>&1 || return 1
    [ "$(plutil -extract result.passcodeRequired raw -o - "$work/lock.json")" = true ] || return 1
    xcrun devicectl device info files --device "$udid" --domain-type appDataContainer --domain-identifier "$bundle" \
        --timeout 60 --json-output "$work/files.json" >/dev/null 2>&1 || return 1
    python3 -I - "$work/files.json" <<'PY'
import json, sys
from datetime import datetime, timedelta, timezone
files = json.load(open(sys.argv[1]))["result"]["files"]
last = max(datetime.fromisoformat(f["metadata"]["lastModDate"].replace("Z", "+00:00")) for f in files)
sys.exit(datetime.now(timezone.utc) - last < timedelta(minutes=10))
PY
}
if [ "$renew" ]; then
    xcrun devicectl device info apps --device "$udid" --bundle-id "$bundle" --timeout 30 --json-output "$work/apps.json" >/dev/null 2>&1 || exit 75
    [ "$(plutil -extract result.apps raw -o - "$work/apps.json")" != 0 ] || exit 3
    idle || exit 75
fi

build=${RS_BUILD_DIR:-$HOME/Library/Developer/Xcode/DerivedData/ReadingSheet-install}
# 手元のプロファイルをよけておくと、Xcode が期限の新しいものを取り直す。ビルドできなければ戻す。
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; aside="$build/previous-profiles"
mkdir -p "$aside"
for p in "$profiles"/*.mobileprovision; do
    [ -e "$p" ] || continue
    case $(security cms -D -i "$p" 2>/dev/null | plutil -extract Entitlements.application-identifier raw -o - -) in
        *."$bundle") mv "$p" "$aside/app.mobileprovision" ;;
        *."$bundle".controls) mv "$p" "$aside/controls.mobileprovision" ;;
    esac
done
xcodebuild -project ReadingSheet.xcodeproj -scheme ReadingSheet -destination "id=$udid" -derivedDataPath "$build" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build || {
    for p in "$aside"/*.mobileprovision; do [ ! -e "$p" ] || cp "$p" "$profiles/"; done
    exit 1
}
app="$build/Build/Products/Debug-iphoneos/ReadingSheet.app"
[ -z "$renew" ] || idle || exit 75
xcrun devicectl device install app --device "$udid" "$app"
./auto-renew.sh installed "$app"
[ -z "$renew" ] || exit 0
if ! xcrun devicectl device process launch --device "$udid" "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")" >"$work/launch.log" 2>&1; then
    if grep -q 'explicitly trusted' "$work/launch.log"; then
        echo "アプリは入りました。初めてのときは、iPad の 設定 → 一般 → VPN とデバイス管理 で開発元を信頼してから開いてください。"
    else
        cat "$work/launch.log" >&2
        echo "アプリは入りましたが、開けませんでした。iPad のロックを外して、アイコンから開いてください。" >&2
        exit 1
    fi
fi
