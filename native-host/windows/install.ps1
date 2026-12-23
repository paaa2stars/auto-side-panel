param(
    [string]$ExtensionId = "gmmdjjeopefcaehplgjldldlbobpljie"
)

$ErrorActionPreference = "Stop"

$HostName = "com.autosidepanel.host"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SourceFile = Join-Path $ScriptDir "AutoSidePanelHost.cs"
$InstallDir = Join-Path $env:LOCALAPPDATA "AutoSidePanel"
$ExePath = Join-Path $InstallDir "AutoSidePanelHost.exe"
$ManifestPath = Join-Path $InstallDir "$HostName.json"

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

# Locate .NET Framework 4.x csc.exe and WPF/UIA assemblies (built into Windows 10/11)
$FrameworkRoots = @(
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319",
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319"
)

$FrameworkDir = $FrameworkRoots | Where-Object { Test-Path (Join-Path $_ "csc.exe") } | Select-Object -First 1
if (-not $FrameworkDir) {
    throw "未找到 .NET Framework 4.x 编译器 (csc.exe)。请确认系统已启用 .NET Framework 4.x。"
}

$CscPath = Join-Path $FrameworkDir "csc.exe"
$WpfDir = Join-Path $FrameworkDir "WPF"
$UiaClient = Join-Path $WpfDir "UIAutomationClient.dll"
$UiaTypes = Join-Path $WpfDir "UIAutomationTypes.dll"
$WindowsBase = Join-Path $WpfDir "WindowsBase.dll"
$WebExt = Join-Path $FrameworkDir "System.Web.Extensions.dll"

foreach ($dll in @($UiaClient, $UiaTypes, $WindowsBase, $WebExt)) {
    if (-not (Test-Path $dll)) {
        throw "缺少系统组件：$dll"
    }
}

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
    $SourceFile

if ($LASTEXITCODE -ne 0) {
    throw "编译失败，退出码：$LASTEXITCODE"
}

$Manifest = @{
    name            = $HostName
    description     = "Auto Side Panel Windows native messaging host"
    path            = $ExePath
    type            = "stdio"
    allowed_origins = @("chrome-extension://$ExtensionId/")
} | ConvertTo-Json -Depth 4

# Write UTF-8 without BOM for Chrome Native Messaging compatibility
[System.IO.File]::WriteAllText($ManifestPath, $Manifest, (New-Object System.Text.UTF8Encoding($false)))

$RegistryTargets = @(
    "HKCU:\Software\Google\Chrome\NativeMessagingHosts\$HostName",
    "HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\$HostName",
    "HKCU:\Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\$HostName"
)

foreach ($regPath in $RegistryTargets) {
    New-Item -Path $regPath -Force | Out-Null
    Set-ItemProperty -Path $regPath -Name "(default)" -Value $ManifestPath
    Write-Host "已注册：$regPath"
}

Write-Host ""
Write-Host "Windows 本地助手安装完成！"
Write-Host "程序位置：$ExePath"
Write-Host "扩展 ID：$ExtensionId"
Write-Host ""
Write-Host "下一步："
Write-Host "1. 在 Chrome 打开 chrome://extensions，开启「开发者模式」，点击「加载已解压的扩展程序」，选择本仓库的 extension 目录。"
Write-Host "2. 点击 Chrome 工具栏中的 Auto Side Panel 图标，确认显示「运行正常」。"
