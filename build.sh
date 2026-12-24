#!/bin/bash
# Builds ClayMore.app.   ./build.sh          → build/ClayMore.app (for this Mac's CPU)
#                        ./build.sh install  → also copies it to /Applications
#                        ./build.sh dist     → universal (Apple Silicon + Intel) build/ClayMore.zip for releases
#                        ./build.sh debug    → debug build with dev hooks (DebugHooks.swift)
#                        ./build.sh test     → builds and runs Tests/ (some briefly show the window)
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-}"

if [[ "$MODE" == "test" ]]; then
    echo "→ Compiling tests"
    mkdir -p build
    SOURCES=()
    for f in Sources/*.swift; do [[ "$f" != Sources/main.swift ]] && SOURCES+=("$f"); done
    swiftc -Onone -D DEBUG -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
        "${SOURCES[@]}" Tests/*.swift -o build/ClayMoreTests
    # Each suite gets its own process and empty data folder: the store loads once per process.
    # They run side by side, under their own names so they don't share preferences.
    # files, images, archive, click, workspaces, safety and elsewhere show the window and need keyboard focus, so those take turns.
    OUT=$(mktemp -d)
    run_suites() {
        for suite in "$@"; do
            mkdir "$OUT/$suite"
            cp build/ClayMoreTests "$OUT/ClayMoreTests-$suite"
            CLAYMORE_DATA_DIR="$OUT/$suite" "$OUT/ClayMoreTests-$suite" "$suite" > "$OUT/$suite.log" 2>&1 || touch "$OUT/failed"
        done
    }
    run_suites save & run_suites search & run_suites ux & run_suites tasks & run_suites recovery & run_suites checklists & run_suites board & run_suites speed & run_suites files images archive click workspaces safety elsewhere &
    wait
    for suite in save search ux tasks recovery checklists board speed files images archive click workspaces safety elsewhere; do cat "$OUT/$suite.log"; done
    failed=0
    [[ -e "$OUT/failed" ]] && failed=1
    rm -rf "$OUT"
    if [[ $failed == 0 ]]; then echo "✓ All tests passed"; else echo "✗ Some tests failed"; fi
    exit $failed
fi
APP=build/ClayMore.app
BIN="$APP/Contents/MacOS/ClayMore"
FLAGS=(-O -wmo -D RELEASE)
[[ "$MODE" == "debug" ]] && FLAGS=(-O -wmo -D DEBUG)
ARCHS=("$(uname -m)")
[[ "$MODE" == "dist" ]] && ARCHS=(arm64 x86_64)

if [[ ! -f Resources/AppIcon.icns ]]; then
    echo "→ Generating icon"
    rm -rf build/AppIcon.iconset
    mkdir -p build
    swift tools/make_icon.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi

echo "→ Compiling (${ARCHS[*]})"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
SLICES=()
for arch in "${ARCHS[@]}"; do
    swiftc "${FLAGS[@]}" -swift-version 5 -target "$arch-apple-macos13.0" \
        -Xlinker -dead_strip \
        Sources/*.swift -o "build/ClayMore-$arch"
    SLICES+=("build/ClayMore-$arch")
done
lipo -create "${SLICES[@]}" -output "$BIN"
rm -f "${SLICES[@]}"
strip -x "$BIN"

cp Resources/Info.plist "$APP/Contents/Info.plist"
# Debug builds get their own bundle id so they never touch the real app's preferences.
[[ "$MODE" == "debug" ]] && plutil -replace CFBundleIdentifier -string com.claymore.app.debug "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" 2>/dev/null

echo "✓ Built $APP ($(du -sh "$APP" | cut -f1))"

if [[ "$MODE" == "install" ]]; then
    osascript -e 'quit app "ClayMore"' 2>/dev/null || true
    rm -rf /Applications/ClayMore.app
    cp -R "$APP" /Applications/
    echo "✓ Installed to /Applications/ClayMore.app"
fi

if [[ "$MODE" == "dist" ]]; then
    rm -f build/ClayMore.zip
    ditto -c -k --keepParent "$APP" build/ClayMore.zip
    echo "✓ Packaged build/ClayMore.zip ($(du -sh build/ClayMore.zip | cut -f1))"
fi
