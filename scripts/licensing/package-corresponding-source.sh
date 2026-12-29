#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
DEST_DIR="${1:?usage: package-corresponding-source.sh DESTINATION_DIRECTORY}"
TMP_PARENT="${TMPDIR:-/tmp}"
STAGE_DIR="$(mktemp -d "$TMP_PARENT/MessengerNative-source.XXXXXX")"
SOURCE_DIR="$STAGE_DIR/MessengerNative"
ARCHIVE_PATH="$DEST_DIR/CorrespondingSource.zip"

cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

mkdir -p "$SOURCE_DIR" "$DEST_DIR"
for path in Package.swift Package.resolved LICENSE RELEASING.md Resources Tests Backend scripts docs .github; do
    if [[ -e "$ROOT_DIR/$path" ]]; then
        cp -R "$ROOT_DIR/$path" "$SOURCE_DIR/"
    fi
done
# Sources/ includes MacOS and Windows; omit multi-gigabyte Rust build output and local tool files.
if [[ -d "$ROOT_DIR/Sources" ]]; then
    tar -C "$ROOT_DIR" --exclude='Sources/Windows/target' --exclude='Sources/Windows/.tokenade' -cf - Sources | tar -C "$SOURCE_DIR" -xf -
fi

echo "==> Vendoring Go source and dependency licenses..."
# poly1305's source headers identify the Go Authors BSD-style license, but the
# fork omits the LICENSE file. Resolve it before go mod vendor switches module
# commands into vendor mode, then place the notice next to the vendored source.
CRYPTO_MODULE_DIR="$(cd "$SOURCE_DIR/Backend" && go list -m -f '{{.Dir}}' golang.org/x/crypto)"
if [[ ! -f "$CRYPTO_MODULE_DIR/LICENSE" ]]; then
    echo "Missing canonical Go Authors license required by vendored poly1305." >&2
    exit 1
fi
(cd "$SOURCE_DIR/Backend" && GOEXPERIMENT=jsonv2 go mod vendor)
mkdir -p "$SOURCE_DIR/Backend/vendor/github.com/beeper/poly1305"
cp "$CRYPTO_MODULE_DIR/LICENSE" "$SOURCE_DIR/Backend/vendor/github.com/beeper/poly1305/LICENSE"

echo "==> Verifying the source archive builds from vendored dependencies..."
(cd "$SOURCE_DIR/Backend" && GOEXPERIMENT=jsonv2 go build -mod=vendor -tags sqlite_fts5 -trimpath -o "$STAGE_DIR/MessengerBackend" .)

if command -v ditto >/dev/null; then
    ditto -c -k --norsrc --keepParent "$SOURCE_DIR" "$ARCHIVE_PATH"
else
    # Windows: the bsdtar that ships with the system writes zip archives.
    (cd "$STAGE_DIR" && "$(cygpath -S)/tar.exe" -a -cf "$(cygpath -w "$ARCHIVE_PATH")" MessengerNative)
fi
if command -v unzip >/dev/null; then
    unzip -t "$ARCHIVE_PATH" >/dev/null
else
    # Git for Windows does not always include unzip. Verify every entry's CRC.
    python -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1]); bad = z.testzip(); sys.exit("Invalid ZIP entry: " + bad if bad else 0)' "$(cygpath -w "$ARCHIVE_PATH")"
fi
echo "Corresponding source archive created: $ARCHIVE_PATH"
