# Contributing to Auto Side Panel

Thank you for your interest in contributing! This project is intentionally lightweight and zero-dependency on both macOS and Windows.

## Repository Layout

- `macos/` — Native Swift (`AppKit` + `AXUIElement`) menu bar app and build/install/DMG packaging scripts.
- `windows/` — Native C# 5.0 (`WinForms` + `UIAutomationClient`) system tray app and PowerShell install/uninstall scripts.
- `.github/workflows/` — Cross-platform CI (`ci.yml`) and tag-triggered release automation (`release.yml`).

## Development Guidelines

### macOS
- Keep `macos/main.swift` compatible with `swiftc` targeting macOS 14.0+ (`arm64` and `x86_64`) without external Swift packages.
- Verify locally before submitting:
  ```bash
  bash -n macos/*.sh
  ./macos/build.sh
  ```

### Windows
- Keep `windows/AutoSidePanel.cs` strictly **C# 5.0 compatible** so it compiles cleanly with the built-in Windows `.NET Framework 4.x` `csc.exe` (avoid `?.`, `$"..."`, `nameof()`, `out var`, expression-bodied members, and auto-property initializers).
- Verify locally on Windows with:
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
  ```

## Pull Requests

1. Fork the repository and create a feature/fix branch.
2. Keep changes focused and ensure GitHub Actions CI passes on both macOS and Windows.
3. Never commit build artifacts (`.dmg`, `.exe`), certificates, or personal credentials.

## Reporting Bugs

Please use the [Bug Report](.github/ISSUE_TEMPLATE/bug_report.yml) template and include your OS version, browser version, and `--inspect` output.
