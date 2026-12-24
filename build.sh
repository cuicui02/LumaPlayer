#!/bin/zsh
set -eu
cd "$(dirname "$0")"
ROOT="$PWD"
OUT="$ROOT/../Luma.app"
ID=local.luma.cinema
FLAGS=(-O -wmo)
CFLAGS=()
if [[ $# -gt 0 && "$1" == test ]]; then
    OUT="$ROOT/../../work/native/TestCinema.app"
    ID=local.luma.cinematest
    CFLAGS=(-DLUMA_TEST)
    FLAGS=(-O -wmo -D TEST "$ROOT/Tests/Integration.swift" "$ROOT/Tests/Benchmark.swift" "$ROOT/Tests/Tour.swift")
fi
C="$OUT/Contents"
BIN="$C/MacOS"
F="$C/Frameworks"
mkdir -p "$BIN" "$F" "$C/Resources"
(
    cd Cast
    go build -mod=vendor -trimpath -ldflags="-s -w" -o "$BIN/LumaCast" .
    cp vendor/github.com/huin/goupnp/LICENSE "$C/Resources/goupnp-LICENSE.txt"
    install -m 644 "$(go env GOROOT)/LICENSE" "$C/Resources/Go-LICENSE.txt"
    codesign --force --sign - "$BIN/LumaCast"
)
TMP=$(mktemp -d "$ROOT/build.XXXXXX")
trap 'if [[ -f "$TMP/Screen.o" ]]; then unlink "$TMP/Screen.o"; fi; rmdir "$TMP"' EXIT
clang "${CFLAGS[@]}" -O2 -fobjc-arc -fmodules -Wno-deprecated-declarations -Iinclude -c Sources/Screen.m -o "$TMP/Screen.o"
# IINA ships universal libraries. This app is Apple Silicon only.
for lib in /Applications/IINA.app/Contents/Frameworks/*.dylib; do
    if lipo "$lib" -verify_arch x86_64; then
        lipo "$lib" -thin arm64 -output "$F/${lib:t}"
    else
        cp "$lib" "$F/"
    fi
done
cp Resources/* LICENSE "$C/Resources/"
sed "s/local.luma.cinema/$ID/g" Info.plist > "$C/Info.plist"
swiftc -swift-version 5 -Xcc -Wno-deprecated-declarations -import-objc-header Sources/Screen.h Sources/*.swift "$TMP/Screen.o" "$F/libmpv.2.dylib" -framework OpenGL -framework QuartzCore -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$BIN/Luma" "${FLAGS[@]}"
strip -x "$BIN/Luma"
codesign --force --sign - "$OUT"
codesign --verify --deep --strict "$OUT"

