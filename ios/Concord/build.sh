#!/bin/bash
set -euo pipefail

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
export CFLAGS="${CFLAGS:-} -DNDEBUG"
export CXXFLAGS="${CXXFLAGS:-} -DNDEBUG"
export CARGO_TARGET_DIR="$SRCROOT/../concord/target"

cd "$SRCROOT/../concord"
cargo build --locked --release --target aarch64-apple-ios -p concord-ios
