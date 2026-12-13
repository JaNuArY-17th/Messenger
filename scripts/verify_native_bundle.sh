#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:-$ROOT_DIR/build/MessengerNative.app}"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "Native app bundle not found: $APP_BUNDLE" >&2
    exit 1
fi

FORBIDDEN_SOURCE='WKWebView|WebKit|JavaScriptCore|evaluateJavaScript|document\.|window\.(document|webkit|__MessengerBridge)|Integration/MessengerWeb'
if rg -n "$FORBIDDEN_SOURCE" "$ROOT_DIR/Sources" "$ROOT_DIR/Resources" "$ROOT_DIR/Package.swift"; then
    echo "WebKit or DOM integration was found in native app sources." >&2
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

for executable in \
    "$APP_BUNDLE/Contents/MacOS/MessengerNative" \
    "$APP_BUNDLE/Contents/Helpers/MessengerBackend"
do
    if [[ ! -x "$executable" ]]; then
        echo "Expected executable missing: $executable" >&2
        exit 1
    fi
    if otool -L "$executable" | rg -q '/(WebKit|JavaScriptCore)\.framework/'; then
        echo "WebKit framework is a direct dependency of $executable" >&2
        exit 1
    fi
done

echo "Verified native-only source and app bundle: $APP_BUNDLE"
