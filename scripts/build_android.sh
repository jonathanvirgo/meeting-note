#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"${ROOT_DIR}/scripts/fetch_tinyasr.sh"
CRATE_DIR="${ROOT_DIR}/native/tinyasr_ffi"
OUT_DIR="${ROOT_DIR}/packages/tinyasr_flutter/android/src/main/jniLibs"

# Requires:
#   rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
#   cargo install cargo-ndk --locked
#   ANDROID_NDK_HOME set to your Android NDK path

if ! command -v cargo-ndk >/dev/null 2>&1; then
  echo "Error: cargo-ndk not found. Install with: cargo install cargo-ndk --locked" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"

# Enable NEON for 32-bit ARMv7 (required by tinyasr's ARMv7 NEON inline assembly)
export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS="-C target-feature=+neon"

echo "Building libtinyasr_ffi.so for Android (arm64-v8a)..."
cd "${CRATE_DIR}"
cargo ndk \
  --platform 24 \
  -t arm64-v8a \
  -o "${OUT_DIR}" \
  build --release --lib

echo "Android libraries built into ${OUT_DIR}:"
find "${OUT_DIR}" -name "*.so" -exec ls -lh {} +
