#!/usr/bin/env bash
set -euo pipefail

HOST_NAME="com.autosidepanel.host"
LEGACY_AGENT="com.autosidepanel.helper"
SUPPORT_DIR="${HOME}/Library/Application Support/AutoSidePanel"

# Stop running app and legacy LaunchAgent
pkill -x "AutoSidePanel" >/dev/null 2>&1 || true
launchctl bootout "gui/$(id -u)/${LEGACY_AGENT}" >/dev/null 2>&1 || true
rm -f "${HOME}/Library/LaunchAgents/${LEGACY_AGENT}.plist"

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

for app_path in \
  "${HOME}/Applications/Auto Side Panel.app" \
  "/Applications/Auto Side Panel.app"
do
  if [ -d "${app_path}" ]; then
    rm -rf "${app_path}" 2>/dev/null && echo "已移除：${app_path}" || true
  fi
done

if [ -d "${SUPPORT_DIR}" ]; then
  rm -rf "${SUPPORT_DIR}"
  echo "已移除：${SUPPORT_DIR}"
fi

echo "macOS 本地助手卸载完成。"
