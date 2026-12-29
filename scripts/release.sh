#!/bin/sh
# Publishes the version in VERSION as a GitHub release with a notarized Toma.dmg.
# Run on the Mac that holds the Developer ID certificate and the notarytool profile, from main.
# Uses gh for GitHub and the Mac's Wrangler session for Cloudflare Pages.
set -eu
cd "$(dirname "$0")/.."
VERSION=$(cat VERSION)
TAG="v$VERSION"

[ "$(git branch --show-current)" = main ] || { echo "Run from main."; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Uncommitted changes."; exit 1; }
git fetch -q origin main
COMMIT=$(git rev-parse HEAD)
[ "$COMMIT" = "$(git rev-parse origin/main)" ] || { echo "main differs from origin/main."; exit 1; }
if gh release view "$TAG" >/dev/null 2>&1; then echo "$TAG already exists. Bump VERSION."; exit 1; fi

NOTES=$(awk -v v="$VERSION" '
  $0 ~ "^## \\[" v "\\]" { found = 1; next }
  found && /^## \[/ { exit }
  found { print }' CHANGELOG.md)
[ -n "$NOTES" ] || { echo "CHANGELOG.md has no [$VERSION] section."; exit 1; }

./build.sh dmg
# A DMG that is not notarized would fail Gatekeeper for every visitor: never publish one.
xcrun stapler validate Toma.dmg

gh release create "$TAG" Toma.dmg --target "$COMMIT" --title "Toma $VERSION" --notes "$NOTES"
echo "Publicado: $TAG"
./scripts/deploy-landing.sh "$TAG" || {
  echo "GitHub release $TAG is live. Retry the website with ./scripts/deploy-landing.sh" >&2
  exit 1
}
