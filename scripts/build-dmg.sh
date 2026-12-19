#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SKIP_BUILD=0
TARGET_ARCH=""
RELEASE_BUILD=0

while [ $# -gt 0 ]; do
    case "$1" in
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --release)
            RELEASE_BUILD=1
            shift
            ;;
        --arch)
            if [ $# -lt 2 ]; then
                echo "Usage: $0 [--skip-build] [--release] [--arch arm64|x86_64]" >&2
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
            echo "Usage: $0 [--skip-build] [--release] [--arch arm64|x86_64]" >&2
            exit 64
            ;;
    esac
done

# Build & strictly codesign the Release bundle first unless --skip-build is passed.
if [ "$SKIP_BUILD" != "1" ]; then
    if [ -n "$TARGET_ARCH" ]; then
        if [ "$RELEASE_BUILD" = "1" ]; then
            "$ROOT_DIR/scripts/build-app.sh" --release --arch "$TARGET_ARCH"
        else
            "$ROOT_DIR/scripts/build-app.sh" --arch "$TARGET_ARCH"
        fi
    else
        if [ "$RELEASE_BUILD" = "1" ]; then
            "$ROOT_DIR/scripts/build-app.sh" --release
        else
            "$ROOT_DIR/scripts/build-app.sh"
        fi
    fi
fi

APP_PATH="$ROOT_DIR/dist/Saum.app"
if [ ! -d "$APP_PATH" ]; then
    echo "Error: missing built app bundle at $APP_PATH" >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
ARCH="$(lipo -archs "$APP_PATH/Contents/MacOS/Saum")"
if [ "$(printf '%s\n' "$ARCH" | wc -w | tr -d ' ')" -ne 1 ]; then
    echo "Error: expected thin single-architecture Saum binary, got '$ARCH'" >&2
    exit 1
fi
if [ -n "$TARGET_ARCH" ] && [ "$ARCH" != "$TARGET_ARCH" ]; then
    echo "Error: requested --arch '$TARGET_ARCH' but $APP_PATH is '$ARCH'" >&2
    exit 1
fi
if [ "$RELEASE_BUILD" = "1" ]; then
    if [ -z "${SAUM_CODESIGN_IDENTITY:-}" ]; then
        echo "Error: --release requires SAUM_CODESIGN_IDENTITY set to a valid Developer ID Application identity." >&2
        exit 1
    fi
    codesign --verify --deep --strict "$APP_PATH"
    RELEASE_SIGNATURE="$(codesign --display --verbose=4 "$APP_PATH" 2>&1)"
    if ! printf '%s\n' "$RELEASE_SIGNATURE" | grep -q '^Authority=Developer ID Application:'; then
        echo "Error: --release DMG requires a Developer ID Application-signed app." >&2
        exit 1
    fi
fi
VOL_NAME="Saum $VERSION"
DMG_NAME="Saum-${VERSION}-macos-${ARCH}.dmg"
DMG_PATH="$ROOT_DIR/dist/$DMG_NAME"
SHA_PATH="$ROOT_DIR/dist/SHA256SUMS"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/saum-dmg.XXXXXX")"
STAGE_DIR="$WORK_DIR/stage"
RW_DMG="$WORK_DIR/rw.dmg"
MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/saum-dmg-mount.XXXXXX")"
ATTACHED_DEVICE=""

cleanup() {
    if [ -n "$ATTACHED_DEVICE" ]; then
        hdiutil detach "$ATTACHED_DEVICE" -quiet || hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$ATTACHED_DEVICE" -force -quiet || true
    fi
    [ ! -d "$MOUNT_DIR" ] || rmdir "$MOUNT_DIR" 2>/dev/null || true
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGE_DIR/.background"
cp -R "$APP_PATH" "$STAGE_DIR/Saum.app"
ln -s /Applications "$STAGE_DIR/Applications"

# Render crisp 1x (660x420) & 2x Retina (1320x840) Apple-style drag-to-Applications background
# and combine into a multi-resolution HiDPI TIFF that Finder scales cleanly at exact 660x420pt.
BG_1X="$WORK_DIR/bg_1x.png"
BG_2X="$WORK_DIR/bg_2x.png"
BG_TIFF="$STAGE_DIR/.background/background.tiff"

swift - "$BG_1X" "$BG_2X" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

func renderBackground(scale: CGFloat, to url: URL) throws {
    let ptW: CGFloat = 660
    let ptH: CGFloat = 420
    let pxW = Int(ptW * scale)
    let pxH = Int(ptH * scale)

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "SaumDMG", code: 1)
    }
    rep.size = NSSize(width: ptW, height: ptH)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "SaumDMG", code: 2)
    }
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setShouldAntialias(true)
    cg.setAllowsAntialiasing(true)

    let cs = CGColorSpaceCreateDeviceRGB()

    func ink(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }
    func wash(_ colors: [CGColor], from: CGPoint, to: CGPoint) {
        guard let gradient = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil) else { return }
        cg.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    wash([ink(0.86, 0.91, 0.99), ink(0.975, 0.985, 1), ink(0.94, 0.956, 0.98)],
         from: CGPoint(x: 0, y: ptH), to: CGPoint(x: 450, y: 80))

    // Folded translucent edges leave the center free for Finder's real drag targets.
    for layer in 0..<5 {
        let i = CGFloat(layer)
        cg.saveGState()
        cg.move(to: CGPoint(x: -4, y: 220 - i * 29))
        cg.addCurve(to: CGPoint(x: 664, y: 165 - i * 35),
                    control1: CGPoint(x: 170 + i * 24, y: -140 + i * 30),
                    control2: CGPoint(x: 480 - i * 20, y: 105 - i * 36))
        cg.addLine(to: CGPoint(x: 664, y: -2))
        cg.addLine(to: CGPoint(x: -4, y: -2))
        cg.closePath()
        cg.clip()
        wash([ink(0.34, 0.60, 0.88, 0.24), ink(1, 1, 1, 0.43), ink(0.51, 0.64, 0.94, 0.20)],
             from: CGPoint(x: 0, y: 0), to: CGPoint(x: 660, y: 90))
        cg.restoreGState()
    }

    let graphite = ink(0.075, 0.096, 0.14)
    cg.setFillColor(graphite)
    cg.addPath(CGPath(roundedRect: CGRect(x: 262, y: 392, width: 136, height: 52), cornerWidth: 15, cornerHeight: 15, transform: nil))
    cg.fillPath()
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.setStrokeColor(ink(0.78, 0.89, 1))
    cg.setLineWidth(1.65)
    cg.addLines(between: [CGPoint(x: 311, y: 406), CGPoint(x: 322, y: 406), CGPoint(x: 326, y: 412),
                          CGPoint(x: 332, y: 399), CGPoint(x: 337, y: 406), CGPoint(x: 349, y: 406)])
    cg.strokePath()
    cg.setStrokeColor(ink(0.18, 0.38, 0.69))
    cg.setLineWidth(3)
    cg.addLines(between: [CGPoint(x: 298, y: 236), CGPoint(x: 360, y: 236)])
    cg.move(to: CGPoint(x: 349, y: 247))
    cg.addLine(to: CGPoint(x: 360, y: 236))
    cg.addLine(to: CGPoint(x: 349, y: 225))
    cg.strokePath()

    func label(_ key: String, locale: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight) throws {
        let path = "Sources/SaumCore/Resources/\(locale).lproj/Localizable.strings"
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let strings = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        guard let text = strings?[key] else { throw NSError(domain: "SaumDMG", code: 4) }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                   .foregroundColor: NSColor(cgColor: graphite) ?? NSColor.black]
        let line = text as NSString
        let width = line.size(withAttributes: attrs).width
        line.draw(at: CGPoint(x: round((ptW - width) / 2), y: y), withAttributes: attrs)
    }
    try label("app.title", locale: "en", y: 333, size: 32, weight: .bold)
    try label("install.drag", locale: "zh-Hans", y: 76, size: 16, weight: .semibold)
    try label("install.drag", locale: "en", y: 53, size: 13, weight: .regular)
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "SaumDMG", code: 3)
    }
    try png.write(to: url)
}

