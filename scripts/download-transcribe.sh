#!/bin/bash
# ==============================================================================
# scripts/download-transcribe.sh
#
# 目的: 下載專案編譯所必需的 TranscribeCpp.xcframework（執行 Cohere Transcribe 模型）
# 使用方式: ./scripts/download-transcribe.sh
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="0.6.0"
SHA256="f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
FRAMEWORK_NAME="TranscribeCpp.xcframework"

if [ -d "${FRAMEWORK_NAME}" ]; then
    echo "✅ ${FRAMEWORK_NAME} 已經存在，跳過下載。"
    exit 0
fi

ZIP_FILE="$(mktemp -d)/${FRAMEWORK_NAME}.zip"
trap 'rm -rf "$(dirname "${ZIP_FILE}")"' EXIT

echo "📥 下載 ${FRAMEWORK_NAME} (版本 v${VERSION})..."
curl -L --fail -o "${ZIP_FILE}" \
    "https://github.com/handy-computer/transcribe.cpp/releases/download/v${VERSION}/${FRAMEWORK_NAME}.zip"
echo "${SHA256}  ${ZIP_FILE}" | shasum -a 256 -c -
unzip -q "${ZIP_FILE}" -d .
echo "🎉 ${FRAMEWORK_NAME} 下載與配置成功！"
