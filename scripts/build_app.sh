#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Messenger"
TARGET_NAME="MessengerNative"
BUILD_DIR="${MESSENGER_BUILD_DIR:-$ROOT_DIR/build}"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
if [[ "${1:-}" == "--injection" ]]; then
    BUILD_DIR="$BUILD_DIR/injection"
    APP_BUNDLE="$BUILD_DIR/Messenger Dev.app"
fi
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
HELPERS_DIR="$CONTENTS_DIR/Helpers"

cd "$ROOT_DIR"
if [[ "${1:-}" == "--injection" ]]; then
    echo "==> Building Messenger Dev with InjectionIII..."
    if [[ ! -d /Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle ]]; then
        echo "Install InjectionIII.app in /Applications first." >&2
        exit 1
    fi
    if pgrep -x "$APP_NAME" >/dev/null; then
        echo "Quit Messenger and Messenger Dev before starting InjectionIII." >&2
        exit 1
    fi
    # InjectionIII looks up each file's compiler command in the Xcode build log.
    DERIVED_DATA="$HOME/Library/Developer/Xcode/DerivedData/MessengerNativeInjection-$(pwd | cksum | cut -d' ' -f1)"
    xcodebuild -quiet -scheme "$APP_NAME" -destination "platform=macOS,arch=$(uname -m)" \
        -derivedDataPath "$DERIVED_DATA" -configuration Debug EMIT_FRONTEND_COMMAND_LINES=YES \
        'OTHER_SWIFT_FLAGS=$(inherited) -DINJECTION -Xfrontend -enable-experimental-opaque-type-erasure' \
        'OTHER_LDFLAGS=$(inherited) -Xlinker -interposable' build
    BIN_PATH="$DERIVED_DATA/Build/Products/Debug"
else
    swift build -c release
    BIN_PATH="$(swift build -c release --show-bin-path)"
fi
EXECUTABLE="$BIN_PATH/$APP_NAME"
SWIFT_BUNDLE="$BIN_PATH/${APP_NAME}_${TARGET_NAME}.bundle"
if [[ ! -d "$SWIFT_BUNDLE" ]]; then
    echo "Required Swift resource bundle missing: $SWIFT_BUNDLE" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$HELPERS_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

if [[ "${1:-}" == "--injection" ]]; then
    plutil -replace CFBundleIdentifier -string com.local.messengernative.dev "$CONTENTS_DIR/Info.plist"
    plutil -replace CFBundleDisplayName -string "Messenger Dev" "$CONTENTS_DIR/Info.plist"
    plutil -replace CFBundleName -string "Messenger Dev" "$CONTENTS_DIR/Info.plist"
    plutil -remove CFBundleURLTypes "$CONTENTS_DIR/Info.plist"
fi

echo "==> Building bundled local backend..."
export GOEXPERIMENT="${GOEXPERIMENT:-jsonv2}"
(cd "$ROOT_DIR/Backend" && go build -tags sqlite_fts5 -trimpath -ldflags="-s -w" -o "$HELPERS_DIR/MessengerBackend" .)
chmod +x "$HELPERS_DIR/MessengerBackend"
"$ROOT_DIR/scripts/copy-go-licenses.sh" "$RESOURCES_DIR/ThirdPartyLicenses"
"$ROOT_DIR/scripts/package-corresponding-source.sh" "$RESOURCES_DIR"

# Copy the SwiftPM resource bundle.
cp -R "$SWIFT_BUNDLE" "$RESOURCES_DIR/"

"$ROOT_DIR/scripts/verify_native_bundle.sh" "$APP_BUNDLE"
TMPDIR=/tmp "$ROOT_DIR/scripts/smoke_backend_bundle.sh" "$APP_BUNDLE"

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

SIGNING_IDENTITY="${MESSENGER_NATIVE_SIGNING_IDENTITY:-}"
NOTARY_PROFILE="${MESSENGER_NATIVE_NOTARY_PROFILE:-}"

if [[ "${1:-}" == "--injection" ]]; then
    # Local hot reload needs ad-hoc signing and must never be notarized.
    SIGNING_IDENTITY=""
    NOTARY_PROFILE=""
fi

if [[ -n "$SIGNING_IDENTITY" ]]; then
    echo "==> Signing helper and app with hardened runtime..."
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$HELPERS_DIR/MessengerBackend"
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$MACOS_DIR/$APP_NAME"
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$APP_BUNDLE"
else
    echo "==> Ad-hoc code signing $APP_BUNDLE..."
    codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "==> Verifying bundle..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ -n "$NOTARY_PROFILE" ]]; then
    if [[ -z "$SIGNING_IDENTITY" ]]; then
        echo "MESSENGER_NATIVE_NOTARY_PROFILE requires MESSENGER_NATIVE_SIGNING_IDENTITY." >&2
        exit 1
    fi
    NOTARY_ARCHIVE="$BUILD_DIR/$APP_NAME-notarize.zip"
    echo "==> Submitting $APP_BUNDLE for notarization..."
    ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_ARCHIVE"
    xcrun notarytool submit "$NOTARY_ARCHIVE" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
    rm -f "$NOTARY_ARCHIVE"
fi

du -sh "$APP_BUNDLE"
echo "Done! Single app bundle created at: $APP_BUNDLE"

if [[ "${1:-}" == "--injection" ]]; then
    LOG="$BUILD_DIR/injection.log"
    : > "$LOG"
    # Override the cached log from other checkouts. InjectionIII scans the enclosing directory.
    BUILD_LOGS=("$DERIVED_DATA"/Logs/Build/*.xcactivitylog)
    open -n --env "INJECTION_DIRECTORIES=$ROOT_DIR/Sources,$DERIVED_DATA/Logs/Build" \
        --env "INJECTION_STANDALONE=1" --env "NSUnbufferedIO=YES" \
        --stdout "$LOG" --stderr "$BUILD_DIR/stderr.log" "$APP_BUNDLE" \
        --args -HotReloadingBuildLogsDir "${BUILD_LOGS[0]}"
    # Standalone InjectionIII consumes the first file event to locate build logs.
    # Prime it with a non-source change so the first editor save is injected.
    for ((i=0; i<80; i++)); do
        if grep -q 'Standalone InjectionIII available' "$LOG"; then
            echo "$$" > "$DERIVED_DATA/Logs/Build/.injection-ready"
            sleep 1.5
            break
        fi
        sleep 0.1
    done
    echo "InjectionIII log: $LOG"
fi
