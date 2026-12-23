#!/usr/bin/env bash
set -euo pipefail

HOST_NAME="com.autosidepanel.host"
INSTALL_DIR="${HOME}/Library/Application Support/AutoSidePanel"

MANIFEST_DIRS=(
  "${HOME}/Library/Application Support/Google/Chrome/NativeMessagingHosts"
  "${HOME}/Library/Application Support/Google/Chrome Canary/NativeMessagingHosts"
  "${HOME}/Library/Application Support/Chromium/NativeMessagingHosts"
  "${HOME}/Library/Application Support/Microsoft Edge/NativeMessagingHosts"
  "${HOME}/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"
)

for dir in "${MANIFEST_DIRS[@]}"; do
  if [ -f "${dir}/${HOST_NAME}.json" ]; then
    rm -f "${dir}/${HOST_NAME}.json"
    echo "已移除：${dir}/${HOST_NAME}.json"
  fi
done

if [ -d "${INSTALL_DIR}" ]; then
  rm -rf "${INSTALL_DIR}"
  echo "已移除：${INSTALL_DIR}"
fi

echo "macOS 本地助手卸载完成。"
