#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Messenger"
TARGET_NAME="MessengerNative"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_PATH/$TARGET_NAME"
SWIFT_BUNDLE="$BIN_PATH/${TARGET_NAME}_${TARGET_NAME}.bundle"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$TARGET_NAME"
chmod +x "$MACOS_DIR/$TARGET_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

# Copy SwiftPM resource bundle + a direct CSS copy for guaranteed lookup.
if [ -d "$SWIFT_BUNDLE" ]; then
    cp -R "$SWIFT_BUNDLE" "$RESOURCES_DIR/"
fi
cp "$ROOT_DIR/Sources/MessengerNative/Integration/MessengerWeb/Resources/strip.css" "$RESOURCES_DIR/strip.css"
cp "$ROOT_DIR/scripts/grab_messenger_cookies.py" "$RESOURCES_DIR/grab_messenger_cookies.py"
chmod +x "$RESOURCES_DIR/grab_messenger_cookies.py"

# Generate native macOS AppIcon.icns using Swift + iconutil if not present
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" "$ROOT_DIR/Sources/MessengerNative/Resources/Icons/messenger-logo.png" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let logoPath = CommandLine.arguments[2]
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func renderIcon(size: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    guard let logo = NSImage(contentsOfFile: logoPath) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    logo.draw(in: rect)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for px in sizes {
    if let data = renderIcon(size: px) {
        if px <= 512 {
            try? data.write(to: URL(fileURLWithPath: "\(outDir)/icon_\(px)x\(px).png"))
        }
        if px >= 32 {
            let half = px / 2
            try? data.write(to: URL(fileURLWithPath: "\(outDir)/icon_\(half)x\(half)@2x.png"))
        }
    }
}
SWIFT

if command -v iconutil >/dev/null 2>&1; then
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
fi
rm -rf "$ICONSET_DIR"

echo "==> Ad-hoc code signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Verifying bundle..."
codesign --verify --deep --strict "$APP_BUNDLE"
du -sh "$APP_BUNDLE"
echo "Done! Single app bundle created at: $APP_BUNDLE"
