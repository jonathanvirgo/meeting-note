#!/usr/bin/env bash
set -euo pipefail

# Sparse-clones ONLY the Rust source code and C headers of dkaraush/tinyasr (~355 KiB)
# instead of the full 2 GB repository containing 75 language model binaries.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_DIR="${ROOT_DIR}/native/tinyasr"

if [[ -f "${TARGET_DIR}/Cargo.toml" && -d "${TARGET_DIR}/src" ]]; then
  echo "[skip] native/tinyasr source already present"
  exit 0
fi

rm -rf "${TARGET_DIR}"
mkdir -p "$(dirname "${TARGET_DIR}")"

git clone --filter=blob:none --no-checkout --depth=1 \
  https://github.com/dkaraush/tinyasr.git "${TARGET_DIR}"
cd "${TARGET_DIR}"
git sparse-checkout init --cone
git sparse-checkout set src include
git checkout main

echo "[done] tinyasr source ready in ${TARGET_DIR}"
