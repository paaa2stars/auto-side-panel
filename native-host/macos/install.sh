#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOST_NAME="com.autosidepanel.host"
AGENT_LABEL="com.autosidepanel.helper"
DEFAULT_EXT_ID="gmmdjjeopefcaehplgjldldlbobpljie"
EXT_ID="${1:-$DEFAULT_EXT_ID}"

INSTALL_DIR="${HOME}/Library/Application Support/AutoSidePanel"
HELPER_APP="${INSTALL_DIR}/Auto Side Panel Helper.app"
BIN_PATH="${HELPER_APP}/Contents/MacOS/auto-side-panel-host"
LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
PLIST_PATH="${LAUNCH_AGENTS_DIR}/${AGENT_LABEL}.plist"
UID_NUM="$(id -u)"

"${SCRIPT_DIR}/build.sh"

# Stop existing LaunchAgent if running
launchctl bootout "gui/${UID_NUM}/${AGENT_LABEL}" >/dev/null 2>&1 || true

rm -rf "${HELPER_APP}"
mkdir -p "${HELPER_APP}/Contents/MacOS" "${HELPER_APP}/Contents/Resources"
cp "${SCRIPT_DIR}/build/auto-side-panel-host" "${BIN_PATH}"
chmod +x "${BIN_PATH}"

cat > "${HELPER_APP}/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Auto Side Panel Helper</string>
  <key>CFBundleExecutable</key>
  <string>auto-side-panel-host</string>
  <key>CFBundleIdentifier</key>
  <string>com.autosidepanel.helper</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Auto Side Panel Helper</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.1.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

# Ad-hoc sign bundle so macOS TCC tracks a consistent identity
codesign --force --deep --sign - "${HELPER_APP}" >/dev/null 2>&1 || true

mkdir -p "${LAUNCH_AGENTS_DIR}"
cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${AGENT_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_PATH}</string>
    <string>--daemon</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
EOF

launchctl bootstrap "gui/${UID_NUM}" "${PLIST_PATH}"
launchctl kickstart -k "gui/${UID_NUM}/${AGENT_LABEL}" >/dev/null 2>&1 || true

write_manifest() {
  local target_dir="$1"
  mkdir -p "${target_dir}"
  cat > "${target_dir}/${HOST_NAME}.json" <<EOF
{
  "name": "${HOST_NAME}",
  "description": "Auto Side Panel macOS native messaging bridge",
  "path": "${BIN_PATH}",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://${EXT_ID}/"
  ]
}
EOF
  echo "已写入 Native Messaging 清单：${target_dir}/${HOST_NAME}.json"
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

# Trigger native macOS Accessibility prompt from the independent Helper daemon
sleep 0.3
"${BIN_PATH}" --request-permission >/dev/null 2>&1 || true

echo ""
echo "macOS 本地助手安装完成！（独立后台服务，无需给 Chrome 授权）"
echo "扩展 ID：${EXT_ID}"
echo ""
echo "下一步："
echo "1. 在系统弹出的「辅助功能」列表中开启 Auto Side Panel Helper。"
echo "2. 回到 Chrome 点击 Auto Side Panel 插件图标中的「重新检测」，确认显示「运行正常」。"
