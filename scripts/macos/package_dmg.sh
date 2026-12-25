#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
app="${1:-$root/build/Messenger.app}"
output="${2:-$root/build/Messenger-macos.dmg}"
[[ -d "$app" ]] || { echo "Missing app: $app" >&2; exit 1; }
stage="$(mktemp -d "${TMPDIR:-/tmp}/messenger-dmg.XXXXXX")"
cleanup() { rm -rf "$stage"; }
trap cleanup EXIT
ditto "$app" "$stage/Messenger.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname Messenger -srcfolder "$stage" -format UDZO -ov "$output"
hdiutil verify "$output"
