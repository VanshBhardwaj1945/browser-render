#!/usr/bin/env bash
set -euo pipefail
# grabs the prebuilt @sparticuz/chromium lambda layer zip (x86_64).
# pass a release tag (e.g. v138.0.2) to pin; defaults to latest and echoes what it resolved.
cd "$(dirname "$0")/.."
mkdir -p dist
TAG="${1:-latest}"
if [ "$TAG" = "latest" ]; then
  URL=$(curl -fsSL https://api.github.com/repos/Sparticuz/chromium/releases/latest |
    python3 -c "import json,sys; r=json.load(sys.stdin); print(next(a['browser_download_url'] for a in r['assets'] if a['name'].endswith('-layer.x64.zip')))")
else
  URL="https://github.com/Sparticuz/chromium/releases/download/${TAG}/chromium-${TAG}-layer.x64.zip"
fi
echo "layer: $URL"
curl -fsSL -o dist/chromium-layer.zip "$URL"
ls -lh dist/chromium-layer.zip
