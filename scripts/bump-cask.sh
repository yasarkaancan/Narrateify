#!/bin/bash
#
# Points the Homebrew cask at a published GitHub release.
#
#   ./scripts/bump-cask.sh 1.2.2     # version, with or without a leading "v"
#
# Run it after the release (and its DMG asset) is live on GitHub. It downloads
# the DMG, writes the new version + sha256 into Casks/narrateify.rb in the tap
# checkout, commits, and pushes.
#
# Tap checkout location: $NARRATEIFY_TAP_DIR, default ../homebrew-tap next to
# this repo (github.com/yasarkaancan/homebrew-tap).
set -euo pipefail

VERSION="${1:?usage: $0 <version>}"
VERSION="${VERSION#v}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAP_DIR="${NARRATEIFY_TAP_DIR:-$ROOT/../homebrew-tap}"
CASK="$TAP_DIR/Casks/narrateify.rb"
URL="https://github.com/yasarkaancan/Narrateify/releases/download/v$VERSION/Narrateify-$VERSION.dmg"

if [ ! -f "$CASK" ]; then
    echo "error: cask not found at $CASK (set NARRATEIFY_TAP_DIR)" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Downloading $URL"
curl -fsSL -o "$TMP/narrateify.dmg" "$URL"
SHA="$(shasum -a 256 "$TMP/narrateify.dmg" | awk '{print $1}')"
echo "    sha256 $SHA"

git -C "$TAP_DIR" pull --ff-only -q
sed -i '' -E \
    -e "s/^  version \".*\"/  version \"$VERSION\"/" \
    -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" \
    "$CASK"

if git -C "$TAP_DIR" diff --quiet; then
    echo "==> Cask already at $VERSION, nothing to do"
    exit 0
fi

git -C "$TAP_DIR" commit -qam "narrateify $VERSION"
git -C "$TAP_DIR" push -q
echo "==> Cask bumped to $VERSION and pushed"
