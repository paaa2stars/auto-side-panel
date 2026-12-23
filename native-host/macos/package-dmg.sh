#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/build/dmg-stage"
APP_NAME="Auto Side Panel Installer.app"
APP_DIR="${BUILD_DIR}/${APP_NAME}"
HELPER_APP_NAME="Auto Side Panel Helper.app"
HELPER_APP_DIR="${APP_DIR}/Contents/Resources/${HELPER_APP_NAME}"
DMG_STAGING="${BUILD_DIR}/dmg-root"
OUT_DMG="${SCRIPT_DIR}/build/AutoSidePanel-macOS.dmg"

LOCAL_MODE=0
for arg in "$@"; do
  case "$arg" in
    --local|--unsigned) LOCAL_MODE=1 ;;
    *)
      echo "未知参数：$arg" >&2
      echo "用法：$0 [--local]" >&2
      exit 1
      ;;
  esac
done

rm -rf "${BUILD_DIR}"
mkdir -p \
  "${APP_DIR}/Contents/MacOS" \
  "${APP_DIR}/Contents/Resources" \
  "${HELPER_APP_DIR}/Contents/MacOS" \
  "${HELPER_APP_DIR}/Contents/Resources" \
  "${DMG_STAGING}"

echo "[1/6] 编译 universal2 (arm64 + x86_64) 本地助手与安装器..."
swiftc -O -target arm64-apple-macos14.0 -framework Cocoa -framework ApplicationServices \
  "${SCRIPT_DIR}/main.swift" -o "${BUILD_DIR}/host-arm64"
swiftc -O -target x86_64-apple-macos14.0 -framework Cocoa -framework ApplicationServices \
  "${SCRIPT_DIR}/main.swift" -o "${BUILD_DIR}/host-x86_64"
lipo -create "${BUILD_DIR}/host-arm64" "${BUILD_DIR}/host-x86_64" \
  -output "${HELPER_APP_DIR}/Contents/MacOS/auto-side-panel-host"

swiftc -O -target arm64-apple-macos14.0 -framework Cocoa \
  "${SCRIPT_DIR}/InstallerApp.swift" -o "${BUILD_DIR}/installer-arm64"
swiftc -O -target x86_64-apple-macos14.0 -framework Cocoa \
  "${SCRIPT_DIR}/InstallerApp.swift" -o "${BUILD_DIR}/installer-x86_64"
lipo -create "${BUILD_DIR}/installer-arm64" "${BUILD_DIR}/installer-x86_64" \
  -output "${APP_DIR}/Contents/MacOS/AutoSidePanelInstaller"

chmod +x \
  "${HELPER_APP_DIR}/Contents/MacOS/auto-side-panel-host" \
  "${APP_DIR}/Contents/MacOS/AutoSidePanelInstaller"

echo "[2/6] 生成 AppIcon.icns 与 Info.plist..."
ICONSET_DIR="${BUILD_DIR}/AppIcon.iconset"
mkdir -p "${ICONSET_DIR}"
swift - "${ICONSET_DIR}" <<'SWIFT_EOF'
import Cocoa
import CoreGraphics

let outDir = CommandLine.arguments[1]

func drawIcon(size: Int, path: String) {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("CGContext failed") }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = max(1.0, s * 0.08)
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        CGColor(red: 0.14, green: 0.38, blue: 0.92, alpha: 1.0),
        CGColor(red: 0.22, green: 0.20, blue: 0.72, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }
    ctx.restoreGState()

    let pad = s * 0.24
    let winRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let winRadius = max(2.0, s * 0.075)
    let strokeW = max(1.4, s * 0.052)

    let panelW = winRect.width * 0.32
    let panelRect = CGRect(x: winRect.maxX - panelW, y: winRect.minY, width: panelW, height: winRect.height)
    ctx.saveGState()
    let winPath = CGPath(roundedRect: winRect, cornerWidth: winRadius, cornerHeight: winRadius, transform: nil)
    ctx.addPath(winPath)
    ctx.clip()
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
    ctx.fill(panelRect)

    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    ctx.setLineWidth(max(1.0, strokeW * 0.8))
    ctx.move(to: CGPoint(x: panelRect.minX, y: winRect.minY))
    ctx.addLine(to: CGPoint(x: panelRect.minX, y: winRect.maxY))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.addPath(winPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.setLineWidth(strokeW)
    ctx.strokePath()

    let videoAreaW = winRect.width - panelW
    let cx = winRect.minX + videoAreaW * 0.52
    let cy = winRect.midY
    let triH = winRect.height * 0.36
    let triW = triH * 0.86
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: cx - triW * 0.45, y: cy - triH * 0.5))
    tri.addLine(to: CGPoint(x: cx - triW * 0.45, y: cy + triH * 0.5))
    tri.addLine(to: CGPoint(x: cx + triW * 0.55, y: cy))
    tri.closeSubpath()
    ctx.addPath(tri)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.fillPath()

    guard let cgImage = ctx.makeImage() else { fatalError("makeImage failed") }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png failed") }
    try! png.write(to: URL(fileURLWithPath: path))
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]
for (sz, name) in specs {
    drawIcon(size: sz, path: "\(outDir)/\(name)")
}
SWIFT_EOF
iconutil -c icns "${ICONSET_DIR}" -o "${APP_DIR}/Contents/Resources/AppIcon.icns"
cp "${APP_DIR}/Contents/Resources/AppIcon.icns" "${HELPER_APP_DIR}/Contents/Resources/AppIcon.icns"

