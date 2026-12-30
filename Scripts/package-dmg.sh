#!/usr/bin/env bash
# Builds LocalMind.app (Release) with bundled icon + portable Metal/M1/M2/M3/M4 engine
# and packages it into LocalMind.dmg with a drag-to-Applications symlink.
set -euo pipefail
cd "$(dirname "$0")/.."

./Scripts/bootstrap-llama-cpp.sh > /dev/null
xcodegen generate

BUILD_DIR="$(pwd)/.build-release"
xcodebuild -project LocalMind.xcodeproj \
    -scheme LocalMind \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    build | tail -8

APP_PATH="$BUILD_DIR/Build/Products/Release/LocalMind.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "error: LocalMind.app not found at $APP_PATH" >&2
    exit 1
fi

# Re-sign the full app bundle ad-hoc deep so all embedded .dylib/.so + main binary share clean local signatures
codesign --force --deep --sign - "$APP_PATH"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -R "$APP_PATH" "$STAGE_DIR/LocalMind.app"
ln -s /Applications "$STAGE_DIR/Applications"

DMG_PATH="$(pwd)/LocalMind.dmg"
rm -f "$DMG_PATH"
hdiutil create -volname "LocalMind" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH"
ls -lh "$DMG_PATH"
