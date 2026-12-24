#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:-$ROOT_DIR/build/Messenger.app}"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "Native app bundle not found: $APP_BUNDLE" >&2
    exit 1
fi

FORBIDDEN_SOURCE='WKWebView|WebKit|JavaScriptCore|evaluateJavaScript|document\.(querySelector|getElementById|createElement|addEventListener)|window\.(document|webkit|__MessengerBridge)|Integration/MessengerWeb'
if rg -n "$FORBIDDEN_SOURCE" "$ROOT_DIR/Sources" "$ROOT_DIR/Resources" "$ROOT_DIR/Package.swift" \
    --glob '!**/InstagramAuthenticationView.swift' \
    --glob '!**/Infrastructure/Calls/WebKit/*.swift' \
    --glob '!**/Features/Calls/CallWindowView.swift'; then
    echo "Unexpected WebKit or DOM integration was found in app sources." >&2
    exit 1
fi
if rg -n 'JavaScriptCore|evaluateJavaScript|document\.|window\.(document|webkit|__MessengerBridge)' \
    "$ROOT_DIR/Sources/MessengerNative/Providers/Instagram/InstagramAuthenticationView.swift"; then
    echo "Instagram authentication must not inject scripts into WebKit." >&2
    exit 1
fi

if rg -n 'grab_messenger_cookies\.py|python3' "$ROOT_DIR/Sources" "$ROOT_DIR/scripts/build_app.sh" "$ROOT_DIR/Package.swift"; then
    echo "The bundled app must not depend on an external Python cookie-import runtime." >&2
    exit 1
fi

if find "$ROOT_DIR/Sources" "$ROOT_DIR/Resources" -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.html' \) -print -quit | rg .; then
    echo "Web or DOM script source was found in the app source tree." >&2
    exit 1
fi

if find "$APP_BUNDLE" -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.html' -o -name 'BridgeBootstrap.js' -o -name 'BridgeCommand.js' \) -print -quit | rg .; then
    echo "Web or bridge resources were found in the packaged app." >&2
    exit 1
fi

# SwiftPM's Bundle.module uses the package and target names.
RESOURCE_BUNDLE="$APP_BUNDLE/Contents/Resources/Messenger_MessengerNative.bundle"
if [[ ! -f "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" ]]; then
    echo "Embedded Sparkle framework missing." >&2
    exit 1
fi
if ! otool -l "$APP_BUNDLE/Contents/MacOS/Messenger" | grep -F '@executable_path/../Frameworks' >/dev/null; then
    echo "Sparkle framework search path missing." >&2
    exit 1
fi
ICON_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$APP_BUNDLE/Contents/Info.plist")"
ICON_PATH="$APP_BUNDLE/Contents/Resources/${ICON_NAME%.icns}.icns"
if [[ -z "$ICON_NAME" || ! -s "$ICON_PATH" ]] || [[ "$(xxd -p -l 4 "$ICON_PATH")" != "69636e73" ]]; then
    echo "Missing or invalid macOS app icon: $ICON_PATH" >&2
    exit 1
fi
for resource in \
    "Contents/Resources/Icons/messenger-logo.png" \
    "Contents/Resources/Fonts/GoogleSansText-Regular.ttf" \
    "Contents/Resources/Fonts/GoogleSansText-Medium.ttf" \
    "Contents/Resources/Fonts/GoogleSansText-Bold.ttf" \
    "Contents/Resources/Emoji/emoji_facebook_map.json" \
    "Contents/Resources/Emoji/sheet_facebook_64.webp" \
    "Contents/Resources/emoji-test.txt"
do
    if [[ ! -f "$RESOURCE_BUNDLE/$resource" ]]; then
        echo "Required Swift resource missing: $RESOURCE_BUNDLE/$resource" >&2
        exit 1
    fi
done

for executable in \
    "$APP_BUNDLE/Contents/MacOS/Messenger" \
    "$APP_BUNDLE/Contents/Helpers/MessengerBackend"
do
    if [[ ! -x "$executable" ]]; then
        echo "Expected executable missing: $executable" >&2
        exit 1
    fi
    if otool -L "$executable" | rg -q '/JavaScriptCore\.framework/' ||
       { [[ "$executable" == *MessengerBackend ]] && otool -L "$executable" | rg -q '/WebKit\.framework/'; }; then
        echo "Unexpected web framework dependency of $executable" >&2
        exit 1
    fi
done

echo "Verified native app bundle and isolated Instagram login surface: $APP_BUNDLE"
