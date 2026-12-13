#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:-$ROOT_DIR/build/MessengerNative.app}"
HELPER="$APP_BUNDLE/Contents/Helpers/MessengerBackend"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/MessengerNative-backend-smoke.XXXXXX")"
SOCKET_PATH="$TMP_DIR/backend.sock"
DATABASE_PATH="$TMP_DIR/messenger.sqlite"
KEY_PIPE="$TMP_DIR/database-key.pipe"

if [[ ! -x "$HELPER" ]]; then
    echo "Bundled backend helper is missing or not executable: $HELPER" >&2
    exit 1
fi

chmod 700 "$TMP_DIR"
mkfifo "$KEY_PIPE"
"$HELPER" -socket "$SOCKET_PATH" -database "$DATABASE_PATH" <"$KEY_PIPE" >/dev/null 2>&1 &
HELPER_PID=$!

cleanup() {
    exec 3>&- 2>/dev/null || true
    if kill -0 "$HELPER_PID" 2>/dev/null; then
        kill -TERM "$HELPER_PID" 2>/dev/null || true
        wait "$HELPER_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

exec 3>"$KEY_PIPE"
dd if=/dev/urandom bs=32 count=1 >&3 2>/dev/null

health_status=""
for _ in $(seq 1 100); do
    if ! kill -0 "$HELPER_PID" 2>/dev/null; then
        echo "Bundled backend exited before becoming ready." >&2
        exit 1
    fi
    health_status="$(curl --silent --max-time 1 --output /dev/null --write-out '%{http_code}' --unix-socket "$SOCKET_PATH" http://localhost/v1/health || true)"
    [[ "$health_status" == "200" ]] && break
    sleep 0.1
done
if [[ "$health_status" != "200" ]]; then
    echo "Bundled backend health check returned HTTP ${health_status:-no response}." >&2
    exit 1
fi

draft_status="$(curl --silent --max-time 1 --output /dev/null --write-out '%{http_code}' --unix-socket "$SOCKET_PATH" http://localhost/v1/threads/smoke/draft || true)"
if [[ "$draft_status" != "401" ]]; then
    echo "Unauthenticated draft API returned HTTP ${draft_status:-no response}; expected 401." >&2
    exit 1
fi

socket_mode="$(stat -f '%Lp' "$SOCKET_PATH")"
database_mode="$(stat -f '%Lp' "$DATABASE_PATH")"
if [[ "$socket_mode" != "600" || "$database_mode" != "600" ]]; then
    echo "Backend permissions are too broad (socket=$socket_mode, database=$database_mode)." >&2
    exit 1
fi

kill -TERM "$HELPER_PID"
wait "$HELPER_PID"
if [[ -e "$SOCKET_PATH" ]]; then
    echo "Backend did not remove its socket during shutdown." >&2
    exit 1
fi
HELPER_PID=""
trap - EXIT
exec 3>&-
echo "Bundled backend smoke passed: health=200, unauthenticated draft=401, socket/database=0600, clean shutdown."
