#!/usr/bin/env bash
# Usage: ./build.sh [test|install]
#   (no argument)  test, then build the Mac app and the R7 helper into dist/
#   test           only run the tests
#   install        build, then put the Mac app in /Applications
set -euo pipefail
cd "$(dirname "$0")"
version=0.1.0
version_code=1
cache="$HOME/Library/Caches/r7volume"
signing="${R7VOLUME_KEYSTORE:-$HOME/Library/Application Support/R7Volume Signing/helper.keystore}"
src=helper/src/io/github/myusuf3/r7volume/helper
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

run_tests() {
  mkdir "$out/test-classes"
  javac -d "$out/test-classes" "$src/VolumeServer.java" "$src/PairingCode.java" tests/server/TestServer.java
  swiftc -swift-version 5 mac/Core.swift tests/main.swift -o "$out/tests"
  local i count jobs=() result=0
  count=$("$out/tests" "$out/test-classes" count)
  for ((i = 0; i < count; i++)); do
    "$out/tests" "$out/test-classes" "$i" >"$out/tests.$i" &
    jobs+=($!)
  done
  for i in "${!jobs[@]}"; do
    wait "${jobs[$i]}" || result=1
    cat "$out/tests.$i"
  done
  return $result
}

fetch() { # name url sha256
  if ! echo "$3  $cache/$1" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl -sSfL -o "$cache/$1.part" "$2"
    echo "$3  $cache/$1.part" | shasum -a 256 -c - >/dev/null
    mv "$cache/$1.part" "$cache/$1"
  fi
}

android_tool() {
  if command -v "$1" >/dev/null; then "$@"; else nix shell nixpkgs#aapt nixpkgs#apksigner -c "$@"; fi
}

build_helper() {
  mkdir -p "$cache" "$out/classes" "$out/dex" "$(dirname "$signing")"
  fetch r8.jar https://dl.google.com/dl/android/maven2/com/android/tools/r8/8.7.18/r8-8.7.18.jar \
    58366f77067207c39a17d469de7b05701d2877212a9c55201bcb0af43e59e903
  fetch android-all.jar https://repo1.maven.org/maven2/org/robolectric/android-all/10-robolectric-5803371/android-all-10-robolectric-5803371.jar \
    a0ad701eedd47bdaefbac1c2cc80dd400c0adea3cccd8a3ad286f79da1ca294c
  # Android only installs an update signed with the same key, so this file has to be kept.
  [ -s "$signing" ] || (umask 077 && keytool -genkeypair -keystore "$signing" -storepass r7volume \
    -alias helper -dname CN=R7Volume -keyalg RSA -keysize 2048 -validity 10000 2>/dev/null)
  javac -Xlint:-options --release 8 -cp "$cache/android-all.jar" -d "$out/classes" "$src"/*.java
  java -cp "$cache/r8.jar" com.android.tools.r8.D8 --release --min-api 29 --lib "$cache/android-all.jar" \
    --output "$out/dex" "$out/classes/io/github/myusuf3/r7volume/helper/"*.class
  android_tool aapt2 link -I "$cache/android-all.jar" --manifest helper/AndroidManifest.xml \
    --version-code "$version_code" --version-name "$version" -o "$out/helper.apk"
  (cd "$out/dex" && zip -q "$out/helper.apk" classes.dex)
  android_tool apksigner sign --ks "$signing" --ks-pass pass:r7volume --min-sdk-version 29 "$out/helper.apk"
  android_tool apksigner verify --min-sdk-version 29 "$out/helper.apk"
}

app="$out/R7 Volume.app"
build_app() {
  local res="$app/Contents/Resources" set="$out/AppIcon.iconset" s arch
  mkdir -p "$app/Contents/MacOS" "$res" "$set"
  for arch in arm64 x86_64; do
    swiftc -swift-version 5 -O -gnone -target "$arch-apple-macosx13.0" mac/Core.swift mac/main.swift -o "$out/R7Volume-$arch"
  done
  lipo -create "$out/R7Volume-arm64" "$out/R7Volume-x86_64" -output "$app/Contents/MacOS/R7Volume"
  sed "s/VERSION/$version/" mac/Info.plist >"$app/Contents/Info.plist"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon/AppIcon.png --out "$set/icon_${s}x$s.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) icon/AppIcon.png --out "$set/icon_${s}x$s@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$res/AppIcon.icns"
  cp icon/MenuBar*.png "$res/"
  codesign --force --sign - "$app" 2>/dev/null
}

case "${1:-}" in
  test) run_tests; exit ;;
  "" | install) ;;
  *) sed -n '2,5s/^# //p' "$0" >&2; exit 2 ;;
esac

run_tests & tests=$!
build_helper & helper=$!
build_app & mac=$!
failed=0
for job in $tests $helper $mac; do wait "$job" || failed=1; done
[ $failed = 0 ] || exit 1

rm -rf dist
mkdir dist
mv "$out/helper.apk" "dist/R7-Volume-Helper-$version.apk"
ditto -c -k --keepParent "$app" "dist/R7-Volume-$version.zip"
(cd dist && shasum -a 256 ./*.apk ./*.zip | sed 's# \./# #' >SHA256SUMS)

if [ "${1:-}" = install ]; then
  pkill -x R7Volume || true
  # macOS ties the volume-key permission to the exact build, so an old grant would look on but do nothing.
  tccutil reset Accessibility io.github.myusuf3.r7volume >/dev/null 2>&1 || true
  rm -rf "/Applications/R7 Volume.app"
  ditto "$app" "/Applications/R7 Volume.app"
fi
ls dist
