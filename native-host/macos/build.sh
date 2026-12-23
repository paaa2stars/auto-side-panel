#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${SCRIPT_DIR}/build"

mkdir -p "${OUT_DIR}"

echo "正在编译 Auto Side Panel (macOS)..."
swiftc -O -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
  "${SCRIPT_DIR}/main.swift" \
  -o "${OUT_DIR}/AutoSidePanel"

swiftc -O -framework Cocoa \
  "${SCRIPT_DIR}/BridgeMain.swift" \
  -o "${OUT_DIR}/native-bridge"

chmod +x "${OUT_DIR}/AutoSidePanel" "${OUT_DIR}/native-bridge"
echo "编译完成：${OUT_DIR}/AutoSidePanel 与 ${OUT_DIR}/native-bridge"
