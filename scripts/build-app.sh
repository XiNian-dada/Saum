#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME=Saum
APP_ID=com.leeinx.saum
TARGET_ARCH=""
RELEASE_BUILD=0
SIGN_IDENTITY=""
SIGN_KEYCHAIN="${SAUM_CODESIGN_KEYCHAIN:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --benchmark)
            APP_NAME=SaumBench
            APP_ID=com.leeinx.saum.benchmark
            shift
            ;;
        --release)
            RELEASE_BUILD=1
            shift
            ;;
        --arch)
            if [ $# -lt 2 ]; then
                echo "Usage: $0 [--benchmark] [--release] [--arch arm64|x86_64]" >&2
                exit 64
            fi
            TARGET_ARCH="$2"
            shift 2
            ;;
        --arch=*)
            TARGET_ARCH="${1#--arch=}"
            shift
            ;;
        *)
            echo "Usage: $0 [--benchmark] [--release] [--arch arm64|x86_64]" >&2
            exit 64
            ;;
    esac
done

SIGN_IDENTITY="${SAUM_CODESIGN_IDENTITY:-${SYSPULSE_CODESIGN_IDENTITY:-}}"
if [ -z "$SIGN_IDENTITY" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Saum Local Signing"'; then
        SIGN_IDENTITY="Saum Local Signing"
    elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"SysPulse Local Signing"'; then
        SIGN_IDENTITY="SysPulse Local Signing"
    else
        SIGN_IDENTITY="-"
    fi
fi

if [ "$RELEASE_BUILD" = "1" ]; then
    if [ -z "${SAUM_CODESIGN_IDENTITY:-}" ] || [ "$SIGN_IDENTITY" = "-" ]; then
        echo "Error: --release requires SAUM_CODESIGN_IDENTITY set to a valid Developer ID Application identity." >&2
        exit 1
    fi
    if [ -n "$SIGN_KEYCHAIN" ]; then
        IDENTITY_LIST="$(security find-identity -v -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null)"
    else
        IDENTITY_LIST="$(security find-identity -v -p codesigning 2>/dev/null)"
    fi
    if ! printf '%s\n' "$IDENTITY_LIST" \
        | awk -v identity="$SIGN_IDENTITY" 'index($0, identity) && /Developer ID Application:/ { found = 1 } END { exit !found }'; then
        echo "Error: --release identity is not an available Developer ID Application certificate." >&2
        exit 1
    fi
fi

if [ -n "$TARGET_ARCH" ]; then
    case "$TARGET_ARCH" in
        arm64|x86_64) ;;
        *)
            echo "Error: unsupported --arch '$TARGET_ARCH' (expected arm64 or x86_64)" >&2
            exit 64
            ;;
    esac
    echo "Building $APP_NAME and saum-smc in release mode (arch: $TARGET_ARCH)..."
    swift build -c release --arch "$TARGET_ARCH"
    BIN_DIR="$(swift build -c release --arch "$TARGET_ARCH" --show-bin-path)"
else
    echo "Building $APP_NAME and saum-smc in release mode..."
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"
fi
FINAL_APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
mkdir -p "$ROOT_DIR/dist"
STAGING_PARENT="$(mktemp -d "$ROOT_DIR/dist/.${APP_NAME}.stage.XXXXXX")"
STAGING_APP_DIR="$STAGING_PARENT/$APP_NAME.app"
BACKUP_PARENT=""
BACKUP_APP_DIR=""
APP_SWAP_COMMITTED=0
BACKUP_RESTORED=0
cleanup_app_staging() {
    local status=$?
    local restore_status=0
    trap - EXIT
    if [ "$APP_SWAP_COMMITTED" != "1" ] && [ -n "$BACKUP_APP_DIR" ] && [ -e "$BACKUP_APP_DIR" ]; then
        if [ ! -e "$FINAL_APP_DIR" ]; then
            if mv "$BACKUP_APP_DIR" "$FINAL_APP_DIR"; then
                BACKUP_RESTORED=1
            else
                restore_status=$?
                echo "Error: failed to restore previous app bundle (mv status=$restore_status); backup retained at $BACKUP_PARENT" >&2
                status=1
            fi
        else
            restore_status=17
            echo "Error: previous app could not be restored because destination already exists; backup retained at $BACKUP_PARENT (status=$restore_status)" >&2
            status=1
        fi
    fi
    if [ -n "$BACKUP_PARENT" ] && [ -d "$BACKUP_PARENT" ]; then
        if [ ! -e "$BACKUP_APP_DIR" ] || [ "$APP_SWAP_COMMITTED" = "1" ] || [ "$BACKUP_RESTORED" = "1" ]; then
            if rm -rf "$BACKUP_PARENT"; then
                BACKUP_PARENT=""
            else
                local cleanup_status=$?
                echo "Error: failed to remove app backup directory (rm status=$cleanup_status): $BACKUP_PARENT" >&2
                status=1
            fi
        else
            echo "Error: previous app backup retained after unsuccessful restore (status=$restore_status): $BACKUP_PARENT" >&2
        fi
    fi
    if [ -d "$STAGING_PARENT" ]; then
        rm -rf "$STAGING_PARENT" || true
    fi
    exit "$status"
}
trap cleanup_app_staging EXIT
APP_DIR="$STAGING_APP_DIR"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"

