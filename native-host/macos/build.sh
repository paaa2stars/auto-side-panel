#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${SCRIPT_DIR}/build"
BIN_PATH="${OUT_DIR}/auto-side-panel-host"

mkdir -p "${OUT_DIR}"

echo "正在编译 macOS 本地助手..."
swiftc -O -framework Cocoa -framework ApplicationServices \
  "${SCRIPT_DIR}/main.swift" \
  -o "${BIN_PATH}"

chmod +x "${BIN_PATH}"
echo "编译完成：${BIN_PATH}"
