#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
mkdir -p .build/updater
cd .build/updater
if [[ ! -f full.tar.xz ]]; then
  curl --fail --location --retry 2 --proto '=https' --proto-redir '=https' \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o download.tmp
  echo "$digest  download.tmp" | shasum -a 256 -c -
  mv download.tmp full.tar.xz
fi
echo "$digest  full.tar.xz" | shasum -a 256 -c -
tar -xf full.tar.xz Sparkle.framework bin LICENSE
