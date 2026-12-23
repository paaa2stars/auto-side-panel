# Auto Side Panel

[English](./README.md) | 简体中文

[![CI](https://github.com/paaa2stars/auto-side-panel/actions/workflows/ci.yml/badge.svg)](https://github.com/paaa2stars/auto-side-panel/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/paaa2stars/auto-side-panel)](https://github.com/paaa2stars/auto-side-panel/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

轻量、纯本地的 **macOS** 与 **Windows** 桌面工具（无需安装任何 Chrome 插件）。当浏览器侧边栏处于打开状态时，进入网页全屏（例如全屏观看视频）会自动收起侧边栏，退出全屏后自动恢复原来的侧边栏；如果你在全屏期间手动开关过侧边栏，则以你的操作为准，退出全屏后不再自动改动。

## 特性

- **零插件、纯本地**：直接调用系统原生无障碍 API（macOS `AXUIElement` / Windows UI Automation），零第三方依赖、不联网。
- **支持任意侧边栏**：兼容 Chrome 内置侧边栏（书签、阅读清单、阅读模式、历史记录、Gemini 等）以及第三方扩展侧边栏，支持 **Google Chrome**、**Microsoft Edge**、**Brave**。
- **优先无感切换**：可在本地设置窗口中直接按键录制快捷键（不会被 Chrome 截获触发），响应最快且无菜单闪烁。
- **尊重手动操作**：全屏期间只要你手动打开或关闭过侧边栏，退出全屏时便不会再干预。
- **区分普通窗口全屏**：在 macOS 上自动区分「网页内容全屏」与普通绿色按钮「窗口全屏」，不会误伤日常全屏办公窗口。

## 安装方式

### 方式一：直接下载预编译安装包（推荐）

前往 [GitHub Releases](https://github.com/paaa2stars/auto-side-panel/releases) 下载最新版本（由 GitHub Actions 公开透明构建，并附带 `SHA256SUMS.txt` 校验文件）：

#### macOS（`AutoSidePanel-macOS-universal.dmg`，macOS 14.0+，支持 Apple Silicon 与 Intel）

1. 打开 `.dmg`，将 **Auto Side Panel.app** 拖入右侧 **Applications（应用程序）**。
2. 由于公开 Release 由 GitHub Actions 使用 ad-hoc 签名构建（未使用个人 Apple Developer ID 公证），首次打开可能触发系统 Gatekeeper 拦截，在终端执行一次以下命令即可放行：
   ```bash
   xattr -cr "/Applications/Auto Side Panel.app"
   ```
3. 打开 **Auto Side Panel** 并授予辅助功能权限：
   - 点击窗口中的「前往系统设置」打开 **隐私与安全性 → 辅助功能**。
   - 点击左下角 `+` 添加 **Auto Side Panel.app**（macOS 27.3+ 在弹窗中点击「选取 App」并勾选 **Google Chrome**）。

#### Windows（`AutoSidePanel-Windows.exe`，Windows 10/11）

1. 下载 `AutoSidePanel-Windows.exe` 到任意目录，双击运行（程序常驻右下角系统托盘）。
2. 由于公开 Release 未购买商业代码签名证书，首次运行如遇 Windows SmartScreen 提示，点击「更多信息 → 仍要运行」即可。
3. 可在设置窗口中按需勾选「开机自动启动」。

---

### 方式二：从源码本地编译安装

本地编译的应用不会触发 Gatekeeper 或 SmartScreen 提示。

#### macOS（需要 Xcode Command Line Tools）

```bash
chmod +x macos/*.sh
./macos/install.sh
```

脚本会编译安装到 `~/Applications/Auto Side Panel.app` 并自动启动。

卸载：

```bash
./macos/uninstall.sh
```

> 如需本地打包 `.dmg` 安装器（输出至 `macos/build/AutoSidePanel-macOS.dmg`）：
> - ad-hoc 签名包：`./macos/package-dmg.sh --adhoc`
> - 本机开发证书签名：`./macos/package-dmg.sh --local`
> - Developer ID 证书签名并公证：`./macos/package-dmg.sh`

#### Windows（PowerShell，使用系统自带 `.NET Framework 4.x`，零外部依赖）

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

脚本会编译到 `%LOCALAPPDATA%\AutoSidePanel\AutoSidePanel.exe`、创建开始菜单快捷方式并自动启动。

卸载：

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\uninstall.ps1
```

## 行为与切换优先级

| 进入全屏前侧边栏状态 | 全屏期间用户是否手动开关 | 退出全屏后的行为 |
| --- | --- | --- |
| 打开 | 否 | 自动恢复原来打开的侧边栏 |
| 打开 | 是 | 尊重你的选择，不作改动 |
| 关闭 | 否 / 是 | 不作改动 |

收起与恢复侧边栏按 **从无感到有感** 的优先级依次尝试：

1. **已配置快捷键（无感，最推荐）**：直接向浏览器发送快捷键，速度最快且无界面闪烁。在设置窗口点击「读取当前侧边栏」填入名称，点击快捷键框直接按下组合键保存即可。
2. **已固定到工具栏的按钮（无感）**：直接触发工具栏对应图标，不弹下拉菜单。
3. **浏览器内置菜单**（macOS）：书签、阅读清单、阅读模式、历史记录等通过菜单栏直接切换。
4. **扩展程序菜单（有感兜底）**：短暂展开右上角「扩展程序」菜单，滚动查找并触发对应扩展。如果扩展藏在菜单较深位置或不支持点击菜单直接开关侧边栏，建议配置快捷键或将其固定到工具栏。

## 诊断排查

可通过 `--inspect` 参数查看实时权限、全屏几何判定与当前检测到的侧边栏信息：

- **macOS**：
  ```bash
  open -n -W -o /tmp/asp-inspect.json "/Applications/Auto Side Panel.app" --args --inspect && cat /tmp/asp-inspect.json
  ```
- **Windows**：
  ```powershell
  & "$env:LOCALAPPDATA\AutoSidePanel\AutoSidePanel.exe" --inspect
  ```

## 参与贡献

欢迎提交 Issue 或 Pull Request！本地开发与提交规范请参阅 [CONTRIBUTING.md](./CONTRIBUTING.md)。

## 开源协议

基于 [MIT License](./LICENSE) 开源 © 2026 paaa2stars
