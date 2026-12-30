#!/usr/bin/env bash
set -euo pipefail

# Run this script on macOS with Xcode installed.
# Requires:
#   rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"${ROOT_DIR}/scripts/fetch_tinyasr.sh"
CRATE_DIR="${ROOT_DIR}/native/tinyasr_ffi"
HEADER_DIR="${CRATE_DIR}/include"
OUT_DIR="${ROOT_DIR}/packages/tinyasr_flutter/ios/Frameworks"
XCFRAMEWORK="${OUT_DIR}/TinyAsrFfi.xcframework"

echo "Building tinyasr_ffi for iOS device (aarch64-apple-ios)..."
cargo build --manifest-path "${CRATE_DIR}/Cargo.toml" --release --target aarch64-apple-ios

echo "Building tinyasr_ffi for iOS simulator (aarch64-apple-ios-sim)..."
cargo build --manifest-path "${CRATE_DIR}/Cargo.toml" --release --target aarch64-apple-ios-sim

rm -rf "${XCFRAMEWORK}"
mkdir -p "${OUT_DIR}"

xcodebuild -create-xcframework \
  -library "${CRATE_DIR}/target/aarch64-apple-ios/release/libtinyasr_ffi.a" \
  -headers "${HEADER_DIR}" \
  -library "${CRATE_DIR}/target/aarch64-apple-ios-sim/release/libtinyasr_ffi.a" \
  -headers "${HEADER_DIR}" \
  -output "${XCFRAMEWORK}"

echo "Built XCFramework at ${XCFRAMEWORK}"
