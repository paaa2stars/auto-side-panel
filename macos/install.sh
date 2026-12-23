#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APPS_DIR="${HOME}/Applications"
APP_BUNDLE="${APPS_DIR}/Auto Side Panel.app"
MAIN_BIN="${APP_BUNDLE}/Contents/MacOS/AutoSidePanel"

# Clean up any legacy extension bridge / LaunchAgent remnants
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

pkill -x "AutoSidePanel" >/dev/null 2>&1 || true

"${SCRIPT_DIR}/build.sh"

mkdir -p "${APPS_DIR}"
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${SCRIPT_DIR}/build/AutoSidePanel" "${MAIN_BIN}"
chmod +x "${MAIN_BIN}"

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
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true

open "${APP_BUNDLE}"
echo "已安装并打开：${APP_BUNDLE}"
