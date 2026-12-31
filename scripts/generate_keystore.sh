#!/usr/bin/env bash
set -euo pipefail

# Generates a permanent Android Release Keystore so every APK built on GitHub Actions
# shares the exact same signing key and can update IN-PLACE without uninstalling or losing data.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY_DIR="${ROOT_DIR}/.keystore"
KEYSTORE_PATH="${KEY_DIR}/upload-keystore.jks"
KEY_ALIAS="${ANDROID_KEY_ALIAS:-meeting_note_upload}"

if ! command -v keytool >/dev/null 2>&1; then
  echo "Error: 'keytool' not found. Install OpenJDK (e.g. sudo apt install openjdk-17-jre-headless)." >&2
  exit 1
fi

mkdir -p "${KEY_DIR}"

if [[ -f "${KEYSTORE_PATH}" ]]; then
  echo "Keystore already exists at ${KEYSTORE_PATH}"
  echo "Delete it manually only if you intentionally want a brand new signing identity."
  exit 1
fi

read -rsp "Nhập mật khẩu cho Keystore (ít nhất 6 ký tự): " STORE_PASS
echo
if [[ ${#STORE_PASS} -lt 6 ]]; then
  echo "Error: Mật khẩu phải có ít nhất 6 ký tự." >&2
  exit 1
fi

read -rsp "Nhập lại mật khẩu để xác nhận: " STORE_PASS_CONFIRM
echo
if [[ "${STORE_PASS}" != "${STORE_PASS_CONFIRM}" ]]; then
  echo "Error: Mật khẩu không khớp." >&2
  exit 1
fi

keytool -genkeypair -v \
  -keystore "${KEYSTORE_PATH}" \
  -storetype PKCS12 \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000 \
  -alias "${KEY_ALIAS}" \
  -storepass "${STORE_PASS}" \
  -keypass "${STORE_PASS}" \
  -dname "CN=Meeting Note AI, OU=Mobile, O=SpeechText, L=Ho Chi Minh, S=HCM, C=VN"

B64_OUT="${KEY_DIR}/keystore_base64.txt"
base64 -w 0 "${KEYSTORE_PATH}" > "${B64_OUT}" 2>/dev/null || base64 "${KEYSTORE_PATH}" | tr -d '\n' > "${B64_OUT}"

echo ""
echo "=================================================================="
echo "ĐÃ TẠO KEYSTORE THÀNH CÔNG!"
echo "File keystore: ${KEYSTORE_PATH}"
echo "Bản base64:    ${B64_OUT}"
echo ""
echo "Hãy sao lưu file .jks vào nơi an toàn (Google Drive / 1Password),"
echo "sau đó vào GitHub Repo -> Settings -> Secrets and variables -> Actions"
echo "và tạo 4 Repository Secrets sau:"
echo ""
echo "  1. ANDROID_KEYSTORE_BASE64   = (copy toàn bộ nội dung file ${B64_OUT})"
echo "  2. ANDROID_KEYSTORE_PASSWORD = (mật khẩu bạn vừa nhập)"
echo "  3. ANDROID_KEY_ALIAS         = ${KEY_ALIAS}"
echo "  4. ANDROID_KEY_PASSWORD      = (mật khẩu bạn vừa nhập)"
echo "=================================================================="
