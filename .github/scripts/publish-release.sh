#!/bin/bash
# Publish one staged stable draft release: turn it public on GitHub, push DMGs
# + latest.json to the site repo, and bump the Homebrew cask.
#
# Gitee was dropped from the pipeline (2026-08-14, v1.8.0): the runner→Gitee
# network path hung the whole workflow three times (v1.7.12 twice, v1.8.0),
# while the primary path (GitHub Pages CDN) never failed and Gitee downloads
# saw no real use. The gitee.com/lifedever/pastememo mirror is left frozen at
# v1.7.14 as a historical archive.
#
# Beta releases bypass this whole flow — `release-stage.sh --beta` pushes DMGs
# straight to the site repo locally. Anything that lands in this script is by
# definition stable.
#
# Called by the auto-release workflow. Expects these env vars:
#   GH_TOKEN         — set by the workflow for ops on this repo
#   CROSS_REPO_PAT   — PAT that can push to lifedever/PasteMemo and lifedever/homebrew-tap
#   REPO             — owner/repo of this repo (the draft lives here)
set -euo pipefail

TAG="${1:?Usage: $0 <tag>}"
VERSION="${TAG#v}"
REPO="${REPO:-lifedever/PasteMemo-app}"
SITE_REPO="lifedever/PasteMemo"
TAP_REPO="lifedever/homebrew-tap"
APP_NAME="PasteMemo"

: "${CROSS_REPO_PAT:?CROSS_REPO_PAT secret not set}"

FEEDS="$(cd "$(dirname "$0")/../.." && pwd)/scripts/update_feeds.py"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "📥 Downloading assets for $TAG..."
gh release download "$TAG" --repo "$REPO" --dir "$WORK/assets"

META="$WORK/assets/release-meta.json"
ARM_DMG="$WORK/assets/$APP_NAME-$VERSION-arm64.dmg"
X86_DMG="$WORK/assets/$APP_NAME-$VERSION-x86_64.dmg"

for f in "$META" "$ARM_DMG" "$X86_DMG"; do
    [ -f "$f" ] || { echo "Error: missing asset $f" >&2; exit 1; }
done

ARM_SHA=$(jq -r .checksums.arm64.sha256 "$META")
X86_SHA=$(jq -r .checksums.x86_64.sha256 "$META")

echo "🌐 Updating site repo ($SITE_REPO)..."
SITE_DIR="$WORK/site"
git clone "https://x-access-token:${CROSS_REPO_PAT}@github.com/${SITE_REPO}.git" "$SITE_DIR"
cd "$SITE_DIR"
git config user.name "lifedever-bot"
git config user.email "bot@lifedever.com"

# Only the old team uses hosted publishing. Preserve the bridge and refuse
# attempts to overwrite either it or an already migrated feed.
[[ "$(jq -r .version "$META")" == "$VERSION" ]]
case "$(jq -r '.distribution // "legacy"' "$META")" in
    legacy|bridge) ;;
    *) echo "Use Mac Build for successor releases" >&2; exit 1 ;;
esac
python3 "$FEEDS" "$SITE_DIR" "$WORK/assets" "$META"
git add latest.json downloads/
if [[ -f latest-v2.json ]]; then git add latest-v2.json migration/index.html; fi
if git diff --cached --quiet; then
    echo "   site repo: no changes to commit"
else
    git commit -m "release: v$VERSION"
fi

if ! git rev-parse "v$VERSION" >/dev/null 2>&1; then
    git tag "v$VERSION"
fi

git push origin main
git push origin "v$VERSION"

cd -

echo "🍺 Updating Homebrew cask..."
TAP_DIR="$WORK/tap"
git clone "https://x-access-token:${CROSS_REPO_PAT}@github.com/${TAP_REPO}.git" "$TAP_DIR"
cd "$TAP_DIR"
git config user.name "lifedever-bot"
git config user.email "bot@lifedever.com"

python3 - "$VERSION" "$ARM_SHA" "$X86_SHA" << 'PY'
import re, sys
from pathlib import Path
version, arm_sha, x86_sha = sys.argv[1:]
p = Path("Casks/pastememo.rb")
txt = p.read_text()

# Bump version line (match only `version "..."`, indentation stays intact)
txt, n = re.subn(r'version\s+"[^"]*"', f'version "{version}"', txt, count=1)
assert n == 1, f"failed to update version (matched {n} times)"

# Replace the full sha256 block (both arm and intel together) so the regex
# can't accidentally hit the `arch arm: "arm64", intel: "x86_64"` line.
new_sha_block = f'sha256 arm:   "{arm_sha}",\n         intel: "{x86_sha}"'
txt, n = re.subn(
    r'sha256\s+arm:\s*"[^"]*",\s*\n\s*intel:\s*"[^"]*"',
    new_sha_block,
    txt,
    count=1,
)
assert n == 1, f"failed to update sha256 block (matched {n} times)"

p.write_text(txt)
PY

git add Casks/pastememo.rb
if git diff --cached --quiet; then
    echo "   cask: no changes to commit (already at v$VERSION)"
else
    git commit -m "Update PasteMemo cask to v$VERSION"
    git push origin main
fi
cd -

# Everything downstream succeeded → publish the draft on GitHub and strip
# the internal metadata asset. Done last so any failure above can safely retry.
echo "🚀 Publishing GitHub draft..."
gh release delete-asset "$TAG" "release-meta.json" --repo "$REPO" --yes || true
gh release edit "$TAG" --repo "$REPO" --draft=false

echo "✅ $TAG published everywhere"