cp "$BIN_DIR/Saum" "$MACOS_DIR/Saum"
cp "$BIN_DIR/saum-smc" "$MACOS_DIR/saum-smc"
xcrun strip -rSTx "$MACOS_DIR/Saum" "$MACOS_DIR/saum-smc"
chmod +x "$MACOS_DIR/Saum" "$MACOS_DIR/saum-smc"

BUILT_ARCHS="$(lipo -archs "$MACOS_DIR/Saum")"
HELPER_ARCHS="$(lipo -archs "$MACOS_DIR/saum-smc")"
if [ "$BUILT_ARCHS" != "$HELPER_ARCHS" ] || [ "$(printf '%s\n' "$BUILT_ARCHS" | wc -w | tr -d ' ')" -ne 1 ]; then
    echo "Error: expected matching thin single-arch Mach-O binaries, got Saum='$BUILT_ARCHS' saum-smc='$HELPER_ARCHS'" >&2
    exit 1
fi
if [ -n "$TARGET_ARCH" ] && [ "$BUILT_ARCHS" != "$TARGET_ARCH" ]; then
    echo "Error: requested arch '$TARGET_ARCH' but built '$BUILT_ARCHS'" >&2
    exit 1
fi

# Embed SwiftPM resource bundles for Bundle.module and standard .lproj folders for macOS.
RESOURCE_BUNDLE="$BIN_DIR/Saum_SaumCore.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$RESOURCES_DIR/Saum_SaumCore.bundle"
else
    echo "Error: missing SwiftPM resource bundle at $RESOURCE_BUNDLE" >&2
    exit 1
fi

SAUM_RESOURCE_BUNDLE="$BIN_DIR/Saum_Saum.bundle"
if [ -d "$SAUM_RESOURCE_BUNDLE" ]; then
    cp -R "$SAUM_RESOURCE_BUNDLE" "$RESOURCES_DIR/Saum_Saum.bundle"
else
    echo "Error: missing SwiftPM resource bundle at $SAUM_RESOURCE_BUNDLE" >&2
    exit 1
fi

cp -R "$ROOT_DIR/Sources/SaumCore/Resources/en.lproj" "$RESOURCES_DIR/en.lproj"
cp -R "$ROOT_DIR/Sources/SaumCore/Resources/zh-Hans.lproj" "$RESOURCES_DIR/zh-Hans.lproj"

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
    <string>Saum</string>
    <key>CFBundleIdentifier</key>
    <string>com.leeinx.saum</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Saum</string>
    <key>CFBundleDisplayName</key>
    <string>Saum</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>24</string>
    <key>SaumReleaseCodename</key>
    <string>Camellia</string>
    <key>SaumReleaseDisplayVersion</key>
    <string>Camellia 1.1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Saum optionally captures snapshots of hidden menu bar icons when you enable the overflow bar.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Saum optionally displays upcoming calendar events inside the Notch Island when you enable Calendar prompts.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Saum optionally displays upcoming calendar events inside the Notch Island when you enable Calendar prompts.</string>
    <key>NSLocationUsageDescription</key>
    <string>Saum optionally uses coarse city-level location only when you enable automatic location for daily Notch Island weather greetings.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>Saum optionally uses coarse city-level location only when you enable automatic location for daily Notch Island weather greetings.</string>
    <key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
    <string>Saum optionally uses coarse city-level location only when you enable automatic location for daily Notch Island weather greetings.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Saum optionally reads cover art and sends play/pause or skip commands to Apple Music or Spotify when you interact with the Notch Island Now Playing card.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Saum optionally listens for nearby AirPods case-open broadcasts only when you enable the AirPods Case-Open Notch showcase.</string>
    <key>NSCameraUsageDescription</key>
    <string>Saum optionally shows a local pre-meeting camera mirror inside the Notch Island only when you explicitly open the Mirror view.</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_ID" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$CONTENTS_DIR/Info.plist"
if [ -d "$ROOT_DIR/Assets/AppIcon.icon" ] && command -v xcrun >/dev/null 2>&1 && xcrun --find actool >/dev/null 2>&1; then
    PARTIAL_ICON_PLIST="$(mktemp -t saum-actool-info.XXXXXX.plist)"
    xcrun actool "$ROOT_DIR/Assets/AppIcon.icon" \
        --compile "$RESOURCES_DIR" \
        --app-icon AppIcon \
        --include-all-app-icons \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --minimum-deployment-target 14.0 \
        --platform macosx \
        --output-partial-info-plist "$PARTIAL_ICON_PLIST"
    rm -f "$PARTIAL_ICON_PLIST"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$CONTENTS_DIR/Info.plist"
