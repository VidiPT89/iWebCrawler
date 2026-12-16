#!/bin/bash
# Every check that needs no simulator: the spider and the extension (Node.js) and the native logic (Swift).
set -euo pipefail
cd "$(dirname "$0")/.."
cmp iWebCrawler/Resources/Spider.js extension/spider.js || { echo "Run ./scripts/build-extension.sh to copy the spider into the extension."; exit 1; }
node --test tests/spider.test.cjs
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 6 -module-cache-path "$out/cache" \
  iWebCrawler/{Preferences,CrawlerModel,Discovery,References,LinkTools,HistoryStore,MapLayout}.swift \
  tests/NativeChecks.swift -o "$out/native-checks"
"$out/native-checks"
