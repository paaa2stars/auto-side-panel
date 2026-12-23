# Auto Side Panel

当 Chrome 侧边栏处于打开状态时，在任意网页进入**视频原生全屏**会自动收起侧边栏，退出全屏后自动恢复原来的侧边栏；如果你在全屏期间手动开关过侧边栏，则以你的操作为准，退出全屏后不再自动改动。

## 为什么需要本地助手？

Chrome 扩展 API（`chrome.sidePanel`）只能控制扩展自身的侧边栏，无法读取、关闭或重新打开 Chrome 内置（书签、阅读清单、Gemini 等）或其他第三方插件的侧边栏，也无法在没有用户点击的情况下自动重新打开。

因此本项目采用 **Chrome 插件 + 轻量本地助手（Native Messaging）**：
- **Chrome 插件（`extension/`）**：监听任意页面（含嵌入式 iframe）的视频原生全屏进入/退出。
- **macOS 本地助手（`native-host/macos/`）**：标准菜单栏应用 `Auto Side Panel.app`（支持安装到 `~/Applications` 或 `/Applications`）+ 轻量 Native Messaging 本地 Unix Socket 桥接。
- **Windows 本地助手（`native-host/windows/`）**：原生 C# 程序，通过 Windows UI Automation 实现同等能力，使用系统自带 .NET Framework 4.x 编译，零第三方依赖。

## 安装步骤

### 1. 加载 Chrome 插件

1. 在 Chrome 地址栏打开 `chrome://extensions/`
2. 开启右上角「开发者模式」
3. 点击「加载已解压的扩展程序」，选择本仓库中的 `extension/` 目录
4. 扩展清单内置固定公钥，加载后扩展 ID 恒为 `gmmdjjeopefcaehplgjldldlbobpljie`

### 2. 安装本地助手

#### 方式 A：直接从插件弹窗下载（推荐）

点击 Chrome 工具栏上的 **Auto Side Panel** 图标，未连接时弹窗会自动识别你的操作系统并显示下载按钮：
- **macOS**：点击「下载 macOS 本地助手」，解压 `AutoSidePanel-macOS-Installer.zip` 后打开 `Install-AutoSidePanel.command`，安装到 `~/Applications/Auto Side Panel.app`。在打开的窗口中点击「开启辅助功能权限」，按提示在「辅助功能」中添加 `Auto Side Panel`（macOS 27.3+ 点「选取 App」选中 Google Chrome），再回到插件点击「重新检测」。
- **Windows**：点击「下载 Windows 本地助手」，双击运行 `Install-AutoSidePanel-Windows.cmd`；安装完成后回到插件点击「重新检测」。

#### 方式 B：命令行安装（开发者）

##### macOS

```bash
chmod +x native-host/macos/*.sh
./native-host/macos/install.sh
```

卸载：

```bash
./native-host/macos/uninstall.sh
```

##### Windows（PowerShell）

```powershell
powershell -ExecutionPolicy Bypass -File .\native-host\windows\install.ps1
```

卸载：

```powershell
powershell -ExecutionPolicy Bypass -File .\native-host\windows\uninstall.ps1
```

> 维护与本地打包：
> - 修改本地助手源码后，运行 `python3 scripts/build-installers.py` 可同步开源版双平台安装包。
> - 如需在 macOS 本地自建图形安装器 `.dmg`（输出到 `native-host/macos/build/AutoSidePanel-macOS.dmg`）：运行 `./native-host/macos/package-dmg.sh --local`（使用本机开发证书）或 `./native-host/macos/package-dmg.sh`（使用 `Developer ID Application` 证书并公证）。

## 行为与恢复优先级

| 进入全屏前侧边栏状态 | 全屏期间用户是否手动开关 | 退出全屏后的行为 |
| --- | --- | --- |
| 打开 | 否 | 自动恢复原来打开的侧边栏 |
| 打开 | 是（打开后保持或又关掉） | 不干预，保持你的选择 |
| 关闭 | 否 / 是 | 不干预 |

恢复策略按 **从无感到有感** 的优先级依次尝试：
1. **自定义快捷键（最推荐，无感）**：在插件弹窗点击「设置」为常用侧边栏录制切换快捷键（支持一键读取当前打开的侧边栏名称），直接向浏览器发送快捷键，响应最快、无菜单闪烁。
2. **已固定到 Chrome 工具栏的按钮（无感）**：直接触发工具栏对应图标，不弹下拉菜单。
3. **Chrome 内置侧边栏菜单**：书签、阅读清单、阅读模式、历史记录等通过浏览器菜单恢复。
4. **未固定的扩展程序菜单（有感兜底）**：短暂展开右上角「扩展程序」菜单，自动滚动到目标项并点击。若列表过长或扩展本身不支持点击菜单直接开关侧边栏，可能无法恢复，建议配置快捷键或固定到工具栏。

## 诊断排查

- **macOS**：运行 `~/Applications/Auto\ Side\ Panel.app/Contents/MacOS/native-bridge --inspect` 可查看当前检测到的侧边栏信息；`--check-permission` 可检查辅助功能权限；`--request-permission` 可触发系统授权。
- **Windows**：运行 `"$env:LOCALAPPDATA\AutoSidePanel\AutoSidePanelHost.exe" --inspect` 可查看当前检测到的侧边栏信息。
- 如果通过 Chrome Web Store 或自定义打包修改了扩展 ID，可在执行安装脚本时传入新的扩展 ID：
  - macOS：`./native-host/macos/install.sh <你的扩展ID>`
  - Windows：`.\native-host\windows\install.ps1 -ExtensionId <你的扩展ID>`
