#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${SCRIPT_DIR}/build"

mkdir -p "${OUT_DIR}"

echo "正在编译 Auto Side Panel (macOS)..."
swiftc -O -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
  "${SCRIPT_DIR}/main.swift" \
  -o "${OUT_DIR}/AutoSidePanel"

chmod +x "${OUT_DIR}/AutoSidePanel"
echo "编译完成：${OUT_DIR}/AutoSidePanel"
