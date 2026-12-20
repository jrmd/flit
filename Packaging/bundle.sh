#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${ROOT_DIR}/build/Flit.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

echo "[Flit] Building release binary..."
swift build -c release

echo "[Flit] Assembling ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

BIN_PATH="$(swift build -c release --show-bin-path)"
cp "${BIN_PATH}/Flit" "${MACOS_DIR}/Flit"
chmod +x "${MACOS_DIR}/Flit"

cp "${ROOT_DIR}/Packaging/Info.plist" "${CONTENTS_DIR}/Info.plist"

if [ -f "${ROOT_DIR}/Packaging/AppIcon.icns" ]; then
    cp "${ROOT_DIR}/Packaging/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Copy SwiftPM resource bundle if generated
if [ -d "${BIN_PATH}/Flit_Flit.bundle" ]; then
    cp -R "${BIN_PATH}/Flit_Flit.bundle" "${RESOURCES_DIR}/"
fi

# Copy direct PNG resources for fast Bundle.main lookup
if [ -d "${ROOT_DIR}/Sources/Flit/Resources" ]; then
    cp "${ROOT_DIR}/Sources/Flit/Resources/"*.png "${RESOURCES_DIR}/" 2>/dev/null || true
fi

CODESIGN_ID="${FLIT_CODESIGN_IDENTITY:--}"
echo "[Flit] Ad-hoc signing ${APP_DIR} (identity: ${CODESIGN_ID})..."
codesign --force --deep --sign "${CODESIGN_ID}" "${APP_DIR}"
touch "${APP_DIR}"

echo "[Flit] Done: ${APP_DIR}"
