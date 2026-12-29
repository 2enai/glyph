#!/bin/bash
# Builds dist/Glyph.app. Pass --install to also move it to /Applications, or --release to also
# have Apple check it and pack it into dist/Glyph-<version>.zip for others to download.
set -euo pipefail
cd "$(dirname "$0")/.."

# macOS ties the permissions given to Glyph to who signed it, so every build here is signed the same way.
identity() { security find-identity -v -p codesigning | awk -v kind="$1" 'index($0, kind) {print $2; exit}'; }
# The certificate for downloads has a keychain of its own, so that signing never stops for a password.
# codesign searches the keychains its home folder lists, and SIGNING stands in for that folder.
SIGNING=$HOME/.glyph-signing
KEYCHAIN=$SIGNING/Library/Keychains/glyph-signing.keychain-db
if [[ -f $KEYCHAIN ]]; then
    security unlock-keychain -p "$(security find-generic-password -a glyph -s glyph-signing -w)" "$KEYCHAIN"
    IDENTITY=$(HOME=$SIGNING identity "Developer ID Application")
else
    SIGNING=$HOME
    IDENTITY=$(identity "Apple Development")
fi
if [[ "${1:-}" == "--release" ]]; then
    # Better to stop now than after the build.
    [[ -f $KEYCHAIN && -n $IDENTITY ]] || { echo "A release needs a Developer ID Application certificate in $KEYCHAIN" >&2; exit 1; }
    NOTARY=(--keychain-profile glyph --keychain "$KEYCHAIN")
    xcrun notarytool history "${NOTARY[@]}" >/dev/null || { echo "First run: xcrun notarytool store-credentials glyph --keychain $KEYCHAIN" >&2; exit 1; }
fi

# mlx-swift 0.33.0 contains MLX core 0.32.4. `swift build` cannot compile Metal shaders,
# so the library comes prebuilt from the matching official MLX wheel on PyPI.
# Update both lines together with the mlx-swift version in Package.swift.
METAL_URL="https://files.pythonhosted.org/packages/2a/d6/4340ed6e184f71693d7f531c9ae55d677451351245760d71f8dd714dcbe5/mlx_metal-0.32.4-py3-none-macosx_26_0_arm64.whl"
METAL_SHA="514df92d41a286895d2564b4b18f4da45096bd7a4a0c47e1042f345ad5a7f936"

CACHE=.build/metal/$METAL_SHA
if [[ ! -f $CACHE/mlx/lib/mlx.metallib ]]; then
    mkdir -p "$CACHE"
    curl -fL --progress-bar -o "$CACHE/wheel.zip" "$METAL_URL"
    echo "$METAL_SHA  $CACHE/wheel.zip" | shasum -a 256 -c -
    unzip -qo "$CACHE/wheel.zip" mlx/lib/mlx.metallib -d "$CACHE"
    rm "$CACHE/wheel.zip"
fi

swift build -c release --product Glyph
BIN=$(swift build -c release --show-bin-path)
cp -f "$CACHE/mlx/lib/mlx.metallib" "$BIN/mlx.metallib"

APP=dist/Glyph.app
rm -rf "$APP" dist/Glyph.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist/Glyph.iconset
cp "$BIN/Glyph" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp ThirdPartyNotices.md "$APP/Contents/Resources/"
# The app contains these libraries, so it has to carry their licenses.
LICENSES="$APP/Contents/Resources/Licenses"
mkdir "$LICENSES"
cp LICENSE "$LICENSES/Glyph.txt"
for package in .build/checkouts/*/; do
    for file in "$package"{LICENSE,NOTICE}*; do
        name=$(basename "$file")
        if [[ -f $file ]]; then cp "$file" "$LICENSES/$(basename "$package")-${name%%.*}.txt"; fi
    done
done
MLX=.build/checkouts/mlx-swift/Source/Cmlx
cp "$MLX/mlx/LICENSE" "$LICENSES/mlx-LICENSE.txt"
cp "$MLX/mlx/ACKNOWLEDGMENTS.md" "$LICENSES/mlx-ACKNOWLEDGMENTS.txt"
for header in mlx/small_vector.h mlx/backend/metal/kernels/{expm1f,cexpf}.h; do
    # Their terms stand in comments above the code.
    awk '/^#include|^#pragma/ {next} /^\/\// || /^$/ {print; next} {exit}' "$MLX/mlx/$header" > "$LICENSES/mlx-$(basename "$header" .h).txt"
done
cp -R Resources/*.lproj "$APP/Contents/Resources/"
# The one place inside a signed bundle where mlx-swift looks for its shaders.
METAL_DIR="$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources"
mkdir -p "$METAL_DIR"
cp "$CACHE/mlx/lib/mlx.metallib" "$METAL_DIR/default.metallib"
"$BIN/Glyph" --icon dist/Glyph.iconset
iconutil -c icns dist/Glyph.iconset -o "$APP/Contents/Resources/Glyph.icns"
rm -rf dist/Glyph.iconset

# With a timestamp from Apple, a download stays valid after the certificate has expired.
TIMESTAMP=--timestamp=none
if [[ "${1:-}" == "--release" ]]; then TIMESTAMP=--timestamp; fi
HOME=$SIGNING codesign --force --options runtime "$TIMESTAMP" --entitlements Resources/Glyph.entitlements \
    --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--release" ]]; then
    ZIP="dist/Glyph-$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString).zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" "${NOTARY[@]}" --wait
    # Fails when Apple refused. With the answer inside the app, the first start works without a connection, too.
    xcrun stapler staple "$APP"
    spctl --assess --type execute "$APP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    shasum -a 256 "$ZIP"
fi

if [[ "${1:-}" == "--install" ]]; then
    TARGET=/Applications/Glyph.app
    if [[ -e $TARGET && $(defaults read "$TARGET/Contents/Info" CFBundleIdentifier 2>/dev/null) != com.2en.glyph ]]; then
        echo "$TARGET is a different app, not replacing it" >&2
        exit 1
    fi
    RUNNING=$(pkill -x -f "$TARGET/Contents/MacOS/Glyph" && sleep 1 && echo yes || true)
    rm -rf "$TARGET"
    # Moved, not copied: with two copies around, glyph:// links could open the wrong one.
    mv "$APP" "$TARGET"
    if [[ -n $RUNNING ]]; then open "$TARGET"; fi
    echo "Installed $TARGET"
fi
