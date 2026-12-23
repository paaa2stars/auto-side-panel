#!/usr/bin/env bash
set -euo pipefail

HOST_NAME="com.autosidepanel.host"
AGENT_LABEL="com.autosidepanel.helper"
INSTALL_DIR="${HOME}/Library/Application Support/AutoSidePanel"
PLIST_PATH="${HOME}/Library/LaunchAgents/${AGENT_LABEL}.plist"
UID_NUM="$(id -u)"

launchctl bootout "gui/${UID_NUM}/${AGENT_LABEL}" >/dev/null 2>&1 || true

if [ -f "${PLIST_PATH}" ]; then
  rm -f "${PLIST_PATH}"
  echo "已移除后台服务配置：${PLIST_PATH}"
fi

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
