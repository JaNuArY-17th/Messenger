#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MessengerNative"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_PATH/$APP_NAME"
SWIFT_BUNDLE="$BIN_PATH/${APP_NAME}_${APP_NAME}.bundle"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

# Copy SwiftPM resource bundle + direct copies of JS/CSS for guaranteed lookup
if [ -d "$SWIFT_BUNDLE" ]; then
    cp -R "$SWIFT_BUNDLE" "$RESOURCES_DIR/"
fi
cp "$ROOT_DIR/Sources/MessengerNative/Resources/bridge.js" "$RESOURCES_DIR/bridge.js"
cp "$ROOT_DIR/Sources/MessengerNative/Resources/strip.css" "$RESOURCES_DIR/strip.css"
cp "$ROOT_DIR/scripts/grab_messenger_cookies.py" "$RESOURCES_DIR/grab_messenger_cookies.py"
chmod +x "$RESOURCES_DIR/grab_messenger_cookies.py"

# Generate native macOS AppIcon.icns using Swift + iconutil if not present
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" "$ROOT_DIR/Sources/MessengerNative/Resources/Icons/chat-round.svg" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let chatIconPath = CommandLine.arguments[2]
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
    let inset = CGFloat(size) * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let corner = CGFloat(size) * 0.22
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: corner, yRadius: corner)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.00, green: 0.52, blue: 1.00, alpha: 1.0),
        NSColor(calibratedRed: 0.48, green: 0.24, blue: 1.00, alpha: 1.0),
        NSColor(calibratedRed: 0.96, green: 0.28, blue: 0.58, alpha: 1.0)
    ])!
    gradient.draw(in: bgPath, angle: -45)

    // Solar Bold chat glyph, recolored white for the existing gradient app icon.
    let s = CGFloat(size)
    let bubbleRect = NSRect(x: s * 0.20, y: s * 0.20, width: s * 0.60, height: s * 0.60)
    guard let svg = try? String(contentsOfFile: chatIconPath, encoding: .utf8),
          let data = svg.replacingOccurrences(of: "fill=\"black\"", with: "fill=\"#FFFFFF\"").data(using: .utf8),
          let chatImage = NSImage(data: data) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    chatImage.draw(in: bubbleRect)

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
