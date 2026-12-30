#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"${ROOT_DIR}/scripts/fetch_tinyasr.sh"
CRATE_DIR="${ROOT_DIR}/native/tinyasr_ffi"
OUT_DIR="${ROOT_DIR}/packages/tinyasr_flutter/android/src/main/jniLibs"

# Requires:
#   rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
#   cargo install cargo-ndk
#   ANDROID_NDK_HOME set to your Android NDK path

if ! command -v cargo-ndk >/dev/null 2>&1; then
  echo "Error: cargo-ndk not found. Install with: cargo install cargo-ndk" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"

echo "Building libtinyasr_ffi.so for Android ABIs (arm64-v8a, armeabi-v7a, x86_64)..."
cargo ndk \
  -t arm64-v8a \
  -t armeabi-v7a \
  -t x86_64 \
  -o "${OUT_DIR}" \
  build --manifest-path "${CRATE_DIR}/Cargo.toml" --release

echo "Android libraries built into ${OUT_DIR}:"
find "${OUT_DIR}" -name "*.so" -exec ls -lh {} +
