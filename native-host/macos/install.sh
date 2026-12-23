#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOST_NAME="com.autosidepanel.host"
LEGACY_AGENT="com.autosidepanel.helper"
DEFAULT_EXT_ID="gmmdjjeopefcaehplgjldldlbobpljie"
EXT_ID="${1:-$DEFAULT_EXT_ID}"

APPS_DIR="${HOME}/Applications"
APP_BUNDLE="${APPS_DIR}/Auto Side Panel.app"
MAIN_BIN="${APP_BUNDLE}/Contents/MacOS/AutoSidePanel"
BRIDGE_BIN="${APP_BUNDLE}/Contents/MacOS/native-bridge"

# Clean up any legacy LaunchAgent from older versions
launchctl bootout "gui/$(id -u)/${LEGACY_AGENT}" >/dev/null 2>&1 || true
rm -f "${HOME}/Library/LaunchAgents/${LEGACY_AGENT}.plist"

# Quit running instance if present
pkill -x "AutoSidePanel" >/dev/null 2>&1 || true

"${SCRIPT_DIR}/build.sh"

mkdir -p "${APPS_DIR}"
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${SCRIPT_DIR}/build/AutoSidePanel" "${MAIN_BIN}"
cp "${SCRIPT_DIR}/build/native-bridge" "${BRIDGE_BIN}"
chmod +x "${MAIN_BIN}" "${BRIDGE_BIN}"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Auto Side Panel</string>
  <key>CFBundleExecutable</key>
  <string>AutoSidePanel</string>
  <key>CFBundleIdentifier</key>
  <string>com.autosidepanel.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Auto Side Panel</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.2.0</string>
  <key>CFBundleVersion</key>
  <string>3</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true

write_manifest() {
  local target_dir="$1"
  mkdir -p "${target_dir}"
  cat > "${target_dir}/${HOST_NAME}.json" <<EOF
{
  "name": "${HOST_NAME}",
  "description": "Auto Side Panel macOS native messaging bridge",
  "path": "${BRIDGE_BIN}",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://${EXT_ID}/"
  ]
}
EOF
  echo "已注册：${target_dir}/${HOST_NAME}.json"
}

write_manifest "${HOME}/Library/Application Support/Google/Chrome/NativeMessagingHosts"

for browser_dir in \
  "${HOME}/Library/Application Support/Google/Chrome Canary" \
  "${HOME}/Library/Application Support/Chromium" \
  "${HOME}/Library/Application Support/Microsoft Edge" \
  "${HOME}/Library/Application Support/BraveSoftware/Brave-Browser"
do
  if [ -d "${browser_dir}" ]; then
    write_manifest "${browser_dir}/NativeMessagingHosts"
  fi
done

open "${APP_BUNDLE}"

echo ""
echo "已安装到：${APP_BUNDLE}"
echo "请在打开的 Auto Side Panel 窗口中完成辅助功能授权，然后回到 Chrome 插件点击「重新检测」。"
