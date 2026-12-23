$ErrorActionPreference = "SilentlyContinue"

Write-Host "正在停止 Auto Side Panel..." -ForegroundColor Cyan
Get-Process -Name "AutoSidePanel" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

# Remove startup entry
Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "AutoSidePanel" -ErrorAction SilentlyContinue

# Clean up legacy Native Messaging registry entries if present
$LegacyKeys = @(
    "HKCU:\Software\Google\Chrome\NativeMessagingHosts\com.autosidepanel.host",
    "HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\com.autosidepanel.host",
    "HKCU:\Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\com.autosidepanel.host"
)
foreach ($Key in $LegacyKeys) {
    if (Test-Path $Key) {
        Remove-Item -Path $Key -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Remove Start Menu shortcut
$ShortcutPath = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Auto Side Panel.lnk"
if (Test-Path $ShortcutPath) {
    Remove-Item -Path $ShortcutPath -Force -ErrorAction SilentlyContinue
}

# Remove installed binary and config
$InstallDir = Join-Path $env:LOCALAPPDATA "AutoSidePanel"
if (Test-Path $InstallDir) {
    Remove-Item -Path $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "已卸载 Auto Side Panel。" -ForegroundColor Green
