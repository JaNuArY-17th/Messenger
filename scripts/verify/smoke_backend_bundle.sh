#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
APP_BUNDLE="${1:-$ROOT_DIR/build/Messenger.app}"
HELPER="$APP_BUNDLE/Contents/Helpers/MessengerBackend"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/MessengerNative-backend-smoke.XXXXXX")"
HELPER_PID=""

cleanup() {
    exec 3>&- 2>/dev/null || true
    if [[ -n "$HELPER_PID" ]] && kill -0 "$HELPER_PID" 2>/dev/null; then
        kill -TERM "$HELPER_PID" 2>/dev/null || true
        wait "$HELPER_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

if [[ ! -x "$HELPER" ]]; then
    echo "Bundled backend helper is missing or not executable: $HELPER" >&2
    exit 1
fi
chmod 700 "$TMP_DIR"
for provider in messenger instagram zalo; do
    SOCKET_PATH="$TMP_DIR/$provider.sock"
    DATABASE_PATH="$TMP_DIR/$provider.sqlite"
    KEY_PIPE="$TMP_DIR/$provider.key"
    mkfifo "$KEY_PIPE"
    "$HELPER" -provider "$provider" -socket "$SOCKET_PATH" -database "$DATABASE_PATH" <"$KEY_PIPE" >/dev/null 2>&1 &
    HELPER_PID=$!
    exec 3>"$KEY_PIPE"
    dd if=/dev/urandom bs=32 count=1 >&3 2>/dev/null

    health_status=""
    for _ in $(seq 1 100); do
        if ! kill -0 "$HELPER_PID" 2>/dev/null; then
            echo "$provider backend exited before becoming ready." >&2
            exit 1
        fi
        health_status="$(curl --silent --max-time 1 --output /dev/null --write-out '%{http_code}' --unix-socket "$SOCKET_PATH" http://localhost/v1/health || true)"
        [[ "$health_status" == "200" ]] && break
        sleep 0.1
    done
    if [[ "$health_status" != "200" ]]; then
        echo "$provider health check returned HTTP ${health_status:-no response}." >&2
        exit 1
    fi
    if [[ "$provider" == "instagram" ]]; then
        protected_path="/v1/instagram/inbox"
    elif [[ "$provider" == "zalo" ]]; then
        protected_path="/v1/zalo/inbox"
    else
        protected_path="/v1/threads/smoke/draft"
    fi
    protected_status="$(curl --silent --max-time 1 --output /dev/null --write-out '%{http_code}' --unix-socket "$SOCKET_PATH" "http://localhost$protected_path" || true)"
    if [[ "$protected_status" != "401" ]]; then
        echo "$provider unauthenticated API returned $protected_status; expected 401." >&2
        exit 1
    fi
    socket_mode="$(stat -f '%Lp' "$SOCKET_PATH")"
    database_mode="$(stat -f '%Lp' "$DATABASE_PATH")"
    if [[ "$socket_mode" != "600" || "$database_mode" != "600" ]]; then
        echo "$provider permissions are too broad: socket=$socket_mode database=$database_mode." >&2
        exit 1
    fi
    kill -TERM "$HELPER_PID"
    wait "$HELPER_PID"
    HELPER_PID=""
    exec 3>&-
    if [[ -e "$SOCKET_PATH" ]]; then
        echo "$provider did not remove its socket during shutdown." >&2
        exit 1
    fi
    echo "Bundled $provider smoke passed: health=200, unauthenticated=401, socket/database=0600, clean shutdown."
done
