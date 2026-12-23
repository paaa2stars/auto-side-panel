#!/usr/bin/env python3
"""
Generate self-contained macOS and Windows helper installers bundled into extension/installers/
from the canonical sources in native-host/macos/main.swift and native-host/windows/AutoSidePanelHost.cs.
"""

from __future__ import annotations

import base64
import os
import textwrap
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAC_SWIFT = ROOT / "native-host" / "macos" / "main.swift"
WIN_CS = ROOT / "native-host" / "windows" / "AutoSidePanelHost.cs"
OUT_DIR = ROOT / "extension" / "installers"

HOST_NAME = "com.autosidepanel.host"
DEFAULT_EXT_ID = "gmmdjjeopefcaehplgjldldlbobpljie"


def wrap_b64(data: bytes) -> str:
    encoded = base64.b64encode(data).decode("ascii")
    return "\n".join(textwrap.wrap(encoded, 76))


def build_macos_installer_zip() -> Path:
    swift_b64 = wrap_b64(MAC_SWIFT.read_bytes())

    command_script = f"""#!/usr/bin/env bash
set -euo pipefail

HOST_NAME="{HOST_NAME}"
AGENT_LABEL="com.autosidepanel.helper"
DEFAULT_EXT_ID="{DEFAULT_EXT_ID}"
EXT_ID="${{1:-$DEFAULT_EXT_ID}}"
INSTALL_DIR="${{HOME}}/Library/Application Support/AutoSidePanel"
HELPER_APP="${{INSTALL_DIR}}/Auto Side Panel Helper.app"
BIN_PATH="${{HELPER_APP}}/Contents/MacOS/auto-side-panel-host"
LAUNCH_AGENTS_DIR="${{HOME}}/Library/LaunchAgents"
PLIST_PATH="${{LAUNCH_AGENTS_DIR}}/${{AGENT_LABEL}}.plist"
UID_NUM="$(id -u)"

echo "=== Auto Side Panel macOS 本地助手安装程序 ==="
echo ""

if ! command -v swiftc >/dev/null 2>&1; then
  echo "未检测到 Swift 编译器（Xcode Command Line Tools）。"
  echo "请先在终端运行：xcode-select --install"
  echo "安装完成后再次运行本程序。"
  read -r -p "按回车键关闭窗口..."
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${{TMP_DIR}}"' EXIT

base64 -D <<'__SWIFT_B64_EOF__' > "${{TMP_DIR}}/main.swift"
{swift_b64}
__SWIFT_B64_EOF__

launchctl bootout "gui/${{UID_NUM}}/${{AGENT_LABEL}}" >/dev/null 2>&1 || true

rm -rf "${{HELPER_APP}}"
mkdir -p "${{HELPER_APP}}/Contents/MacOS" "${{HELPER_APP}}/Contents/Resources"
echo "正在编译独立本地助手..."
swiftc -O -framework Cocoa -framework ApplicationServices \\
  "${{TMP_DIR}}/main.swift" \\
  -o "${{BIN_PATH}}"
chmod +x "${{BIN_PATH}}"

cat > "${{HELPER_APP}}/Contents/Info.plist" <<'PLIST_APP_EOF'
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
PLIST_APP_EOF

codesign --force --deep --sign - "${{HELPER_APP}}" >/dev/null 2>&1 || true

mkdir -p "${{LAUNCH_AGENTS_DIR}}"
cat > "${{PLIST_PATH}}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${{AGENT_LABEL}}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${{BIN_PATH}}</string>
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

launchctl bootstrap "gui/${{UID_NUM}}" "${{PLIST_PATH}}"
launchctl kickstart -k "gui/${{UID_NUM}}/${{AGENT_LABEL}}" >/dev/null 2>&1 || true

write_manifest() {{
  local target_dir="$1"
  mkdir -p "${{target_dir}}"
  cat > "${{target_dir}}/${{HOST_NAME}}.json" <<EOF
{{
  "name": "${{HOST_NAME}}",
  "description": "Auto Side Panel macOS native messaging bridge",
  "path": "${{BIN_PATH}}",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://${{EXT_ID}}/"
  ]
}}
EOF
  echo "已注册：${{target_dir}}/${{HOST_NAME}}.json"
}}

write_manifest "${{HOME}}/Library/Application Support/Google/Chrome/NativeMessagingHosts"

for browser_dir in \\
  "${{HOME}}/Library/Application Support/Google/Chrome Canary" \\
  "${{HOME}}/Library/Application Support/Chromium" \\
  "${{HOME}}/Library/Application Support/Microsoft Edge" \\
  "${{HOME}}/Library/Application Support/BraveSoftware/Brave-Browser"
do
  if [ -d "${{browser_dir}}" ]; then
    write_manifest "${{browser_dir}}/NativeMessagingHosts"
  fi
done

sleep 0.3
"${{BIN_PATH}}" --request-permission >/dev/null 2>&1 || true

echo ""
echo "本地助手安装完成！（独立后台服务，无需给 Chrome 授权）"
echo "请在系统弹出的「辅助功能」列表中开启 Auto Side Panel Helper，然后回到 Chrome 插件点击「重新检测」。"
echo ""

read -r -p "按回车键关闭窗口..."
"""

    zip_path = OUT_DIR / "AutoSidePanel-macOS-Installer.zip"
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        info = zipfile.ZipInfo("Install-AutoSidePanel.command")
        info.create_system = 3  # Unix
        info.external_attr = 0o100755 << 16  # Regular file + executable (rwxr-xr-x)
        zf.writestr(info, command_script.encode("utf-8"))

    return zip_path


