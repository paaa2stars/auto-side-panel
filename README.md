# Auto Side Panel

纯本地桌面工具（无需安装任何 Chrome 插件）：当浏览器侧边栏处于打开状态时，进入网页全屏（如视频全屏）会自动收起侧边栏，退出全屏后自动恢复原来的侧边栏；如果你在全屏期间手动开关过侧边栏，则尊重你的操作，退出全屏后不再自动改动。

## 特性

- **零插件、纯本地**：直接通过系统原生无障碍 API 监听和控制浏览器，无需 Chrome 扩展与 Native Messaging 桥接。
- **支持任意侧边栏**：兼容 Chrome 内置侧边栏（书签、阅读清单、Gemini 等）以及第三方扩展侧边栏；支持 Google Chrome、Microsoft Edge、Brave。
- **优先无感切换**：支持为常用侧边栏直接录制切换快捷键（本地窗口直接按下组合键，不会被 Chrome 截获），响应最快且无菜单闪烁。
- **区分普通窗口全屏**：在 macOS 上自动区分「网页内容全屏」与普通绿色按钮「窗口全屏」，不会误伤日常全屏办公窗口。

## 安装与使用

### macOS（菜单栏应用）

```bash
chmod +x macos/*.sh
./macos/install.sh
```

脚本会编译并安装 `~/Applications/Auto Side Panel.app` 并自动启动。

1. 首次启动后，点击窗口中的「前往系统设置」打开「隐私与安全性 → 辅助功能」。
2. 点击左下角 `+` 添加 `Auto Side Panel.app`（macOS 27.3+ 在弹窗中点击「选取 App」并勾选 **Google Chrome**）。
3. 可在窗口内为常用侧边栏配置快捷键（点「读取当前侧边栏」可直接填入名称，再点击快捷键输入框按下组合键保存）。

如需在本地打包拖拽安装器 `.dmg`（输出至 `macos/build/AutoSidePanel-macOS.dmg`）：
- 本地自用（使用本机开发证书）：`./macos/package-dmg.sh --local`
- 分发签名（使用 Developer ID Application 证书并公证）：`./macos/package-dmg.sh`

卸载：

```bash
./macos/uninstall.sh
```

### Windows（系统托盘应用）

在 PowerShell 中运行（使用系统自带 `.NET Framework 4.x` 编译，零第三方依赖）：

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

安装完成后会自动启动并常驻右下角系统托盘，双击托盘图标可打开设置窗口。

卸载：

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\uninstall.ps1
```

## 行为与切换优先级

| 进入全屏前侧边栏状态 | 全屏期间用户是否手动开关 | 退出全屏后的行为 |
| --- | --- | --- |
| 打开 | 否 | 自动恢复原来打开的侧边栏 |
| 打开 | 是（打开后保持或又关掉） | 不干预，保持你的选择 |
| 关闭 | 否 / 是 | 不干预 |

切换策略按 **从无感到有感** 的优先级依次尝试：
1. **已配置快捷键（无感，最推荐）**：直接向浏览器发送快捷键，速度最快且无界面闪烁。
2. **已固定到工具栏的按钮（无感）**：直接触发工具栏对应图标，不弹下拉菜单。
3. **浏览器内置菜单**（macOS）：书签、阅读清单、阅读模式、历史记录等通过菜单栏直接切换。
4. **扩展程序菜单（有感兜底）**：短暂展开右上角「扩展程序」菜单，滚动查找并触发对应扩展。如果目标扩展藏在列表较深位置或不支持点击菜单直接开关侧边栏，建议在设置中配置快捷键或将其固定到工具栏。

## 诊断排查

- **macOS**：运行 `~/Applications/Auto\ Side\ Panel.app/Contents/MacOS/AutoSidePanel --inspect` 查看权限状态与当前检测到的浏览器窗口、全屏及侧边栏信息。
- **Windows**：运行 `"$env:LOCALAPPDATA\AutoSidePanel\AutoSidePanel.exe" --inspect` 查看当前检测到的浏览器窗口、全屏及侧边栏信息。
