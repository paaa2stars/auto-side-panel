$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SourceFile = Join-Path $ScriptDir "AutoSidePanel.cs"
$InstallDir = Join-Path $env:LOCALAPPDATA "AutoSidePanel"
$ExePath = Join-Path $InstallDir "AutoSidePanel.exe"

Write-Host "正在查找 .NET Framework 编译器..." -ForegroundColor Cyan
$CscCandidates = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe",
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
)
$CscPath = $CscCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $CscPath) {
    throw "未找到 .NET Framework 4.x csc.exe。"
}

# Stop running instance if any
Get-Process -Name "AutoSidePanel" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

# Locate WPF / UIAutomation reference assemblies
$RefRoot = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\WPF"
if (-not (Test-Path $RefRoot)) {
    $RefRoot = Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\WPF"
}

Write-Host "正在编译 AutoSidePanel.exe..." -ForegroundColor Cyan
& $CscPath `
    /nologo `
    /optimize+ `
    /target:winexe `
    /out:"$ExePath" `
    /r:System.Windows.Forms.dll `
    /r:System.Drawing.dll `
    /r:System.Web.Extensions.dll `
    /r:"$(Join-Path $RefRoot 'UIAutomationClient.dll')" `
    /r:"$(Join-Path $RefRoot 'UIAutomationTypes.dll')" `
    /r:"$(Join-Path $RefRoot 'WindowsBase.dll')" `
    "$SourceFile"

if ($LASTEXITCODE -ne 0) {
    throw "编译失败（退出码：$LASTEXITCODE）"
}

# Clean up legacy Native Messaging registry entries from earlier extension versions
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

# Create Start Menu shortcut
$StartMenuDir = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
$ShortcutPath = Join-Path $StartMenuDir "Auto Side Panel.lnk"
$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($ShortcutPath)
$Shortcut.TargetPath = $ExePath
$Shortcut.WorkingDirectory = $InstallDir
$Shortcut.Description = "全屏时自动收起 Chrome 侧边栏，退出后自动恢复"
$Shortcut.Save()

Write-Host "安装完成：$ExePath" -ForegroundColor Green
Write-Host "正在启动 Auto Side Panel..." -ForegroundColor Cyan
Start-Process -FilePath $ExePath
