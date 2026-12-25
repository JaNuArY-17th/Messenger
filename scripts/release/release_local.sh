#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
[[ "$(git branch --show-current)" == main ]] || { echo 'Run from main.' >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo 'Commit all changes before releasing.' >&2; exit 1; }
git fetch origin main
sha="$(git rev-parse HEAD)"
[[ "$sha" == "$(git rev-parse origin/main)" ]] || { echo 'Push main before releasing.' >&2; exit 1; }
repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
tags="$(gh release list --limit 1000 --json tagName --jq '.[].tagName')"
version="$(MESSENGER_RELEASE_TAGS="$tags" python3 scripts/release/resolve_release_version.py --next)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid version.' >&2; exit 1; }
channel="$(/usr/libexec/PlistBuddy -c 'Print :MessengerReleaseChannel' Resources/Info.plist 2>/dev/null || true)"
# Preserve monotonic build numbers across the former CI and local releases.
run_number="$(gh api "repos/$repo/actions/workflows/macos-app.yml/runs?per_page=1" --jq '.workflow_runs[0].run_number // 0')"
build=$((run_number + 1))
while IFS= read -r tag; do
    if [[ "$tag" =~ -build\.([1-9][0-9]*)$ ]]; then
        number="${BASH_REMATCH[1]}"
        if (( number >= build )); then build=$((number + 1)); fi
    fi
done <<< "$tags"
tag="v${version}-build.${build}"
out="$root/build/local-release-$build"
[[ ! -e "$out" ]] || { echo "Build output already exists: $out" >&2; exit 1; }
echo "Building $tag from $sha"
swift test
(cd Backend && GOEXPERIMENT=jsonv2 go test -tags sqlite_fts5 -race -count=1 ./... && GOEXPERIMENT=jsonv2 go vet -tags sqlite_fts5 ./...)
MESSENGER_BUILD_DIR="$out" MESSENGER_RELEASE_VERSION="$version" MESSENGER_BUILD_NUMBER="$build" MESSENGER_UNIVERSAL_BUILD=1 ./scripts/macos/build_app.sh
for binary in "$out/Messenger.app/Contents/MacOS/Messenger" "$out/Messenger.app/Contents/Helpers/MessengerBackend"; do
    for arch in arm64 x86_64; do lipo -verify_arch "$arch" "$binary"; done
done
./scripts/macos/package_dmg.sh "$out/Messenger.app" "$out/Messenger-macos.dmg"
args=(--draft --target "$sha" --title "Messenger $version · build $build" --notes "Build $build from $sha")
if [[ "$channel" == beta ]]; then args+=(--prerelease); fi
gh release create "$tag" "$out/Messenger-macos.dmg" "${args[@]}"
echo "Draft created: $tag"
gh workflow run publish-local.yml --ref main -f "tag=$tag" -f "source_sha=$sha"
echo "Signing and publishing dispatched for $tag."
