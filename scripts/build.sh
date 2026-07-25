#!/usr/bin/env bash
set -euo pipefail
# bundles src/ + prod deps into dist/function.zip (what terraform + CI deploy)
cd "$(dirname "$0")/../src"
npm install --omit=dev --no-audit --no-fund
mkdir -p ../dist
rm -f ../dist/function.zip
zip -qr ../dist/function.zip index.mjs package.json node_modules
ls -lh ../dist/function.zip

# cron function: no local deps (aws-sdk + fetch are runtime-provided) -> just the file
rm -f ../dist/blocklist-refresh.zip
zip -qj ../dist/blocklist-refresh.zip blocklist-refresh.mjs
ls -lh ../dist/blocklist-refresh.zip
