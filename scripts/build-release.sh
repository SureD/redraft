#!/bin/bash
set -euo pipefail

usage() {
  printf '用法：%s [--open]\n构建本机 Release 版到 .build/release/Redraft.app。指定 --open 会在构建后打开。\n' "$0"
}

open_after_build=false
case "${1:-}" in
  --open) open_after_build=true; shift ;;
  -h|--help) usage; exit 0 ;;
esac
if [[ $# -ne 0 ]]; then
  usage >&2
  exit 64
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
release_dir="$PWD/.build/release"
derived_data="$PWD/.build/release-derived-data"
app="$release_dir/Redraft.app"
previous_app="$release_dir/.previous-Redraft.app"
mkdir -p "$release_dir"
exec 9>>"$release_dir/.lock"
/usr/bin/lockf -t 0 9

restore_previous_app() {
  if [[ -e "$previous_app" && ! -e "$app" ]]; then
    mv "$previous_app" "$app"
  fi
}
restore_previous_app

make project
xcodebuild -project Redraft.xcodeproj -scheme Redraft -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived_data" \
  CODE_SIGN_IDENTITY=- build

staging_dir="$(mktemp -d "$release_dir/.stage.XXXXXX")"
cleanup() {
  restore_previous_app
  rm -rf "$staging_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

staged_app="$staging_dir/Redraft.app"
/usr/bin/ditto "$derived_data/Build/Products/Release/Redraft.app" "$staged_app"
# 增量构建和 ditto 可能保留旧的包目录时间，导致 macOS 继续显示上次的图标。
if [[ "$staged_app/Contents/Resources/AppIcon.icns" -nt "$staged_app" ]]; then
  touch "$staged_app"
fi
for resource in dist/index.html dist/editor.js dist/editor.css dist/THIRD-PARTY-NOTICES.txt DSHBridge.mjs; do
  if [[ ! -s "$staged_app/Contents/Resources/$resource" ]]; then
    printf 'Release 缺少资源：%s\n' "$resource" >&2
    exit 1
  fi
done
/usr/bin/codesign --verify --deep --strict "$staged_app"

rm -rf "$previous_app"
if [[ -e "$app" ]]; then
  mv "$app" "$previous_app"
fi
mv "$staged_app" "$app"
rm -rf "$previous_app"
printf 'Release 已就绪：%s\n' "$app"

if [[ "$open_after_build" == true ]]; then
  /usr/bin/open -n "$app"
fi
