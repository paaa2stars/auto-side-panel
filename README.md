# Auto Side Panel

English | [简体中文](./README.zh-CN.md)

[![CI](https://github.com/paaa2stars/auto-side-panel/actions/workflows/ci.yml/badge.svg)](https://github.com/paaa2stars/auto-side-panel/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/paaa2stars/auto-side-panel)](https://github.com/paaa2stars/auto-side-panel/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

A lightweight, pure-native desktop utility for **macOS** and **Windows** (no Chrome extension required). When your browser's side panel is open, entering web fullscreen (such as a fullscreen video) automatically hides the side panel, and exiting fullscreen automatically restores the exact same side panel — unless you manually toggled the side panel during fullscreen.

## Features

- **Zero browser extensions, 100% local**: Uses native OS accessibility APIs (`AXUIElement` on macOS, UI Automation on Windows) with zero third-party dependencies and zero network traffic.
- **Works with any side panel**: Compatible with Chrome built-in side panels (Bookmarks, Reading List, Reading Mode, History, Gemini, etc.) and third-party extension side panels. Supports **Google Chrome**, **Microsoft Edge**, and **Brave**.
- **Silent shortcut-first toggling**: Record toggle shortcuts directly inside the native settings window (never intercepted by Chrome) for instant, flicker-free hiding and restoring.
- **Respects your manual actions**: If you manually reopen or close the side panel while in fullscreen, Auto Side Panel backs off and leaves your choice untouched on exit.
- **Smart fullscreen detection**: On macOS, distinguishes HTML5 web content fullscreen from standard green-button window fullscreen so normal full-screen workspaces are never disturbed.

## Installation

### Option 1: Download Prebuilt Binary (Recommended)

Download the latest build from [GitHub Releases](https://github.com/paaa2stars/auto-side-panel/releases) (automatically built by GitHub Actions with `SHA256SUMS.txt` verification):

#### macOS (`AutoSidePanel-macOS-universal.dmg`, macOS 14.0+, Apple Silicon & Intel)

1. Open the `.dmg` and drag **Auto Side Panel.app** into **Applications**.
2. Because public releases are ad-hoc signed by GitHub Actions (not notarized with a personal Apple Developer ID), macOS Gatekeeper may warn on first launch. Run once in Terminal to clear the quarantine attribute:
   ```bash
   xattr -cr "/Applications/Auto Side Panel.app"
   ```
3. Launch **Auto Side Panel** and grant Accessibility permission:
   - Click **Go to System Settings** (`前往系统设置`) to open **Privacy & Security → Accessibility**.
   - Click `+` and add **Auto Side Panel.app** (on macOS 27.3+, click **Choose App** and select **Google Chrome**).

#### Windows (`AutoSidePanel-Windows.exe`, Windows 10/11)

1. Download `AutoSidePanel-Windows.exe` to any folder and double-click to run (it lives in the system tray).
2. Because public releases are unsigned, Windows SmartScreen may prompt on first run — click **More info → Run anyway**.
3. Optionally enable **Launch at startup** in the settings window.

---

### Option 2: Build & Install from Source

Building locally avoids any Gatekeeper / SmartScreen prompts.

#### macOS (requires Xcode Command Line Tools)

```bash
chmod +x macos/*.sh
./macos/install.sh
```

Installs to `~/Applications/Auto Side Panel.app` and launches it automatically.

Uninstall:

```bash
./macos/uninstall.sh
```

> Optional local DMG packaging (outputs to `macos/build/AutoSidePanel-macOS.dmg`):
> - Ad-hoc DMG: `./macos/package-dmg.sh --adhoc`
> - Signed with your local dev cert: `./macos/package-dmg.sh --local`
> - Signed with Developer ID + notarized: `./macos/package-dmg.sh`

#### Windows (PowerShell, uses built-in `.NET Framework 4.x`, zero external dependencies)

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

Compiles to `%LOCALAPPDATA%\AutoSidePanel\AutoSidePanel.exe`, adds a Start Menu shortcut, and starts the tray app.

Uninstall:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\uninstall.ps1
```

## Behavior & Restore Priority

| Side panel before fullscreen | User manually toggled during fullscreen? | Behavior on exiting fullscreen |
| --- | --- | --- |
| Open | No | Automatically restores the previous side panel |
| Open | Yes | Respects your action; makes no changes |
| Closed | No / Yes | Makes no changes |

When hiding/restoring a side panel, Auto Side Panel tries methods from **silent** to **visible fallback**:

1. **Configured shortcut (silent, recommended)**: Sends the shortcut directly to the browser — fastest and completely flicker-free. Click **Read current side panel** in Settings, press your shortcut combo directly, and save.
2. **Pinned toolbar button (silent)**: Triggers the extension's pinned toolbar button without opening any popup menu.
3. **Browser menu bar** (macOS): Restores built-in panels (Bookmarks, Reading List, Reading Mode, History) directly via menu actions.
4. **Extensions menu (visible fallback)**: Briefly opens the toolbar Extensions menu, scrolls to the target item, and activates it. If an extension is buried deep in the list or doesn't toggle its side panel via the menu, configure a shortcut or pin it to the toolbar.

## Troubleshooting

Run `--inspect` to print live accessibility status, fullscreen detection geometry, and detected side panel info:

- **macOS**:
  ```bash
  open -n -W -o /tmp/asp-inspect.json "/Applications/Auto Side Panel.app" --args --inspect && cat /tmp/asp-inspect.json
  ```
- **Windows**:
  ```powershell
  & "$env:LOCALAPPDATA\AutoSidePanel\AutoSidePanel.exe" --inspect
  ```

## Contributing

Issues and pull requests are welcome! See [CONTRIBUTING.md](./CONTRIBUTING.md) for local development notes.

## License

[MIT](./LICENSE) © 2026 paaa2stars
