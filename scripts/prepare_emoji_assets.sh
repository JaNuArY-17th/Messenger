#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
EMOJI_DIR="$ROOT_DIR/Sources/MessengerNative/Resources/Emoji"
MAP_FILE="$EMOJI_DIR/emoji_facebook_map.json"
WEBP_FILE="$EMOJI_DIR/sheet_facebook_64.webp"
EMOJI_VERSION="${EMOJI_DATASOURCE_VERSION:-16.0.0}"
FORCE=0

if [[ "${1:-}" == "--force" ]]; then
    FORCE=1
fi

if [[ "$FORCE" -eq 0 && -s "$MAP_FILE" && -s "$WEBP_FILE" ]]; then
    echo "==> Meta emoji assets ready: $EMOJI_DIR"
    exit 0
fi

for tool in curl python3 cwebp; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Missing required tool '$tool' to build Meta emoji assets." >&2
        if [[ "$tool" == "cwebp" ]]; then
            echo "Install it with: brew install webp" >&2
        fi
        exit 1
    fi
done

echo "==> Preparing Meta/Facebook emoji assets (emoji-datasource-facebook@${EMOJI_VERSION})..."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BASE_URL="https://cdn.jsdelivr.net/npm/emoji-datasource-facebook@${EMOJI_VERSION}"
if ! curl -fsSL "${BASE_URL}/img/facebook/sheets-clean/64.png" -o "$TMP_DIR/sheet_facebook_64.png"; then
    curl -fsSL "${BASE_URL}/img/facebook/sheets/64.png" -o "$TMP_DIR/sheet_facebook_64.png"
fi
curl -fsSL "${BASE_URL}/emoji.json" -o "$TMP_DIR/emoji.json"

mkdir -p "$EMOJI_DIR"

python3 - "$TMP_DIR/emoji.json" "$MAP_FILE" <<'EOF'
import json
import sys

src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)

fb_entries = [e for e in data if e.get("has_img_facebook")]
max_x = max(e["sheet_x"] for e in fb_entries)
max_y = max(e["sheet_y"] for e in fb_entries)

entries = {}
def add(entry):
    if not entry.get("has_img_facebook"):
        return
    uni = entry.get("unified", "").lower()
    if uni:
        entries[uni] = [entry["sheet_x"], entry["sheet_y"]]
    nq = (entry.get("non_qualified") or "").lower()
    if nq and nq not in entries:
        entries[nq] = [entry["sheet_x"], entry["sheet_y"]]

for e in data:
    add(e)
    for var in (e.get("skin_variations") or {}).values():
        add(var)

out = {
    "cellSize": 66,
    "imageSize": 64,
    "padding": 1,
    "columns": max_x + 1,
    "rows": max_y + 1,
    "entries": dict(sorted(entries.items())),
}

with open(dst, "w", encoding="utf-8") as f:
    json.dump(out, f, separators=(",", ":"))
EOF

cwebp -quiet -q 88 -alpha_q 100 -m 4 "$TMP_DIR/sheet_facebook_64.png" -o "$WEBP_FILE"

if [[ ! -s "$MAP_FILE" || ! -s "$WEBP_FILE" ]]; then
    echo "Failed to generate Meta emoji assets in $EMOJI_DIR" >&2
    exit 1
fi

echo "==> Generated Meta emoji assets in $EMOJI_DIR"
ls -lh "$MAP_FILE" "$WEBP_FILE"
