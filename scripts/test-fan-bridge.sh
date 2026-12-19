#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
xcrun clang -I Sources/FanControlBridge/include -framework IOKit Tests/FanBridge/Readback.c -o "$temp/test"
"$temp/test"