elif [ -f "$ROOT_DIR/Assets/Assets.car" ]; then
    echo "Notice: actool unavailable; using precompiled Assets/Assets.car" >&2
    cp "$ROOT_DIR/Assets/Assets.car" "$RESOURCES_DIR/Assets.car"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$CONTENTS_DIR/Info.plist"
fi
# QQ Music's windowless Now Playing session is exposed through MediaRemote. Recent macOS
# releases restrict direct third-party access, so a tiny dylib is loaded by the system Perl host.
HELPER_ARCH="${TARGET_ARCH:-$(uname -m)}"
clang -dynamiclib -arch "$HELPER_ARCH" -mmacosx-version-min=14.0 -fobjc-arc -fblocks -O2 \
    -framework Foundation -framework CoreFoundation \
    -o "$FRAMEWORKS_DIR/libSaumMediaRemote.dylib" \
    "$ROOT_DIR/Sources/SaumMediaRemoteHelper/MediaRemoteQQReader.m"
cp "$ROOT_DIR/Sources/SaumMediaRemoteHelper/mediaremote-qq-helper.pl" "$RESOURCES_DIR/mediaremote-qq-helper.pl"
chmod 644 "$RESOURCES_DIR/mediaremote-qq-helper.pl"
MEDIAREMOTE_ARCHS="$(lipo -archs "$FRAMEWORKS_DIR/libSaumMediaRemote.dylib")"
if [ "$MEDIAREMOTE_ARCHS" != "$BUILT_ARCHS" ]; then
    echo "Error: expected MediaRemote helper arch '$BUILT_ARCHS', got '$MEDIAREMOTE_ARCHS'" >&2
    exit 1
fi

if [ -f "$ROOT_DIR/Assets/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$CONTENTS_DIR/Info.plist"
fi
echo "Signing with identity: $SIGN_IDENTITY"
sign_code() {
    local target="$1"
    shift
    if [ "$RELEASE_BUILD" = "1" ]; then
        if [ -n "$SIGN_KEYCHAIN" ]; then
            codesign --force "$@" --timestamp --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" "$target"
        else
            codesign --force "$@" --timestamp --sign "$SIGN_IDENTITY" "$target"
        fi
    elif [ -n "$SIGN_KEYCHAIN" ]; then
        codesign --force "$@" --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" "$target"
    else
        codesign --force "$@" --sign "$SIGN_IDENTITY" "$target"
    fi
}
# The system Perl process hosts this private-API adapter from a private temp copy. Keep the
# bundled Mach-O in Frameworks for bundle validation and sign it with the hardened runtime.
sign_code "$FRAMEWORKS_DIR/libSaumMediaRemote.dylib" --identifier com.leeinx.saum.mediaremote --options runtime
codesign --verify --strict "$FRAMEWORKS_DIR/libSaumMediaRemote.dylib"
sign_code "$MACOS_DIR/saum-smc" --identifier saum-smc --options runtime
# The helper digest is included in the main executable's signed Info.plist
# slot. Sign the nested executable first so signing cannot invalidate it.
HELPER_SHA256="$(/usr/bin/shasum -a 256 "$MACOS_DIR/saum-smc")"
/usr/libexec/PlistBuddy -c "Add :SaumSMCHelperSHA256 string ${HELPER_SHA256%% *}" "$CONTENTS_DIR/Info.plist"
ENTITLEMENTS_FILE="$ROOT_DIR/Packaging/Saum.entitlements"
if [ ! -f "$ENTITLEMENTS_FILE" ]; then
    echo "Error: missing entitlements file at $ENTITLEMENTS_FILE" >&2
    exit 1
fi
sign_code "$APP_DIR" --options runtime --entitlements "$ENTITLEMENTS_FILE"
codesign --verify --deep --strict "$APP_DIR"
if [ "$RELEASE_BUILD" = "1" ]; then
    SIGNATURE_INFO="$(codesign --display --verbose=4 "$APP_DIR" 2>&1)"
    if ! printf '%s\n' "$SIGNATURE_INFO" | grep -q '^Authority=Developer ID Application:'; then
        echo "Error: --release app signature is not Developer ID Application." >&2
        exit 1
    fi
fi

if [ -e "$FINAL_APP_DIR" ]; then
    BACKUP_PARENT="$(mktemp -d "$ROOT_DIR/dist/.${APP_NAME}.backup.XXXXXX")"
    BACKUP_APP_DIR="$BACKUP_PARENT/$APP_NAME.app"
    mv "$FINAL_APP_DIR" "$BACKUP_APP_DIR"
fi
if mv "$STAGING_APP_DIR" "$FINAL_APP_DIR"; then
    APP_SWAP_COMMITTED=1
else
    install_status=$?
    echo "Error: failed to install staged app bundle (mv status=$install_status); restore will be attempted." >&2
    exit 1
fi
echo "Packaged and verified: $FINAL_APP_DIR"
