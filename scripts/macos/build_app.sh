#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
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
"$ROOT_DIR/scripts/macos/prepare_emoji_assets.sh"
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
    if [[ "${MESSENGER_UNIVERSAL_BUILD:-0}" == 1 ]]; then
        swift build -c release --arch arm64 --arch x86_64
        BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
    else
        # Match the universal build's Contents/Resources bundle layout and lookup.
        swift build -c release --build-system xcode --arch "$(uname -m)"
        BIN_PATH="$(swift build -c release --build-system xcode --arch "$(uname -m)" --show-bin-path)"
    fi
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
APP_VERSION="$(python3 "$ROOT_DIR/scripts/release/resolve_release_version.py")"
[[ "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid app version' >&2; exit 1; }
plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$CONTENTS_DIR/Info.plist"
DISPLAY_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CONTENTS_DIR/Info.plist")"
RELEASE_CHANNEL="$(/usr/libexec/PlistBuddy -c 'Print :MessengerReleaseChannel' "$CONTENTS_DIR/Info.plist" 2>/dev/null || true)"
if [[ -n "$RELEASE_CHANNEL" ]]; then DISPLAY_VERSION="$DISPLAY_VERSION ($RELEASE_CHANNEL)"; fi
plutil -replace CFBundleGetInfoString -string "$DISPLAY_VERSION" "$CONTENTS_DIR/Info.plist"
mkdir -p "$CONTENTS_DIR/Frameworks"
SPARKLE_FRAMEWORK="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [[ ! -d "$SPARKLE_FRAMEWORK" ]]; then swift package resolve; fi
ditto "$SPARKLE_FRAMEWORK" "$CONTENTS_DIR/Frameworks/Sparkle.framework"
BUILD_NUMBER="${MESSENGER_BUILD_NUMBER:-$(python3 "$ROOT_DIR/scripts/release/resolve_local_build_number.py")}"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo 'Invalid build number' >&2; exit 1; }
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$CONTENTS_DIR/Info.plist"
echo "==> App version: $DISPLAY_VERSION · Build $BUILD_NUMBER"

if [[ "${1:-}" == "--injection" ]]; then
    plutil -replace CFBundleIdentifier -string com.local.messengernative.dev "$CONTENTS_DIR/Info.plist"
    plutil -replace CFBundleDisplayName -string "Messenger Dev" "$CONTENTS_DIR/Info.plist"
    plutil -replace CFBundleName -string "Messenger Dev" "$CONTENTS_DIR/Info.plist"
    plutil -remove CFBundleURLTypes "$CONTENTS_DIR/Info.plist"
fi

echo "==> Building bundled local backend..."
export GOEXPERIMENT="${GOEXPERIMENT:-jsonv2}"
backend_ldflags="-s -w -extldflags=-Wl,-dead_strip"
if [[ "${MESSENGER_UNIVERSAL_BUILD:-0}" == 1 && "${1:-}" != "--injection" ]]; then
    (cd "$ROOT_DIR/Backend" && CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 CC="clang -arch arm64" go build -tags sqlite_fts5 -trimpath -ldflags="$backend_ldflags" -o "$HELPERS_DIR/backend-arm64" .)
    (cd "$ROOT_DIR/Backend" && CGO_ENABLED=1 GOOS=darwin GOARCH=amd64 CC="clang -arch x86_64" go build -tags sqlite_fts5 -trimpath -ldflags="$backend_ldflags" -o "$HELPERS_DIR/backend-x86_64" .)
    lipo -create "$HELPERS_DIR/backend-arm64" "$HELPERS_DIR/backend-x86_64" -output "$HELPERS_DIR/MessengerBackend"
    rm "$HELPERS_DIR/backend-arm64" "$HELPERS_DIR/backend-x86_64"
else
    (cd "$ROOT_DIR/Backend" && go build -tags sqlite_fts5 -trimpath -ldflags="$backend_ldflags" -o "$HELPERS_DIR/MessengerBackend" .)
fi
chmod +x "$HELPERS_DIR/MessengerBackend"
"$ROOT_DIR/scripts/licensing/copy-go-licenses.sh" "$RESOURCES_DIR/ThirdPartyLicenses"
cp "$ROOT_DIR/.build/artifacts/sparkle/Sparkle/LICENSE" "$RESOURCES_DIR/ThirdPartyLicenses/Sparkle-LICENSE.txt"
"$ROOT_DIR/scripts/licensing/package-corresponding-source.sh" "$RESOURCES_DIR"

# Copy the SwiftPM resource bundle.
cp -R "$SWIFT_BUNDLE" "$RESOURCES_DIR/"

# Build a valid macOS iconset from the same logo used in the app.
echo "==> Building macOS app icon..."
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
LOGO_PATH="$ROOT_DIR/Sources/MacOS/Resources/Icons/messenger-logo.png"
if [[ ! -s "$LOGO_PATH" ]]; then
    echo "App logo missing: $LOGO_PATH" >&2
    exit 1
fi
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"
for icon_size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
        pixels=$((icon_size * scale))
        sips -z "$pixels" "$pixels" "$LOGO_PATH" \
            --out "$ICONSET_DIR/icon_${icon_size}x${icon_size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
if [[ ! -s "$RESOURCES_DIR/AppIcon.icns" ]]; then
    echo "App icon generation failed." >&2
    exit 1
fi
rm -rf "$ICONSET_DIR"

"$ROOT_DIR/scripts/verify/verify_native_bundle.sh" "$APP_BUNDLE"
TMPDIR=/tmp "$ROOT_DIR/scripts/verify/smoke_backend_bundle.sh" "$APP_BUNDLE"

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
SIGN_OPTS=(--force)
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    SIGN_OPTS+=(--options runtime)
fi
echo "==> Code signing $APP_BUNDLE (identity: $SIGN_IDENTITY)..."
if [[ -f "$APP_BUNDLE/Contents/Helpers/MessengerBackend" ]]; then
    codesign "${SIGN_OPTS[@]}" --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/Helpers/MessengerBackend"
fi
if [[ -d "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework" ]]; then
    find "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework" -type f \( -perm +111 -o -name "*.dylib" \) | while read -r bin; do
        codesign "${SIGN_OPTS[@]}" --sign "$SIGN_IDENTITY" "$bin"
    done
    codesign "${SIGN_OPTS[@]}" --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
fi
codesign "${SIGN_OPTS[@]}" --sign "$SIGN_IDENTITY" --entitlements "$ROOT_DIR/scripts/macos/call-media.entitlements" "$APP_BUNDLE"

echo "==> Verifying bundle..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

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
