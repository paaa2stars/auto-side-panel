#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/build/dmg-stage"
APP_NAME="Auto Side Panel.app"
APP_DIR="${BUILD_DIR}/${APP_NAME}"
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
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources" "${DMG_STAGING}"

echo "[1/6] 编译 universal2 (arm64 + x86_64) Auto Side Panel.app..."
swiftc -O -target arm64-apple-macos14.0 -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
  "${SCRIPT_DIR}/main.swift" -o "${BUILD_DIR}/app-arm64"
swiftc -O -target x86_64-apple-macos14.0 -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
  "${SCRIPT_DIR}/main.swift" -o "${BUILD_DIR}/app-x86_64"
lipo -create "${BUILD_DIR}/app-arm64" "${BUILD_DIR}/app-x86_64" \
  -output "${APP_DIR}/Contents/MacOS/AutoSidePanel"

swiftc -O -target arm64-apple-macos14.0 -framework Cocoa \
  "${SCRIPT_DIR}/BridgeMain.swift" -o "${BUILD_DIR}/bridge-arm64"
swiftc -O -target x86_64-apple-macos14.0 -framework Cocoa \
  "${SCRIPT_DIR}/BridgeMain.swift" -o "${BUILD_DIR}/bridge-x86_64"
lipo -create "${BUILD_DIR}/bridge-arm64" "${BUILD_DIR}/bridge-x86_64" \
  -output "${APP_DIR}/Contents/MacOS/native-bridge"

chmod +x "${APP_DIR}/Contents/MacOS/AutoSidePanel" "${APP_DIR}/Contents/MacOS/native-bridge"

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

cat > "${APP_DIR}/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Auto Side Panel</string>
  <key>CFBundleExecutable</key>
  <string>AutoSidePanel</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.autosidepanel.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Auto Side Panel</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.2.0</string>
  <key>CFBundleVersion</key>
  <string>3</string>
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

  echo "[3/6] 使用 Developer ID 证书签名：${SIGN_IDENTITY}"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
    "${APP_DIR}/Contents/MacOS/native-bridge"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
    "${APP_DIR}/Contents/MacOS/AutoSidePanel"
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
    codesign --force --sign "${LOCAL_IDENTITY}" "${APP_DIR}/Contents/MacOS/native-bridge"
    codesign --force --sign "${LOCAL_IDENTITY}" "${APP_DIR}/Contents/MacOS/AutoSidePanel"
    codesign --force --sign "${LOCAL_IDENTITY}" "${APP_DIR}"
  else
    echo "[3/6] 本地测试模式，使用 ad-hoc 签名"
    codesign --force --deep --sign - "${APP_DIR}"
  fi
fi

echo "[4/6] 打包 DMG（生成视觉引导背景与窗口布局）..."
cp -R "${APP_DIR}" "${DMG_STAGING}/"
ln -s /Applications "${DMG_STAGING}/Applications"
mkdir -p "${DMG_STAGING}/.background"

# Render 2x Retina DMG background image (540x340 pt = 1080x680 px)
swift - "${DMG_STAGING}/.background/bg.png" <<'SWIFT_BG_EOF'
import Cocoa
import CoreGraphics

let outPath = CommandLine.arguments[1]
let w = 1080
let h = 680
let scale: CGFloat = 2.0

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: w,
    pixelsHigh: h,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale)

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

let width = CGFloat(w) / scale
let height = CGFloat(h) / scale
let cs = CGColorSpaceCreateDeviceRGB()

// Subtle light gradient background
let bgColors = [
    CGColor(red: 0.985, green: 0.99, blue: 1.0, alpha: 1.0),
    CGColor(red: 0.945, green: 0.96, blue: 0.985, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
}

// Dashed guide card around drop zone
let cardRect = CGRect(x: 42, y: 74, width: width - 84, height: 192)
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
ctx.saveGState()
ctx.addPath(cardPath)
ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.72))
ctx.fillPath()
ctx.addPath(cardPath)
ctx.setStrokeColor(CGColor(red: 0.82, green: 0.86, blue: 0.93, alpha: 0.9))
ctx.setLineWidth(1.2)
ctx.strokePath()
ctx.restoreGState()

// Center drag arrow (left -> right at y = 174 in Cocoa bottom-left coords, matching Finder y ~ 166)
let cy: CGFloat = 174
let arrowColor = CGColor(red: 0.16, green: 0.42, blue: 0.92, alpha: 0.88)
ctx.saveGState()
ctx.setStrokeColor(arrowColor)
ctx.setLineWidth(3.5)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

// Arrow shaft
ctx.move(to: CGPoint(x: 242, y: cy))
ctx.addLine(to: CGPoint(x: 296, y: cy))
ctx.strokePath()

// Arrow head
ctx.move(to: CGPoint(x: 284, y: cy + 11))
ctx.addLine(to: CGPoint(x: 298, y: cy))
ctx.addLine(to: CGPoint(x: 284, y: cy - 11))
ctx.strokePath()
ctx.restoreGState()

// Top title text
let titleStyle = NSMutableParagraphStyle()
titleStyle.alignment = .center
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
    .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.14, blue: 0.21, alpha: 1.0),
    .paragraphStyle: titleStyle
]
let titleStr = NSAttributedString(string: "将 Auto Side Panel 拖到右侧「应用程序」完成安装", attributes: titleAttrs)
titleStr.draw(in: NSRect(x: 24, y: height - 52, width: width - 48, height: 26))

// Bottom hint text
let hintAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: NSColor(calibratedRed: 0.40, green: 0.45, blue: 0.54, alpha: 1.0),
    .paragraphStyle: titleStyle
]
let hintStr = NSAttributedString(string: "安装后请打开「应用程序」中的 Auto Side Panel 完成权限设置", attributes: hintAttrs)
hintStr.draw(in: NSRect(x: 24, y: 26, width: width - 48, height: 22))

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try! pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT_BG_EOF

RW_DMG="${BUILD_DIR}/temp-rw.dmg"
VOL_NAME="Auto Side Panel"
MOUNT_POINT="/Volumes/${VOL_NAME}"

# Detach if previously mounted
if [ -d "${MOUNT_POINT}" ]; then
  hdiutil detach "${MOUNT_POINT}" -force >/dev/null 2>&1 || true
fi

rm -f "${RW_DMG}" "${OUT_DMG}"
hdiutil create \
  -fs HFS+ \
  -volname "${VOL_NAME}" \
  -srcfolder "${DMG_STAGING}" \
  -ov \
  -format UDRW \
  -size 32m \
  "${RW_DMG}" >/dev/null

# Attach without -nobrowse so Finder reliably resolves the background picture alias into .DS_Store
hdiutil attach "${RW_DMG}" -mountpoint "${MOUNT_POINT}" -readwrite -noverify >/dev/null
chflags hidden "${MOUNT_POINT}/.background" >/dev/null 2>&1 || true

# Configure Finder window layout, icon size, positions, and background image
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "${VOL_NAME}"
    open
    delay 1
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {260, 180, 800, 520}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 96
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:bg.png"
    set position of item "${APP_NAME}" of container window to {148, 168}
    set position of item "Applications" of container window to {392, 168}
    try
      set position of item ".background" of container window to {2000, 2000}
    end try
    update without registering applications
    delay 2
    close
    open
    delay 1
    close
  end tell
end tell
APPLESCRIPT

sync
ls -la "${MOUNT_POINT}/.DS_Store" || true
hdiutil detach "${MOUNT_POINT}" >/dev/null

hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "${OUT_DMG}" >/dev/null
rm -f "${RW_DMG}"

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
