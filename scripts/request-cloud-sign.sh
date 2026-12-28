#!/bin/bash
# Run only on the release operator's Mac. Builds never need a GitHub write token.
set -euo pipefail
version=${1:?Usage: request-cloud-sign.sh VERSION /path/to/unsigned.zip SHA256}
archive=${2:?Missing unsigned.zip}
checksum=${3:?Missing SHA-256 from assembly}
repo=lifedever/PasteMemo-app
revision=$(git rev-parse HEAD)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || exit 2
remote=$(gh api "repos/$repo/commits/develop" --jq .sha)
changes=$(git status --porcelain)
if [[ $(git branch --show-current) != develop || -n "$changes" || "$remote" != "$revision" ]]; then
    echo "Expected clean develop at $repo develop ($remote)" >&2
    exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$archive" "$tmp/unsigned.zip"

python3 scripts/signing-input.py unpack "$tmp/unsigned.zip" "$version" "$revision" "$checksum" "$tmp/check"

# No release-meta.json: the publisher ignores this transfer draft.
tag="unsigned-$version-$(uuidgen)"
echo "Temporary draft: $tag (remove only after signing succeeds)"
gh release create "$tag" --repo "$repo" --draft --target "$revision" \
    --title "$tag" --notes "Unsigned build for $revision. Do not publish." "$tmp/unsigned.zip"
asset=$(gh api "repos/$repo/releases" --paginate \
    --jq ".[] | select(.draft and .tag_name == \"$tag\") | .assets[] | select(.name == \"unsigned.zip\") | .id")
[[ "$asset" =~ ^[0-9]+$ ]] || { echo "No uploaded asset ID" >&2; exit 1; }
gh workflow run build-sign.yml --repo "$repo" --ref develop \
    -f version="$version" -f asset_id="$asset" -f sha256="$checksum"
