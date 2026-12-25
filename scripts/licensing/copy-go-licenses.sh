#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
DEST_DIR="${1:?usage: copy-go-licenses.sh DESTINATION}"
mkdir -p "$DEST_DIR"
cp "$ROOT_DIR/LICENSE" "$DEST_DIR/MessengerNative-MIT-LICENSE"

manifest="$DEST_DIR/manifest.txt"
development_manifest="$DEST_DIR/development-module-inventory.txt"
: > "$manifest"
printf 'Module\tVersion\tLicense inventory\n' > "$development_manifest"

runtime_modules="$(mktemp)"
trap 'rm -f "$runtime_modules"' EXIT
cd "$ROOT_DIR/Backend"
export GOEXPERIMENT="${GOEXPERIMENT:-jsonv2}"
go list -deps -tags sqlite_fts5 -f '{{with .Module}}{{.Path}}{{end}}' . | sort -u > "$runtime_modules"

while IFS='|' read -r module_path version module_dir; do
    [ -n "$module_path" ] || continue
    slug="$(printf '%s@%s' "$module_path" "$version" | tr '/:' '__')"
    license_dir="$DEST_DIR/$slug"
    mkdir -p "$license_dir"
    is_runtime=false
    if grep -F -x -q "$module_path" "$runtime_modules"; then
        is_runtime=true
    fi
    found=false
    while IFS= read -r license_file; do
        [ -n "$license_file" ] || continue
        relative_path="${license_file#"$module_dir"/}"
        mkdir -p "$license_dir/$(dirname "$relative_path")"
        cp "$license_file" "$license_dir/$relative_path"
        found=true
    done < <(if [ -d "$module_dir" ]; then find "$module_dir" -type f \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \) -print | sort; fi)
    if [ "$found" = true ]; then
        if [ "$is_runtime" = true ]; then
            printf '%s\t%s\tlicense files included\n' "$module_path" "$version" >> "$manifest"
        else
            printf '%s\t%s\tlicense files included (not linked into helper)\n' "$module_path" "$version" >> "$development_manifest"
        fi
    elif [ "$module_path" = "github.com/beeper/poly1305" ]; then
        # This fork omits the LICENSE file even though its Go source headers
        # explicitly say they are governed by the Go Authors' BSD-style license.
        # Carry the canonical license from the x/crypto module already in the
        # resolved module graph, and fail the bundle if that source is absent.
        crypto_dir="$(cd "$ROOT_DIR/Backend" && go list -m -f '{{.Dir}}' golang.org/x/crypto)"
        if [ ! -f "$crypto_dir/LICENSE" ]; then
            printf 'missing canonical Go Authors license for %s\n' "$module_path" >&2
            exit 1
        fi
        cp "$crypto_dir/LICENSE" "$license_dir/LICENSE-Go-Authors-BSD"
        if [ "$is_runtime" = true ]; then
            printf '%s\t%s\tGo Authors BSD-style license included from golang.org/x/crypto\n' "$module_path" "$version" >> "$manifest"
        else
            printf '%s\t%s\tGo Authors BSD-style license included from golang.org/x/crypto (not linked into helper)\n' "$module_path" "$version" >> "$development_manifest"
        fi
    elif [ "$module_dir" = "$ROOT_DIR/Backend" ]; then
        printf '%s\t%s\tmain module; repository license included\n' "$module_path" "$version" >> "$manifest"
    elif [ "$is_runtime" = true ]; then
        printf 'runtime dependency %s@%s has no license file; refusing to create release manifest\n' "$module_path" "$version" >&2
        exit 1
    else
        printf '%s\t%s\tno license file discovered (not linked into helper)\n' "$module_path" "$version" >> "$development_manifest"
    fi
done < <(cd "$ROOT_DIR/Backend" && go list -m -f '{{.Path}}|{{.Version}}|{{.Dir}}' all | sort)