cat > "${HELPER_APP_DIR}/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Auto Side Panel Helper</string>
  <key>CFBundleExecutable</key>
  <string>auto-side-panel-host</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.autosidepanel.helper</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Auto Side Panel Helper</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.1.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

cat > "${APP_DIR}/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Auto Side Panel 本地助手</string>
  <key>CFBundleExecutable</key>
  <string>AutoSidePanelInstaller</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.autosidepanel.installer</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Auto Side Panel Installer</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.1.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

if [ "${LOCAL_MODE}" -eq 0 ]; then
  SIGN_IDENTITY="${SIGN_IDENTITY:-}"
  if [ -z "${SIGN_IDENTITY}" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | grep "Developer ID Application:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  fi
  if [ -z "${SIGN_IDENTITY}" ]; then
    echo "错误：未在钥匙串中找到 Developer ID Application 证书。" >&2
    exit 1
  fi

  echo "[3/6] 使用 Developer ID 证书签名（由内而外）：${SIGN_IDENTITY}"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
    "${HELPER_APP_DIR}/Contents/MacOS/auto-side-panel-host"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
    "${HELPER_APP_DIR}"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
    "${APP_DIR}/Contents/MacOS/AutoSidePanelInstaller"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
    "${APP_DIR}"
  codesign --verify --deep --strict --verbose=2 "${APP_DIR}"
else
  LOCAL_IDENTITY="${SIGN_IDENTITY:-}"
  if [ -z "${LOCAL_IDENTITY}" ]; then
    LOCAL_IDENTITY="$(security find-identity -v -p codesigning | grep "Apple Development:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  fi
  if [ -n "${LOCAL_IDENTITY}" ]; then
    echo "[3/6] 本地测试模式，使用开发证书签名：${LOCAL_IDENTITY}"
    codesign --force --sign "${LOCAL_IDENTITY}" "${HELPER_APP_DIR}/Contents/MacOS/auto-side-panel-host"
    codesign --force --sign "${LOCAL_IDENTITY}" "${HELPER_APP_DIR}"
    codesign --force --sign "${LOCAL_IDENTITY}" "${APP_DIR}/Contents/MacOS/AutoSidePanelInstaller"
    codesign --force --sign "${LOCAL_IDENTITY}" "${APP_DIR}"
  else
    echo "[3/6] 本地测试模式，使用 ad-hoc 签名"
    codesign --force --deep --sign - "${HELPER_APP_DIR}"
    codesign --force --deep --sign - "${APP_DIR}"
  fi
fi

echo "[4/6] 打包 DMG..."
cp -R "${APP_DIR}" "${DMG_STAGING}/"
rm -f "${OUT_DMG}"
hdiutil create \
  -volname "Auto Side Panel" \
  -srcfolder "${DMG_STAGING}" \
  -ov \
  -format UDZO \
  "${OUT_DMG}" >/dev/null

if [ "${LOCAL_MODE}" -eq 0 ]; then
  echo "[5/6] 签名并公证 DMG..."
  codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${OUT_DMG}"

  NOTARY_PROFILE="${NOTARY_PROFILE:-auto-side-panel-notary}"
  xcrun notarytool submit "${OUT_DMG}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${OUT_DMG}"
  xcrun stapler validate "${OUT_DMG}"
  spctl -a -t open --context context:primary-signature -v "${OUT_DMG}"
else
  echo "[5/6] 跳过公证（--local 本地测试模式）"
fi

echo "[6/6] 打包完成：${OUT_DMG}"