try renderBackground(scale: 1, to: URL(fileURLWithPath: CommandLine.arguments[1]))
try renderBackground(scale: 2, to: URL(fileURLWithPath: CommandLine.arguments[2]))
SWIFT

tiffutil -cathidpicheck "$BG_1X" "$BG_2X" -out "$BG_TIFF" >/dev/null

# Embed AppIcon as the mounted DMG volume icon when available.
if [ -f "$ROOT_DIR/Assets/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Assets/AppIcon.icns" "$STAGE_DIR/.VolumeIcon.icns"
fi

# Create temporary read-write DMG with generous headroom for .DS_Store & HiDPI background.
# Uses a unique per-run mountpoint below so pre-existing user volumes sharing $VOL_NAME are never touched.
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    -size 40m \
    "$RW_DMG" >/dev/null

ATTACH_OUT="$(hdiutil attach -mountpoint "$MOUNT_DIR" -readwrite -noverify -noautoopen "$RW_DMG")"
ATTACHED_DEVICE="$(printf '%s\n' "$ATTACH_OUT" | awk '{print $1; exit}')"

if [ -z "$ATTACHED_DEVICE" ] || [ ! -d "$MOUNT_DIR" ]; then
    echo "Error: failed to mount temporary RW DMG" >&2
    exit 1
fi

if [ -f "$MOUNT_DIR/.VolumeIcon.icns" ] && command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$MOUNT_DIR" || true
fi
chflags hidden "$MOUNT_DIR/.background" "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true

# Apply Finder drag-to-Applications window geometry & background when running inside a GUI session.
if [ "${SAUM_DMG_HEADLESS:-0}" != "1" ] && pgrep -qx Finder; then
    osascript - "$MOUNT_DIR" "$(basename "$MOUNT_DIR")" <<'APPLESCRIPT'
on run argv
    set mountPath to POSIX file (item 1 of argv) as alias
    tell application "Finder"
        set targetVolume to disk (item 2 of argv)
        if (POSIX path of (targetVolume as alias)) is not (POSIX path of mountPath) then error "Ambiguous DMG mount"
        tell targetVolume
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set the bounds of container window to {220, 160, 880, 608}
            set viewOptions to the icon view options of container window
            set arrangement of viewOptions to not arranged
            set icon size of viewOptions to 112
            set text size of viewOptions to 13
            set background picture of viewOptions to file ".background:background.tiff"
            set position of item "Saum.app" of container window to {182, 184}
            set position of item "Applications" of container window to {478, 184}
            try
                set position of item ".background" of container window to {182, 620}
            end try
            try
                set position of item ".fseventsd" of container window to {330, 620}
            end try
            try
                set position of item ".VolumeIcon.icns" of container window to {478, 620}
            end try
            try
                set position of item ".DS_Store" of container window to {600, 620}
            end try
            close
            open
            update without registering applications
            delay 1.2
            close
        end tell
    end tell
end run
APPLESCRIPT

    # Wait for Finder to flush .DS_Store cleanly before detaching; fail loudly if missing.
    DS_OK=0
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if [ -f "$MOUNT_DIR/.DS_Store" ] && [ "$(stat -f%z "$MOUNT_DIR/.DS_Store")" -gt 512 ]; then
            DS_OK=1
            break
        fi
        sleep 0.4
    done
    if [ "$DS_OK" != "1" ]; then
        echo "Error: Finder did not flush .DS_Store into $MOUNT_DIR" >&2
        exit 1
    fi
fi

sync
hdiutil detach "$ATTACHED_DEVICE" -quiet || hdiutil detach "$ATTACHED_DEVICE" -force -quiet
ATTACHED_DEVICE=""

rm -f "$DMG_PATH" "$ROOT_DIR/dist/Saum.dmg"
echo "Creating compressed DMG: $DMG_PATH"
hdiutil convert "$RW_DMG" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "$DMG_PATH" >/dev/null

hdiutil verify "$DMG_PATH" >/dev/null
if [ "$RELEASE_BUILD" = "1" ]; then
    if [ -n "${SAUM_CODESIGN_KEYCHAIN:-}" ]; then
        codesign --force --timestamp --sign "$SAUM_CODESIGN_IDENTITY" --keychain "$SAUM_CODESIGN_KEYCHAIN" "$DMG_PATH"
    else
        codesign --force --timestamp --sign "$SAUM_CODESIGN_IDENTITY" "$DMG_PATH"
    fi
    codesign --verify --verbose=2 "$DMG_PATH"
fi
ln -sf "$DMG_NAME" "$ROOT_DIR/dist/Saum.dmg"

(
    cd "$ROOT_DIR/dist"
    LC_ALL=C /usr/bin/shasum -a 256 Saum-"${VERSION}"-macos-*.dmg > "$SHA_PATH"
)

echo "Packaged & verified DMG: $DMG_PATH"
cat "$SHA_PATH"
