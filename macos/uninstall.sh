#!/usr/bin/env bash
set -euo pipefail

pkill -x "AutoSidePanel" >/dev/null 2>&1 || true
launchctl bootout "gui/$(id -u)/com.autosidepanel.helper" >/dev/null 2>&1 || true
rm -f "${HOME}/Library/LaunchAgents/com.autosidepanel.helper.plist"

for dir in \
  "${HOME}/Library/Application Support/Google/Chrome/NativeMessagingHosts" \
  "${HOME}/Library/Application Support/Google/Chrome Canary/NativeMessagingHosts" \
  "${HOME}/Library/Application Support/Chromium/NativeMessagingHosts" \
  "${HOME}/Library/Application Support/Microsoft Edge/NativeMessagingHosts" \
  "${HOME}/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"
do
  rm -f "${dir}/com.autosidepanel.host.json"
done

for app_path in \
  "${HOME}/Applications/Auto Side Panel.app" \
  "/Applications/Auto Side Panel.app"
do
  if [ -d "${app_path}" ]; then
    rm -rf "${app_path}" 2>/dev/null && echo "已移除：${app_path}" || true
  fi
done

rm -rf "${HOME}/Library/Application Support/AutoSidePanel"
echo "Auto Side Panel (macOS) 卸载完成。"
