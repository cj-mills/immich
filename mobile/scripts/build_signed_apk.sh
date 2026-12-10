#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

for name in ANDROID_STORE_BASE64 ANDROID_STORE_PASSWORD ANDROID_KEY_PASSWORD ALIAS; do
  if [ -z "${!name:-}" ]; then
    echo "$name is not set: the build would not be signed with the release key" >&2
    exit 1
  fi
done

remote="${BUILD_SOURCE_REMOTE:-origin}"

if [ -n "$(git status --porcelain)" ]; then
  echo "The working tree has uncommitted changes: commit and tag them first" >&2
  exit 1
fi

commit="$(git rev-parse HEAD)"
if ! tag="$(git describe --tags --exact-match HEAD 2>/dev/null)"; then
  echo "HEAD is not tagged: tag the commit and push the tag first" >&2
  exit 1
fi

pushed="$(git ls-remote --tags "$remote" "refs/tags/$tag" "refs/tags/$tag^{}" | tail -n 1 | cut -f 1)"
if [ "$pushed" != "$commit" ]; then
  echo "Tag $tag on $remote does not point at $commit: push the tag first" >&2
  exit 1
fi

repo="$(git remote get-url "$remote")"
repo="${repo%.git}"
repo="${repo/#git@github.com:/https://github.com/}"

keystore="$(mktemp "${XDG_RUNTIME_DIR:?}/keystore.XXXXXX")"
trap 'rm -f "$keystore"' EXIT
printf '%s' "$ANDROID_STORE_BASE64" | base64 --decode > "$keystore"
export ANDROID_STORE_FILE="$keystore"

flutter build apk --release --target-platform android-arm64 \
  --dart-define="BUILD_SOURCE_REPO=$repo" \
  --dart-define="BUILD_SOURCE_TAG=$tag" \
  --dart-define="BUILD_SOURCE_COMMIT=$commit"

output="build/app/outputs/flutter-apk/photo-organizer-$tag.apk"
cp build/app/outputs/flutter-apk/app-release.apk "$output"
echo "Built $PWD/$output from $repo/commit/$commit"
