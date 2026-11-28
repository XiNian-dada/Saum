#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Build & strictly codesign the Release bundle first unless --skip-build is passed.
if [ "${1:-}" != "--skip-build" ]; then
    "$ROOT_DIR/scripts/build-app.sh"
fi

APP_PATH="$ROOT_DIR/dist/SysPulse.app"
if [ ! -d "$APP_PATH" ]; then
    echo "Error: missing built app bundle at $APP_PATH" >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
ARCH="$(uname -m)"
DMG_NAME="SysPulse-${VERSION}-macos-${ARCH}.dmg"
DMG_PATH="$ROOT_DIR/dist/$DMG_NAME"
SHA_PATH="$ROOT_DIR/dist/SHA256SUMS"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/syspulse-dmg.XXXXXX")"

cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

cp -R "$APP_PATH" "$STAGE_DIR/SysPulse.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_PATH"
echo "Creating compressed DMG: $DMG_PATH"
hdiutil create \
    -volname "SysPulse $VERSION" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null

hdiutil verify "$DMG_PATH" >/dev/null
(
    cd "$ROOT_DIR/dist"
    /usr/bin/shasum -a 256 "$DMG_NAME" > "$SHA_PATH"
)

echo "Packaged & verified DMG: $DMG_PATH"
cat "$SHA_PATH"