def build_windows_installer_cmd() -> Path:
    cs_b64 = base64.b64encode(WIN_CS.read_bytes()).decode("ascii")

    ps1_script = f"""$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$HostName = "{HOST_NAME}"
$ExtensionId = if ($args.Count -gt 0 -and $args[0]) {{ $args[0] }} else {{ "{DEFAULT_EXT_ID}" }}
$InstallDir = Join-Path $env:LOCALAPPDATA "AutoSidePanel"
$ExePath = Join-Path $InstallDir "AutoSidePanelHost.exe"
$ManifestPath = Join-Path $InstallDir "$HostName.json"
$TempCs = Join-Path ([System.IO.Path]::GetTempPath()) ("AutoSidePanelHost_" + [Guid]::NewGuid().ToString("N") + ".cs")

Write-Host "=== Auto Side Panel Windows 本地助手安装程序 ==="
Write-Host ""

try {{
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

    $csBytes = [Convert]::FromBase64String("{cs_b64}")
    [System.IO.File]::WriteAllBytes($TempCs, $csBytes)

    $FrameworkRoots = @(
        "$env:WINDIR\\Microsoft.NET\\Framework64\\v4.0.30319",
        "$env:WINDIR\\Microsoft.NET\\Framework\\v4.0.30319"
    )
    $FrameworkDir = $FrameworkRoots | Where-Object {{ Test-Path (Join-Path $_ "csc.exe") }} | Select-Object -First 1
    if (-not $FrameworkDir) {{
        throw "未找到 .NET Framework 4.x 编译器 (csc.exe)。请确认系统已启用 .NET Framework 4.x。"
    }}

    $CscPath = Join-Path $FrameworkDir "csc.exe"
    $WpfDir = Join-Path $FrameworkDir "WPF"
    $UiaClient = Join-Path $WpfDir "UIAutomationClient.dll"
    $UiaTypes = Join-Path $WpfDir "UIAutomationTypes.dll"
    $WindowsBase = Join-Path $WpfDir "WindowsBase.dll"
    $WebExt = Join-Path $FrameworkDir "System.Web.Extensions.dll"

    foreach ($dll in @($UiaClient, $UiaTypes, $WindowsBase, $WebExt)) {{
        if (-not (Test-Path $dll)) {{
            throw "缺少系统组件：$dll"
        }}
    }}

    Write-Host "正在编译 Windows 本地助手..."
    & $CscPath `
        /nologo `
        /optimize+ `
        /target:exe `
        "/out:$ExePath" `
        "/reference:$UiaClient" `
        "/reference:$UiaTypes" `
        "/reference:$WindowsBase" `
        "/reference:$WebExt" `
        $TempCs

    if ($LASTEXITCODE -ne 0) {{
        throw "编译失败，退出码：$LASTEXITCODE"
    }}

    $Manifest = @{{
        name            = $HostName
        description     = "Auto Side Panel Windows native messaging host"
        path            = $ExePath
        type            = "stdio"
        allowed_origins = @("chrome-extension://$ExtensionId/")
    }} | ConvertTo-Json -Depth 4

    [System.IO.File]::WriteAllText($ManifestPath, $Manifest, (New-Object System.Text.UTF8Encoding($false)))

    $RegistryTargets = @(
        "HKCU:\\Software\\Google\\Chrome\\NativeMessagingHosts\\$HostName",
        "HKCU:\\Software\\Microsoft\\Edge\\NativeMessagingHosts\\$HostName",
        "HKCU:\\Software\\BraveSoftware\\Brave-Browser\\NativeMessagingHosts\\$HostName"
    )

    foreach ($regPath in $RegistryTargets) {{
        New-Item -Path $regPath -Force | Out-Null
        Set-ItemProperty -Path $regPath -Name "(default)" -Value $ManifestPath
        Write-Host "已注册：$regPath"
    }}

    Write-Host ""
    Write-Host "Windows 本地助手安装完成！"
    Write-Host "程序位置：$ExePath"
    Write-Host "请回到 Chrome 点击 Auto Side Panel 插件图标中的「重新检测」。"
}}
finally {{
    if (Test-Path $TempCs) {{
        Remove-Item -LiteralPath $TempCs -Force -ErrorAction SilentlyContinue
    }}
}}
"""

    ps1_b64 = wrap_b64(ps1_script.encode("utf-8"))

    # Pure ASCII .cmd bootstrapper (immune to Windows codepage / GBK encoding issues and line length limits)
    cmd_lines = [
        "@echo off",
        "setlocal",
        'powershell -NoProfile -ExecutionPolicy Bypass -Command "$lines = Get-Content -LiteralPath \'%~f0\' -Encoding Ascii; $i = [Array]::IndexOf($lines, \'::PS1_BEGIN\'); $j = [Array]::IndexOf($lines, \'::PS1_END\'); $b64 = ($lines[($i+1)..($j-1)] -join \'\'); $code = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64)); & ([ScriptBlock]::Create($code)) \'%~1\'"',
        "set ERR=%ERRORLEVEL%",
        "echo.",
        "pause",
        "exit /b %ERR%",
        "::PS1_BEGIN",
        ps1_b64,
        "::PS1_END",
        "",
    ]

    cmd_path = OUT_DIR / "Install-AutoSidePanel-Windows.cmd"
    cmd_path.write_bytes("\r\n".join(cmd_lines).encode("ascii"))
    return cmd_path


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    mac_zip = build_macos_installer_zip()
    win_cmd = build_windows_installer_cmd()
    print(f"Generated {mac_zip} ({mac_zip.stat().st_size} bytes)")
    print(f"Generated {win_cmd} ({win_cmd.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
