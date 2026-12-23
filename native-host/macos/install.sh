#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOST_NAME="com.autosidepanel.host"
DEFAULT_EXT_ID="gmmdjjeopefcaehplgjldldlbobpljie"
EXT_ID="${1:-$DEFAULT_EXT_ID}"

INSTALL_DIR="${HOME}/Library/Application Support/AutoSidePanel"
BIN_PATH="${INSTALL_DIR}/auto-side-panel-host"

"${SCRIPT_DIR}/build.sh"

mkdir -p "${INSTALL_DIR}"
cp "${SCRIPT_DIR}/build/auto-side-panel-host" "${BIN_PATH}"
chmod +x "${BIN_PATH}"

write_manifest() {
  local target_dir="$1"
  mkdir -p "${target_dir}"
  cat > "${target_dir}/${HOST_NAME}.json" <<EOF
{
  "name": "${HOST_NAME}",
  "description": "Auto Side Panel macOS native messaging host",
  "path": "${BIN_PATH}",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://${EXT_ID}/"
  ]
}
EOF
  echo "已写入 Native Messaging 清单：${target_dir}/${HOST_NAME}.json"
}

# Register for Google Chrome (and other Chromium browsers if installed)
write_manifest "${HOME}/Library/Application Support/Google/Chrome/NativeMessagingHosts"

if [ -d "${HOME}/Library/Application Support/Google/Chrome Canary" ]; then
  write_manifest "${HOME}/Library/Application Support/Google/Chrome Canary/NativeMessagingHosts"
fi

if [ -d "${HOME}/Library/Application Support/Chromium" ]; then
  write_manifest "${HOME}/Library/Application Support/Chromium/NativeMessagingHosts"
fi

if [ -d "${HOME}/Library/Application Support/Microsoft Edge" ]; then
  write_manifest "${HOME}/Library/Application Support/Microsoft Edge/NativeMessagingHosts"
fi

if [ -d "${HOME}/Library/Application Support/BraveSoftware/Brave-Browser" ]; then
  write_manifest "${HOME}/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"
fi

echo ""
echo "macOS 本地助手安装完成！"
echo "扩展 ID：${EXT_ID}"
echo ""
echo "下一步："
echo "1. 在 Chrome 打开 chrome://extensions，开启「开发者模式」，点击「加载已解压的扩展程序」，选择本仓库的 extension/ 目录。"
echo "2. 打开「系统设置 → 隐私与安全性 → 辅助功能」，勾选 Google Chrome（如果弹窗提示缺少辅助功能权限）。"
echo "3. 点击 Chrome 工具栏中的 Auto Side Panel 图标，确认显示「运行正常」。"
