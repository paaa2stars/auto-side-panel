$ErrorActionPreference = "Stop"

$HostName = "com.autosidepanel.host"
$InstallDir = Join-Path $env:LOCALAPPDATA "AutoSidePanel"

$RegistryTargets = @(
    "HKCU:\Software\Google\Chrome\NativeMessagingHosts\$HostName",
    "HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\$HostName",
    "HKCU:\Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\$HostName"
)

foreach ($regPath in $RegistryTargets) {
    if (Test-Path $regPath) {
        Remove-Item -Path $regPath -Recurse -Force
        Write-Host "已移除注册表项：$regPath"
    }
}

if (Test-Path $InstallDir) {
    Remove-Item -Path $InstallDir -Recurse -Force
    Write-Host "已移除目录：$InstallDir"
}

Write-Host "Windows 本地助手卸载完成。"
