#!/bin/bash
# iOS のコードを、Linux で型だけ検査する。
#   check.sh [モジュール…]     何も書かなければ全部
# Apple の SDK は使わない。公開ドキュメントから作った写し（stubgen.py）に対して検査するので、
# 通っても「Xcode でビルドできる」ことの証明にはならない（App/NOTES-lane-a.md）。
set -u
here=$(cd "$(dirname "$0")" && pwd); app=$(cd "$here/../.." && pwd)
swift=${RS_SWIFT:-$HOME/.local/share/rs-swift-compat/bin/rs-swift}
# rs-swift の包みは swift だけなので、swiftc には同じ共有ライブラリの場所を自分で渡す。
swiftc=${RS_SWIFTC:-$HOME/.local/share/mise/installs/swift/6.4.4/bin/swiftc}
export LD_LIBRARY_PATH="$HOME/.local/share/rs-swift-compat/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
stubs=$here/.stubs mods=$here/.modules logs=$here/.modules/logs
mkdir -p "$mods" "$logs"
# RSSearch が使う SQLite の窓口（C のモジュール）も、探せるようにする。
sqlite=$(cd "$app/.." && pwd)/Packages/RSSearch/Sources/CSQLite
flags=(-swift-version 6 -parse-as-library -I "$mods" -I "$app/AppCore/.build/debug/Modules" -I "$sqlite" ${RS_CFLAGS:-} -module-cache-path "$mods/cache")

# 写しを作り直すのは、一覧か道具が変わったときだけ
if [ ! -e "$stubs/.done" ] || [ "$here/apple.txt" -nt "$stubs/.done" ] || [ "$here/stubgen.py" -nt "$stubs/.done" ]; then
  mkdir -p "$stubs"; rm -f "$stubs"/*.swift "$stubs/.done"
  python3 -I "$here/stubgen.py" "$here/apple.txt" "$here/.cache" "$stubs" || exit 1
  # モジュールは apple.txt の順に、前のものだけを import する。import の無いもの同士は同時に作る。
  declare -A pid
  for m in $(sed -n 's/^@module \([A-Za-z]*\).*/\1/p' "$here/apple.txt"); do
    deps=$(sed -n 's/^@_exported import //p' "$stubs/$m.swift")
    ( for d in $deps; do
        while [ -e "$stubs/$d.swift" ] && [ ! -e "$stubs/$d.ok" ]; do [ -e "$stubs/$d.ng" ] && { touch "$stubs/$m.ng"; exit 1; }; sleep 0.1; done
      done
      if "$swiftc" "${flags[@]}" -suppress-warnings -emit-module -emit-module-path "$mods/$m.swiftmodule" -module-name "$m" "$stubs/$m.swift" > "$logs/$m.log" 2>&1
      then touch "$stubs/$m.ok"; else touch "$stubs/$m.ng"; echo "写しの誤り: $m"; grep -E '^/.* error:' "$logs/$m.log" | sort -u | sed "s|.*/.stubs/||" | head -20; exit 1; fi ) &
    pid[$m]=$!
  done
  bad=0; for m in "${!pid[@]}"; do wait "${pid[$m]}" || bad=1; done
  rm -f "$stubs"/*.ok "$stubs"/*.ng
  [ $bad = 0 ] || exit 1
  touch "$stubs/.done"
fi

"$swift" build --build-system native --package-path "$app/AppCore" > "$logs/core.log" 2>&1 || { grep error: "$logs/core.log" | head; exit 1; }

# 依存の順の段。同じ段の中は同時に検査する。
levels=("RSCanvas RSSpeech" "RSObjects RSExport RSPDF RKListen" "RSApp Controls" "ReadingSheet")
want=" ${*:-RSCanvas RSSpeech RSObjects RSExport RSPDF RKListen RSApp ReadingSheet Controls} "
one() {
  case $1 in   # 殻の 2 つは、Shared を両方に入れる（project.pbxproj と同じ）
    ReadingSheet) dirs="$app/ReadingSheet/App $app/ReadingSheet/Shared";;
    Controls) dirs="$app/ReadingSheet/Controls $app/ReadingSheet/Shared";;
    *) dirs=$app/AppModules/Sources/$1;;
  esac
  files=$(find $dirs -name '*.swift')
  [ -n "$files" ] || { echo "$1: まだ無い"; return 0; }
  if "$swiftc" "${flags[@]}" -typecheck -module-name "$1" $files > "$logs/$1.log" 2>&1; then
    "$swiftc" "${flags[@]}" -suppress-warnings -emit-module -experimental-skip-non-inlinable-function-bodies -emit-module-path "$mods/$1.swiftmodule" -module-name "$1" $files >> "$logs/$1.log" 2>&1 \
      && echo "$1: 通った（警告 $(grep -c 'warning:' "$logs/$1.log")）" && return 0
  fi
  echo "$1: 誤り $(grep -cE '^/.* error:' "$logs/$1.log")"
  grep -E '^/.* error:' "$logs/$1.log" | sort -u | sed "s|$app/||; s|AppModules/Sources/||" | head -${RS_LINES:-40}
  return 1
}
code=0
for level in "${levels[@]}"; do
  jobs=(); for m in $level; do case "$want" in *" $m "*) one "$m" & jobs+=($!);; esac; done
  for j in "${jobs[@]:-}"; do [ -z "$j" ] || wait "$j" || code=1; done
done
[ $# -gt 0 ] || python3 "$here/pbxcheck.py" "$app/ReadingSheet/ReadingSheet.xcodeproj" || code=1
exit $code
