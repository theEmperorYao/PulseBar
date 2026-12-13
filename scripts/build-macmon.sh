#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --manifest-path MacmonBridge/Cargo.toml --locked --release --target-dir .build/macmon
