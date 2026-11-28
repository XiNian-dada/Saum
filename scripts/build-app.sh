#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

case "${1:-}" in
    "") APP_NAME=SysPulse; APP_ID=com.bernard.SysPulse ;;
    --benchmark) APP_NAME=SysPulseBench; APP_ID=com.bernard.SysPulse.Benchmark ;;
    *) echo "Usage: $0 [--benchmark]" >&2; exit 64 ;;
esac
echo "Building $APP_NAME and syspulse-smc in release mode..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/SysPulse" "$MACOS_DIR/SysPulse"
cp "$BIN_DIR/syspulse-smc" "$MACOS_DIR/syspulse-smc"
xcrun strip -rSTx "$MACOS_DIR/SysPulse" "$MACOS_DIR/syspulse-smc"
chmod +x "$MACOS_DIR/SysPulse" "$MACOS_DIR/syspulse-smc"

# Embed SwiftPM resource bundle for Bundle.module and standard .lproj folders for macOS.
RESOURCE_BUNDLE="$BIN_DIR/SysPulse_SysPulseCore.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$RESOURCES_DIR/SysPulse_SysPulseCore.bundle"
else
    echo "Error: missing SwiftPM resource bundle at $RESOURCE_BUNDLE" >&2
    exit 1
fi

cp -R "$ROOT_DIR/Sources/SysPulseCore/Resources/en.lproj" "$RESOURCES_DIR/en.lproj"
cp -R "$ROOT_DIR/Sources/SysPulseCore/Resources/zh-Hans.lproj" "$RESOURCES_DIR/zh-Hans.lproj"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>SysPulse</string>
    <key>CFBundleIdentifier</key>
    <string>com.bernard.SysPulse</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SysPulse</string>
    <key>CFBundleDisplayName</key>
    <string>SysPulse</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.6.0</string>
    <key>CFBundleVersion</key>
    <string>20</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SysPulse optionally captures snapshots of hidden menu bar icons only when you enable the Bartender-style overflow bar.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>SysPulse optionally displays upcoming calendar events inside the Notch Island when you enable Calendar prompts.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>SysPulse optionally displays upcoming calendar events inside the Notch Island when you enable Calendar prompts.</string>
    <key>NSLocationUsageDescription</key>
    <string>SysPulse optionally uses coarse city-level location only when you enable automatic location for daily Notch Island weather greetings.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>SysPulse optionally uses coarse city-level location only when you enable automatic location for daily Notch Island weather greetings.</string>
    <key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
    <string>SysPulse optionally uses coarse city-level location only when you enable automatic location for daily Notch Island weather greetings.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>SysPulse optionally reads cover art and sends play/pause or skip commands to Apple Music or Spotify when you interact with the Notch Island Now Playing card.</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_ID" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$CONTENTS_DIR/Info.plist"
SIGN_IDENTITY="${SYSPULSE_CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"SysPulse Local Signing"'; then
        SIGN_IDENTITY="SysPulse Local Signing"
    else
        SIGN_IDENTITY="-"
    fi
fi

echo "Signing with identity: $SIGN_IDENTITY"
codesign --force --identifier syspulse-smc --options runtime --sign "$SIGN_IDENTITY" "$MACOS_DIR/syspulse-smc"
# The helper digest is included in the main executable's signed Info.plist
# slot. Sign the nested executable first so signing cannot invalidate it.
HELPER_SHA256="$(/usr/bin/shasum -a 256 "$MACOS_DIR/syspulse-smc")"
/usr/libexec/PlistBuddy -c "Add :SysPulseSMCHelperSHA256 string ${HELPER_SHA256%% *}" "$CONTENTS_DIR/Info.plist"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Packaged and verified: $APP_DIR"
