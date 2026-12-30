#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"${ROOT_DIR}/scripts/fetch_tinyasr.sh"
CRATE_DIR="${ROOT_DIR}/native/tinyasr_ffi"
OUT_DIR="${ROOT_DIR}/packages/tinyasr_flutter/linux/lib"

echo "Building libtinyasr_ffi.so and tinyasr_test for Linux..."
cargo build --manifest-path "${CRATE_DIR}/Cargo.toml" --release

mkdir -p "${OUT_DIR}"
cp "${CRATE_DIR}/target/release/libtinyasr_ffi.so" "${OUT_DIR}/libtinyasr_ffi.so"

echo "Built:"
ls -lh "${OUT_DIR}/libtinyasr_ffi.so" "${CRATE_DIR}/target/release/tinyasr_test"
