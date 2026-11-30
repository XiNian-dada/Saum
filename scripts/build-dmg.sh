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
MOUNT_DIR=""

cleanup() {
    if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
        hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet || true
    fi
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

    // Refined Apple Platinum-Mist canvas (clean high-contrast readability for Finder icon labels in both Light & Dark Mode)
    let bgColors = [
        CGColor(colorSpace: cs, components: [0.955, 0.960, 0.975, 1.0])!,
        CGColor(colorSpace: cs, components: [0.905, 0.916, 0.942, 1.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: ptH), end: CGPoint(x: 0, y: 0), options: [])
    }

    // Subtle soft Cupertino studio top-center radial glow
    let haloColors = [
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.78])!,
        CGColor(colorSpace: cs, components: [0.40, 0.60, 0.96, 0.08])!,
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.0])!
    ] as CFArray
    if let halo = CGGradient(colorsSpace: cs, colors: haloColors, locations: [0.0, 0.45, 1.0]) {
        cg.drawRadialGradient(
            halo,
            startCenter: CGPoint(x: ptW * 0.5, y: ptH * 0.78),
            startRadius: 0,
            endCenter: CGPoint(x: ptW * 0.5, y: ptH * 0.78),
            endRadius: 310,
            options: [.drawsAfterEndLocation]
        )
    }

    // Precision miniature MacBook notch peninsula motif at very top center (y=ptH in unflipped AppKit coords)
    let notchW: CGFloat = 112
    let notchH: CGFloat = 18
    let ear: CGFloat = 7
    let br: CGFloat = 8
    let k: CGFloat = 0.58
    let nx0 = (ptW - notchW) * 0.5
    let nx1 = nx0 + notchW
    let nyTop = ptH
    let nyBot = ptH - notchH

    let notchPath = CGMutablePath()
    notchPath.move(to: CGPoint(x: nx0, y: nyTop))
    notchPath.addCurve(
        to: CGPoint(x: nx0 + ear, y: nyTop - ear),
        control1: CGPoint(x: nx0 + ear * k, y: nyTop),
        control2: CGPoint(x: nx0 + ear, y: nyTop - ear * (1 - k))
    )
    notchPath.addLine(to: CGPoint(x: nx0 + ear, y: nyBot + br))
    notchPath.addCurve(
        to: CGPoint(x: nx0 + ear + br, y: nyBot),
        control1: CGPoint(x: nx0 + ear, y: nyBot + br * (1 - k)),
        control2: CGPoint(x: nx0 + ear + br * (1 - k), y: nyBot)
    )
    notchPath.addLine(to: CGPoint(x: nx1 - ear - br, y: nyBot))
    notchPath.addCurve(
        to: CGPoint(x: nx1 - ear, y: nyBot + br),
        control1: CGPoint(x: nx1 - ear - br * (1 - k), y: nyBot),
        control2: CGPoint(x: nx1 - ear, y: nyBot + br * (1 - k))
    )
    notchPath.addLine(to: CGPoint(x: nx1 - ear, y: nyTop - ear))
    notchPath.addCurve(
        to: CGPoint(x: nx1, y: nyTop),
        control1: CGPoint(x: nx1 - ear, y: nyTop - ear * (1 - k)),
        control2: CGPoint(x: nx1 - ear * k, y: nyTop)
    )
    notchPath.closeSubpath()
    cg.setFillColor(CGColor(colorSpace: cs, components: [0.09, 0.10, 0.12, 0.92])!)
    cg.addPath(notchPath)
    cg.fillPath()

    // Subtle frosted landing pads behind icon drop zones (aligned to Finder icon center at y=198 on 660x420 content canvas)
    let iconCenterY: CGFloat = ptH - 200
    for cx in [CGFloat(182), CGFloat(478)] {
        let padRect = CGRect(x: cx - 76, y: iconCenterY - 76, width: 152, height: 152)
        let padPath = CGPath(roundedRect: padRect, cornerWidth: 30, cornerHeight: 30, transform: nil)
        cg.setFillColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.62])!)
        cg.addPath(padPath)
        cg.fillPath()
        cg.setStrokeColor(CGColor(colorSpace: cs, components: [0.10, 0.14, 0.22, 0.09])!)
        cg.setLineWidth(1.0)
        cg.addPath(padPath)
        cg.strokePath()
    }

    // Crisp Apple-style drag chevron arrow between Saum.app and Applications
    let arrowY = iconCenterY
    let arrowStartX: CGFloat = 294
    let arrowEndX: CGFloat = 366
    let arrowHead: CGFloat = 11

    cg.setStrokeColor(CGColor(colorSpace: cs, components: [0.16, 0.44, 0.96, 0.85])!)
    cg.setLineWidth(2.6)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.beginPath()
    cg.move(to: CGPoint(x: arrowStartX, y: arrowY))
    cg.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    cg.move(to: CGPoint(x: arrowEndX - arrowHead, y: arrowY + arrowHead * 0.82))
    cg.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    cg.addLine(to: CGPoint(x: arrowEndX - arrowHead, y: arrowY - arrowHead * 0.82))
    cg.strokePath()

    // Brand Header: Saum — The Edge, refined.
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center

    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 24, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.94),
        .kern: -0.4,
        .paragraphStyle: paragraph
    ]
    let taglineAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.26, green: 0.30, blue: 0.38, alpha: 0.78),
        .kern: 0.2,
        .paragraphStyle: paragraph
    ]
    let hintAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.24, green: 0.28, blue: 0.36, alpha: 0.78),
        .paragraphStyle: paragraph
    ]

    ("Saum" as NSString).draw(in: NSRect(x: 0, y: ptH - 70, width: ptW, height: 30), withAttributes: titleAttrs)
    ("The Edge, refined." as NSString).draw(in: NSRect(x: 0, y: ptH - 92, width: ptW, height: 20), withAttributes: taglineAttrs)
    ("Drag Saum to Applications  ·  将 Saum 拖入 Applications 即可安装" as NSString)
        .draw(in: NSRect(x: 0, y: 34, width: ptW, height: 20), withAttributes: hintAttrs)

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

# Detach any previously mounted read-only DMG volumes sharing this volume name so Finder
# unambiguously targets our fresh read-write volume when writing .DS_Store layout metadata.
for existing_vol in "/Volumes/$VOL_NAME" "/Volumes/$VOL_NAME "[0-9]*; do
    if [ -d "$existing_vol" ]; then
        hdiutil detach "$existing_vol" -quiet || true
    fi
done

# Create temporary read-write DMG with generous headroom for .DS_Store & HiDPI background.
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    -size 40m \
    "$RW_DMG" >/dev/null

ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_DIR="$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"

if [ -z "$MOUNT_DIR" ] || [ ! -d "$MOUNT_DIR" ]; then
    echo "Error: failed to mount temporary RW DMG" >&2
    exit 1
fi

if [ -f "$MOUNT_DIR/.VolumeIcon.icns" ] && command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$MOUNT_DIR" || true
fi
chflags hidden "$MOUNT_DIR/.background" "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true

# Apply Finder drag-to-Applications window geometry & background when running inside a GUI session.
if [ "${SAUM_DMG_HEADLESS:-0}" != "1" ] && pgrep -qx Finder; then
    MOUNT_DISK_NAME="$(basename "$MOUNT_DIR")"
    osascript - "$MOUNT_DISK_NAME" <<'APPLESCRIPT'
on run argv
    set diskName to item 1 of argv
    tell application "Finder"
        tell disk diskName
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
hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet
MOUNT_DIR=""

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
