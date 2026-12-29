#!/bin/bash
# Publish the tracked site and Pages Functions using the local Wrangler login.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLOUDFLARE_ACCOUNT_ID=667627f7c0f576c6142f43b607c01d58

[[ $(git branch --show-current) == main ]] || { echo "Run from main." >&2; exit 1; }
git fetch -q origin main
commit=$(git rev-parse HEAD)
[[ "$commit" == "$(git rev-parse origin/main)" ]] || { echo "Push main before deploying." >&2; exit 1; }

# Render both languages in a clean staging directory. Never upload local or ignored files.
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
git archive "$commit" landing functions wrangler.toml | tar -xf - -C "$stage"
gh release view --repo felipebasurto/toma --json tagName,assets > "$stage/release.json"
cd "$stage"
python3 - "${1:-}" <<'PY'
import json, re, sys
from pathlib import Path

release = json.loads(Path("release.json").read_text())
tag = release["tagName"]
if not re.fullmatch(r"v\d+\.\d+\.\d+", tag) or (sys.argv[1] and tag != sys.argv[1]):
    sys.exit(f"Unexpected latest release {tag}")
size = next((a["size"] for a in release["assets"] if a["name"] == "Toma.dmg"), 0)
if size <= 0:
    sys.exit(f"Missing Toma.dmg in {tag}")
mb = f"{size / 1e6:.1f} MB"
for lang in ("en", "es"):
    path = Path("landing", lang, "index.html")
    html = path.read_text()
    for pattern, value in [
        (r'("softwareVersion": ")[^"]+', tag[1:]),
        (r'("fileSize": ")[^"]+', mb),
        (r'(<span data-version>)[^<]+', tag),
        (r'(<span data-size>)[^<]+', mb.replace(".", ",") if lang == "es" else mb),
    ]:
        html, count = re.subn(pattern, lambda match: match[1] + value, html)
        if count != 1:
            sys.exit(f"Expected one match for {pattern} in {path}")
    path.write_text(html)
print(f"Toma {tag} ({mb})")
PY

npx --yes --prefer-offline wrangler@4.177.0 pages deploy landing \
  --project-name toma --branch main --commit-hash "$commit"
