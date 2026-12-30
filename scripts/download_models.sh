#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODELS_DIR="${ROOT_DIR}/models"
BASE_URL="https://raw.githubusercontent.com/dkaraush/tinyasr/main/models"

mkdir -p "${MODELS_DIR}"

download_and_gunzip() {
  local gz_name="$1"
  local out_name="${gz_name%.gz}"
  local out_path="${MODELS_DIR}/${out_name}"
  if [[ -f "${out_path}" ]]; then
    echo "[skip] ${out_name} already exists ($(du -h "${out_path}" | cut -f1))"
    return
  fi
  echo "[download] ${gz_name} ..."
  curl -fL --progress-bar "${BASE_URL}/${gz_name}" -o "${out_path}.gz"
  echo "[extract] ${out_name} ..."
  gunzip -f "${out_path}.gz"
  echo "[done] ${out_path} ($(du -h "${out_path}" | cut -f1))"
}

# Vietnamese ASR (~35.1 MiB gz), Silero VAD (~1.9 MiB gz), Paragraph splitter (~715 KiB gz), Language ID (~3.9 MiB gz)
download_and_gunzip "vi.tzf.gz"
download_and_gunzip "silero_vad.onnx.gz"
download_and_gunzip "tinypar.tpar.gz"
download_and_gunzip "tinylid.bin.gz"

# Pass extra language packs as args, e.g. `./scripts/download_models.sh en ja ko zh`
for lang in "$@"; do
  case "$lang" in
    en|es|it|pt) download_and_gunzip "en-es-it-pt.tzf.gz" ;;
    zh)          download_and_gunzip "zh.tzf.gz" ;;
    ja)          download_and_gunzip "ja.tzf.gz" ;;
    ko)          download_and_gunzip "ko.tzf.gz" ;;
    fr|de)       download_and_gunzip "fr-de.tzf.gz" ;;
    *)           echo "[warn] Unknown language shorthand: $lang" ;;
  esac
done

echo "All models ready in ${MODELS_DIR}"
