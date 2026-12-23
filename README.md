# Auto Side Panel

当 Chrome 侧边栏处于打开状态时，在任意网页进入**视频原生全屏**会自动收起侧边栏，退出全屏后自动恢复原来的侧边栏；如果你在全屏期间手动开关过侧边栏，则以你的操作为准，退出全屏后不再自动改动。

## 为什么需要本地助手？

Chrome 扩展 API（`chrome.sidePanel`）只能控制扩展自身的侧边栏，无法读取、关闭或重新打开 Chrome 内置（书签、阅读清单、Gemini 等）或其他第三方插件的侧边栏，也无法在没有用户点击的情况下自动重新打开。

因此本项目采用 **Chrome 插件 + 轻量本地助手（Native Messaging）**：
- **Chrome 插件（`extension/`）**：监听任意页面（含嵌入式 iframe）的视频原生全屏进入/退出。
- **macOS 本地助手（`native-host/macos/`）**：原生 Swift 二进制，通过系统辅助功能（Accessibility）识别、关闭、监控和恢复任意侧边栏。
- **Windows 本地助手（`native-host/windows/`）**：原生 C# 程序，通过 Windows UI Automation 实现同等能力，使用系统自带 .NET Framework 4.x 编译，零第三方依赖。

## 安装步骤

### 1. 加载 Chrome 插件

1. 在 Chrome 地址栏打开 `chrome://extensions/`
2. 开启右上角「开发者模式」
3. 点击「加载已解压的扩展程序」，选择本仓库中的 `extension/` 目录
4. 扩展清单内置固定公钥，加载后扩展 ID 恒为 `gmmdjjeopefcaehplgjldldlbobpljie`

### 2. 安装本地助手

#### macOS

```bash
chmod +x native-host/macos/*.sh
./native-host/macos/install.sh
```

安装完成后：
1. 打开 **系统设置 → 隐私与安全性 → 辅助功能**，勾选 **Google Chrome**。
2. 点击 Chrome 工具栏的 **Auto Side Panel** 图标，确认显示「运行正常」。

卸载：

```bash
./native-host/macos/uninstall.sh
```

#### Windows（PowerShell）

```powershell
powershell -ExecutionPolicy Bypass -File .\native-host\windows\install.ps1
```

安装脚本会自动编译 `AutoSidePanelHost.exe` 到 `%LOCALAPPDATA%\AutoSidePanel\`，并注册当前用户的 Native Messaging 注册表项（无需管理员权限，也无需额外权限设置）。

卸载：

```powershell
powershell -ExecutionPolicy Bypass -File .\native-host\windows\uninstall.ps1
```

## 行为说明

| 进入全屏前侧边栏状态 | 全屏期间用户是否手动开关 | 退出全屏后的行为 |
| --- | --- | --- |
| 打开 | 否 | 自动恢复原来打开的侧边栏 |
| 打开 | 是（打开后保持或又关掉） | 不干预，保持你的选择 |
| 关闭 | 否 / 是 | 不干预 |

## 诊断排查

- **macOS**：运行 `~/Library/Application\ Support/AutoSidePanel/auto-side-panel-host --inspect` 可查看当前检测到的侧边栏信息；`--check-permission` 可检查辅助功能权限。
- **Windows**：运行 `"$env:LOCALAPPDATA\AutoSidePanel\AutoSidePanelHost.exe" --inspect` 可查看当前检测到的侧边栏信息。
- 如果通过 Chrome Web Store 或自定义打包修改了扩展 ID，可在执行安装脚本时传入新的扩展 ID：
  - macOS：`./native-host/macos/install.sh <你的扩展ID>`
  - Windows：`.\native-host\windows\install.ps1 -ExtensionId <你的扩展ID>`
