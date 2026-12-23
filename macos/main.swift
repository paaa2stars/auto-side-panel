import ApplicationServices
import Carbon.HIToolbox
import Cocoa
import Foundation
import ServiceManagement

// MARK: - Logging

func logEvent(_ message: String) {
    let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AutoSidePanel.log")
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: logURL.path),
           let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}

// MARK: - Persistent Settings & Models

struct ShortcutSpec: Codable, Equatable {
    let keyCode: UInt16
    let command: Bool
    let control: Bool
    let option: Bool
    let shift: Bool
    let display: String
}

struct ShortcutRule: Codable, Equatable, Identifiable {
    let id: String
    let match: String
    let shortcut: ShortcutSpec
}

struct SavedPanel: Codable {
    let isOpen: Bool
    let title: String?
    let toolbarButtonName: String?
    let toolbarButtonDescription: String?
    let isPinned: Bool?
    let builtinKind: String?
}

final class SettingsStore {
    static let shared = SettingsStore()
    static let didChangeNotification = Notification.Name("AutoSidePanelSettingsDidChange")

    private let defaults = UserDefaults.standard
    private let enabledKey = "autoHideEnabled"
    private let rulesKey = "panelShortcutRules"

    var isEnabled: Bool {
        get {
            if defaults.object(forKey: enabledKey) == nil {
                return true
            }
            return defaults.bool(forKey: enabledKey)
        }
        set {
            defaults.set(newValue, forKey: enabledKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    var rules: [ShortcutRule] {
        get {
            guard let data = defaults.data(forKey: rulesKey),
                  let decoded = try? JSONDecoder().decode([ShortcutRule].self, from: data)
            else {
                return []
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: rulesKey)
                NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            }
        }
    }

    func upsertRule(match: String, shortcut: ShortcutSpec) {
        let trimmed = match.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let norm = trimmed.lowercased()
        var current = rules.filter { $0.match.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != norm }
        current.insert(ShortcutRule(id: UUID().uuidString, match: trimmed, shortcut: shortcut), at: 0)
        rules = current
    }

    func removeRule(id: String) {
        rules = rules.filter { $0.id != id }
    }

    func findMatchingShortcut(for panel: SavedPanel) -> ShortcutSpec? {
        let currentRules = rules
        guard !currentRules.isEmpty else { return nil }
        let fields = [panel.title, panel.toolbarButtonName, panel.toolbarButtonDescription]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !fields.isEmpty else { return nil }

        for rule in currentRules {
            let norm = rule.match.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if norm.isEmpty { continue }
            if fields.contains(where: { $0 == norm || $0.contains(norm) || norm.contains($0) }) {
                return rule.shortcut
            }
        }
        return nil
    }
}

// MARK: - KeyCode Display Formatter

func keyCodeDisplayName(_ keyCode: UInt16) -> String {
    let map: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G",
        0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q",
        0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T", 0x12: "1",
        0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=",
        0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]",
        0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P", 0x24: "↩",
        0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";", 0x2A: "\\",
        0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x30: "⇥",
        0x31: "Space", 0x32: "`", 0x33: "⌫", 0x35: "Esc",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
    ]
    return map[keyCode] ?? "Key(\(keyCode))"
}

func formatShortcutDisplay(keyCode: UInt16, command: Bool, control: Bool, option: Bool, shift: Bool) -> String {
    var s = ""
    if control { s += "⌃" }
    if option { s += "⌥" }
    if shift { s += "⇧" }
    if command { s += "⌘" }
    s += keyCodeDisplayName(keyCode)
    return s
}

func simplifyPanelTitle(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for sep in [": ", "：", " - ", " — "] {
        if let range = trimmed.range(of: sep) {
            let prefix = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.count >= 2 && prefix.count <= 32 {
                return prefix
            }
        }
    }
    return trimmed
}

// MARK: - AXUIElement Helpers

struct AXWindowKey: Hashable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    static func == (lhs: AXWindowKey, rhs: AXWindowKey) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

struct AXNodeInfo {
    let element: AXUIElement
    let role: String
    let subrole: String
    let title: String
    let description: String
    let valueString: String

    var combinedText: String {
        [title, description, valueString].filter { !$0.isEmpty }.joined(separator: " | ")
    }

    var primaryLabel: String {
        if !title.isEmpty { return title }
        if !description.isEmpty { return description }
        return valueString
    }
}

func axCopyAttribute(_ element: AXUIElement, _ attr: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
    return err == .success ? value : nil
}

func axString(_ element: AXUIElement, _ attr: String) -> String {
    guard let val = axCopyAttribute(element, attr) else { return "" }
    if let s = val as? String {
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let n = val as? NSNumber {
        return n.stringValue
    }
    return ""
}

func axBool(_ element: AXUIElement, _ attr: String) -> Bool {
    guard let val = axCopyAttribute(element, attr) as? NSNumber else { return false }
    return val.boolValue
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    (axCopyAttribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let posRef = axCopyAttribute(element, kAXPositionAttribute),
          let sizeRef = axCopyAttribute(element, kAXSizeAttribute),
          CFGetTypeID(posRef) == AXValueGetTypeID(),
          CFGetTypeID(sizeRef) == AXValueGetTypeID()
    else {
        return nil
    }
    var pos = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
          AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
    else {
        return nil
    }
    return CGRect(origin: pos, size: size)
}

func axPress(_ element: AXUIElement) -> Bool {
    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
}

func isButtonPressedOrSelected(_ element: AXUIElement) -> Bool {
    if let val = axCopyAttribute(element, kAXValueAttribute) as? NSNumber, val.intValue == 1 {
        return true
    }
    if let sel = axCopyAttribute(element, kAXSelectedAttribute) as? NSNumber, sel.boolValue {
        return true
    }
    return false
}

// MARK: - Chromium Browser & Side Panel Controller

let kBrowserBundleIdentifiers: Set<String> = [
    "com.google.Chrome",
    "com.google.Chrome.canary",
    "com.google.Chrome.beta",
    "com.google.Chrome.dev",
    "org.chromium.Chromium",
    "com.microsoft.edgemac",
    "com.brave.Browser"
]

struct DetectedPanel {
    let container: AXUIElement?
    let closeButton: AXUIElement?
    let saved: SavedPanel
}

final class ChromeController {
    private let resizeHandleKeywords = [
        "side panel resize handle",
        "侧边栏大小调整手柄",
        "側邊欄大小調整控點"
    ]

    private let closePanelExactKeywords = [
        "close side panel",
        "hide side panel",
        "关闭侧边栏",
        "隐藏侧边栏",
        "關閉側邊欄",
        "隱藏側邊欄"
    ]

    private let genericCloseLabels = ["close", "关闭", "關閉"]

    private let pinLabels = [
        "pin", "pin to toolbar", "固定", "固定到工具栏", "固定到工具列"
    ]

    private let unpinLabels = [
        "unpin", "unpin from toolbar", "取消固定", "从工具栏取消固定", "取消固定到工具栏"
    ]

    private let genericOpenSidePanelLabels = [
        "show side panel", "open side panel", "显示侧边栏", "打开侧边栏", "顯示側邊欄", "開啟側邊欄"
    ]

    private let extensionsButtonLabels = [
        "extensions", "extensions menu", "扩展程序", "扩展程序菜单", "擴充功能"
    ]

    private let devToolsKeywords = [
        "devtools", "developer tools", "开发者工具", "開發人員工具"
    ]

    func checkAccessibility() -> Bool {
        AXIsProcessTrusted()
    }

    func requestAccessibilityPromptAndOpenSettings() -> Bool {
        var granted = false
        let invoke = {
            let options: [CFString: Any] = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue(): kCFBooleanTrue!
            ]
            granted = AXIsProcessTrustedWithOptions(options as CFDictionary)
            if !granted {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        if Thread.isMainThread {
            invoke()
        } else {
            DispatchQueue.main.sync { invoke() }
        }
        return granted
    }

    func runningBrowserApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            !app.isTerminated && app.bundleIdentifier.map { kBrowserBundleIdentifiers.contains($0) } == true
        }
    }

    func findPrimaryBrowserWindow() -> (app: AXUIElement, window: AXUIElement)? {
        let browsers = runningBrowserApplications()
        let ordered = browsers.sorted { a, b in
            if a.isActive != b.isActive { return a.isActive }
            if a.bundleIdentifier == "com.google.Chrome" { return true }
            if b.bundleIdentifier == "com.google.Chrome" { return false }
            return false
        }
        for b in ordered {
            let appEl = AXUIElementCreateApplication(b.processIdentifier)
            if let focused = axCopyAttribute(appEl, kAXFocusedWindowAttribute) {
                return (appEl, focused as! AXUIElement)
            }
            if let windows = axCopyAttribute(appEl, kAXWindowsAttribute) as? [AXUIElement], let first = windows.first {
                return (appEl, first)
            }
        }
        return nil
    }

    struct FullscreenDetails {
        let isWindowFullscreen: Bool
        let isContentFullscreen: Bool
        let hasVisibleToolbar: Bool
        let screenFrame: CGRect?
        let winFrame: CGRect?
        let toolbarFrame: CGRect?
        let webAreaFrame: CGRect?
        let visitedNodes: Int
    }

    private func axDisplayFrame(for rect: CGRect) -> CGRect? {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return nil
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displays, &displayCount) == .success else {
            return nil
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var bestFrame: CGRect?
        var bestArea: CGFloat = -1
        for id in displays.prefix(Int(displayCount)) {
            let bounds = CGDisplayBounds(id)
            if bounds.contains(center) {
                return bounds
            }
            let inter = bounds.intersection(rect)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area > bestArea {
                bestArea = area
                bestFrame = bounds
            }
        }
        return bestFrame
    }

    // Distinguish web content fullscreen (e.g. fullscreen video) from normal macOS green-button window fullscreen.
    func checkWindowFullscreenDetails(in window: AXUIElement) -> FullscreenDetails {
        let isFull = axBool(window, "AXFullScreen")
        if !isFull {
            return FullscreenDetails(
                isWindowFullscreen: false,
                isContentFullscreen: false,
                hasVisibleToolbar: false,
                screenFrame: nil,
                winFrame: axFrame(window),
                toolbarFrame: nil,
                webAreaFrame: nil,
                visitedNodes: 0
            )
        }

        guard let winFrame = axFrame(window), winFrame.width > 200, winFrame.height > 200 else {
            return FullscreenDetails(
                isWindowFullscreen: true,
                isContentFullscreen: false,
                hasVisibleToolbar: false,
                screenFrame: nil,
                winFrame: axFrame(window),
                toolbarFrame: nil,
                webAreaFrame: nil,
                visitedNodes: 0
            )
        }

        let screenFrame = axDisplayFrame(for: winFrame) ?? winFrame

        // Shallow scan for AXToolbar and primary AXWebArea (skip tab strips & web DOM interiors)
        var hasVisibleToolbar = false
        var toolbarFrame: CGRect?
        var bestWebAreaFrame: CGRect?
        var bestWebAreaWidth: CGFloat = 0

        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !stack.isEmpty && visited < 400 {
            let (el, depth) = stack.removeLast()
            visited += 1
            let role = axString(el, kAXRoleAttribute)

            if role == "AXTabGroup" || role == "AXRadioButton" {
                continue
            }

            if role == "AXToolbar" {
                if let f = axFrame(el), f.height >= 20, f.width >= 200 {
                    toolbarFrame = f
                    // In macOS green-button fullscreen, Chrome's NSToolbarFullScreenWindow sits ABOVE winFrame.minY
                    // inside screenFrame (e.g. screen.minY .. screen.minY+46). Compare against screenFrame!
                    let visibleHeight = min(f.maxY, screenFrame.maxY) - max(f.minY, screenFrame.minY)
                    if visibleHeight >= 15 && f.minY <= screenFrame.minY + 140 {
                        hasVisibleToolbar = true
                    }
                }
                continue
            }

            if role == "AXWebArea" {
                if let f = axFrame(el), f.width > bestWebAreaWidth {
                    bestWebAreaWidth = f.width
                    bestWebAreaFrame = f
                }
                continue
            }

            if depth >= 14 { continue }
            for child in axChildren(el).reversed() {
                stack.append((child, depth + 1))
            }
        }

        var isContentFull = false
        if hasVisibleToolbar {
            // Normal macOS window fullscreen with Chrome toolbar visible on screen
            isContentFull = false
        } else if let webFrame = bestWebAreaFrame {
            // In web content fullscreen (HTML5 Fullscreen API), Chrome hides its toolbar and main AXWebArea
            // expands to the top of the display and covers the full screen height (allowing up to 48px for MacBook notch).
            let touchesScreenTop = (webFrame.minY - screenFrame.minY) <= 48
            let coversScreenHeight = webFrame.height >= (screenFrame.height - 48)
            isContentFull = touchesScreenTop && coversScreenHeight
        } else {
            isContentFull = true
        }

        return FullscreenDetails(
            isWindowFullscreen: true,
            isContentFullscreen: isContentFull,
            hasVisibleToolbar: hasVisibleToolbar,
            screenFrame: screenFrame,
            winFrame: winFrame,
            toolbarFrame: toolbarFrame,
            webAreaFrame: bestWebAreaFrame,
            visitedNodes: visited
        )
    }

    func checkWindowFullscreenState(in window: AXUIElement) -> (isWindowFullscreen: Bool, isContentFullscreen: Bool) {
        let d = checkWindowFullscreenDetails(in: window)
        return (d.isWindowFullscreen, d.isContentFullscreen)
    }

    private func collectChromeNodes(in root: AXUIElement, maxDepth: Int = 14, maxNodes: Int = 600) -> [(AXNodeInfo, AXUIElement?)] {
        var result: [(AXNodeInfo, AXUIElement?)] = []
        var stack: [(AXUIElement, AXUIElement?, Int)] = [(root, nil, 0)]

        while !stack.isEmpty && result.count < maxNodes {
            let (el, parent, depth) = stack.removeLast()
            let role = axString(el, kAXRoleAttribute)

            if role == "AXWebArea" || role == "AXTabGroup" || role == "AXRadioButton" {
                continue
            }

            let needsDetail = role == "AXButton"
                || role == "AXSlider"
                || role == "AXCheckBox"
                || role == "AXPopUpButton"
                || role == "AXMenuButton"
                || role == "AXMenuItem"
                || role == "AXToolbar"
                || role == "AXStaticText"
                || role == "AXHeading"
                || role == "AXComboBox"
                || role == "AXGroup"
                || role == "AXSplitGroup"

            if needsDetail {
                let title = axString(el, kAXTitleAttribute)
                let desc = axString(el, kAXDescriptionAttribute)
                let subrole = (role == "AXCheckBox" || role == "AXButton") ? axString(el, kAXSubroleAttribute) : ""
                let valStr = (role == "AXStaticText" || role == "AXHeading") ? axString(el, kAXValueAttribute) : ""
                result.append((
                    AXNodeInfo(
                        element: el,
                        role: role,
                        subrole: subrole,
                        title: title,
                        description: desc,
                        valueString: valStr
                    ),
                    parent
                ))
            }

            if depth >= maxDepth { continue }
            for child in axChildren(el).reversed() {
                stack.append((child, el, depth + 1))
            }
        }
        return result
    }

    func isSidePanelOpenFast(in window: AXUIElement) -> Bool {
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !stack.isEmpty && visited < 400 {
            let (el, depth) = stack.removeLast()
            visited += 1
            let role = axString(el, kAXRoleAttribute)
            if role == "AXWebArea" || role == "AXTabGroup" || role == "AXRadioButton" {
                continue
            }
            if role == "AXSlider" {
                let text = (axString(el, kAXTitleAttribute) + " " + axString(el, kAXDescriptionAttribute)).lowercased()
                if resizeHandleKeywords.contains(where: { text.contains($0) }) {
                    return true
                }
            } else if role == "AXButton" {
                let text = (axString(el, kAXTitleAttribute) + " " + axString(el, kAXDescriptionAttribute)).lowercased()
                if closePanelExactKeywords.contains(where: { text.contains($0) }) {
                    return true
                }
            }
            if depth >= 12 { continue }
            for child in axChildren(el).reversed() {
                stack.append((child, depth + 1))
            }
        }
        return false
    }

    private func normalizeText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func firstLineNormalized(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return normalizeText(first)
    }

    private func isDevToolsText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return devToolsKeywords.contains { lower.contains($0) }
    }

    private func isGenericSidePanelLabel(_ lower: String) -> Bool {
        lower == "side panel"
            || lower == "侧边栏"
            || lower == "側邊欄"
            || genericCloseLabels.contains(lower)
            || closePanelExactKeywords.contains(lower)
            || pinLabels.contains(lower)
            || unpinLabels.contains(lower)
    }

    private func isNavigationButton(_ btn: AXNodeInfo) -> Bool {
        let lower = firstLineNormalized(btn.primaryLabel)
        let navLabels = [
            "back", "forward", "reload", "home", "close", "minimize", "zoom",
            "chrome", "extensions", "profile", "more", "customize and control google chrome",
            "返回", "前进", "重新加载", "主页", "关闭", "最小化", "缩放",
            "扩展程序", "扩展程序菜单", "自定义及控制 google chrome"
        ]
        return navLabels.contains(lower)
    }

    private func isTransientCloseButton(_ btn: AXNodeInfo) -> Bool {
        let lower = firstLineNormalized(btn.primaryLabel)
        return closePanelExactKeywords.contains { lower.contains($0) } || genericCloseLabels.contains(lower)
    }

    private func classifyBuiltinKind(title: String) -> String? {
        let lower = normalizeText(title)
        if lower.isEmpty { return nil }
        if lower.contains("bookmark") || lower.contains("书签") || lower.contains("書籤") { return "bookmarks" }
        if lower.contains("reading list") || lower.contains("阅读清单") || lower.contains("閱讀清單") { return "reading_list" }
        if lower.contains("reading mode") || lower.contains("阅读模式") || lower.contains("閱讀模式") { return "reading_mode" }
        if lower.contains("history") || lower.contains("历史记录") || lower.contains("歷史記錄") { return "history" }
        if lower.contains("gemini") { return "gemini" }
        if lower.contains("google lens") || lower.contains("智能镜头") || lower.contains("智慧鏡頭") { return "lens" }
        if lower.contains("google search") || lower.contains("google 搜索") || lower.contains("google 搜尋") { return "google_search" }
        return nil
    }

    func inspectSidePanel(in window: AXUIElement) -> DetectedPanel {
        let nodes = collectChromeNodes(in: window, maxDepth: 14, maxNodes: 800)
        let windowFrame = axFrame(window)

        var resizeHandle: AXUIElement?
        var explicitCloseBtn: AXUIElement?
        var sidePanelContainer: AXUIElement?

        for (info, _) in nodes {
            let lowerAll = info.combinedText.lowercased()
            if isDevToolsText(lowerAll) { continue }

            if resizeHandle == nil && resizeHandleKeywords.contains(where: { lowerAll.contains($0) }) {
                resizeHandle = info.element
            }

            if explicitCloseBtn == nil && info.role == "AXButton" {
                let btnText = "\(info.title) \(info.description)".lowercased()
                if closePanelExactKeywords.contains(where: { btnText.contains($0) }) {
                    explicitCloseBtn = info.element
                }
            }

            if sidePanelContainer == nil && info.role != "AXButton" && info.role != "AXMenuItem" {
                let labelLower = normalizeText(info.primaryLabel)
                if labelLower == "side panel" || labelLower == "侧边栏" || labelLower == "側邊欄" {
                    sidePanelContainer = info.element
                }
            }
        }

        if sidePanelContainer == nil, let anchor = explicitCloseBtn ?? resizeHandle {
            sidePanelContainer = findEnclosingSidePanelContainer(from: anchor, windowFrame: windowFrame)
        }

        let isOpen = (resizeHandle != nil) || (explicitCloseBtn != nil) || (sidePanelContainer != nil)
        if !isOpen {
            return DetectedPanel(
                container: nil,
                closeButton: nil,
                saved: SavedPanel(isOpen: false, title: nil, toolbarButtonName: nil, toolbarButtonDescription: nil, isPinned: nil, builtinKind: nil)
            )
        }

        var panelTitle: String?
        var isPinned: Bool?
        var closeButton = explicitCloseBtn

        for (info, _) in nodes {
            if info.role == "AXCheckBox" || info.role == "AXButton" {
                let lower = normalizeText(info.primaryLabel)
                if unpinLabels.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
                    isPinned = true
                } else if pinLabels.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
                    isPinned = false
                }
            }
        }

        if let container = sidePanelContainer {
            let panelNodes = collectChromeNodes(in: container, maxDepth: 8, maxNodes: 200)
            for (info, _) in panelNodes {
                let label = info.primaryLabel
                let lower = normalizeText(label)

                if info.role == "AXButton", closeButton == nil {
                    if closePanelExactKeywords.contains(where: { lower.contains($0) }) || genericCloseLabels.contains(lower) {
                        closeButton = info.element
                    }
                }

                if panelTitle == nil && (info.role == "AXStaticText" || info.role == "AXHeading" || info.role == "AXPopUpButton" || info.role == "AXComboBox") {
                    if !label.isEmpty && !isGenericSidePanelLabel(lower) {
                        panelTitle = label
                    }
                }
            }
        }

        let toolbarButtons = collectToolbarButtons(in: window, allNodes: nodes)
        let matchedToolbar = matchToolbarButton(buttons: toolbarButtons, panelTitle: panelTitle)

        let effectiveTitle = panelTitle ?? matchedToolbar?.primaryLabel
        let builtinKind = effectiveTitle.flatMap { classifyBuiltinKind(title: $0) }

        return DetectedPanel(
            container: sidePanelContainer,
            closeButton: closeButton,
            saved: SavedPanel(
                isOpen: true,
                title: effectiveTitle,
                toolbarButtonName: matchedToolbar?.title.isEmpty == false ? matchedToolbar?.title : matchedToolbar?.primaryLabel,
                toolbarButtonDescription: matchedToolbar?.description.isEmpty == false ? matchedToolbar?.description : nil,
                isPinned: isPinned,
                builtinKind: builtinKind
            )
        )
    }

    private func findEnclosingSidePanelContainer(from element: AXUIElement, windowFrame: CGRect?) -> AXUIElement? {
        var current: AXUIElement? = element
        var best: AXUIElement?
        var depth = 0
        while let el = current, depth < 8 {
            if axString(el, kAXRoleAttribute) == "AXWindow" { break }
            if let frame = axFrame(el) {
                let winW = windowFrame?.width ?? 1440
                if frame.width >= 180 && frame.width < winW * 0.75 && frame.height >= 200 {
                    best = el
                }
            }
            if let parent = axCopyAttribute(el, kAXParentAttribute) {
                current = (parent as! AXUIElement)
            } else {
                break
            }
            depth += 1
        }
        return best
    }

    private func collectToolbarButtons(in window: AXUIElement, allNodes: [(AXNodeInfo, AXUIElement?)]? = nil) -> [AXNodeInfo] {
        let nodes = allNodes ?? collectChromeNodes(in: window, maxDepth: 12, maxNodes: 600)
        var toolbarButtons: [AXNodeInfo] = []
        for (info, _) in nodes where info.role == "AXToolbar" {
            let subNodes = collectChromeNodes(in: info.element, maxDepth: 8, maxNodes: 250)
            for (sub, _) in subNodes {
                if sub.role == "AXButton"
                    || sub.role == "AXPopUpButton"
                    || sub.role == "AXMenuButton"
                    || (sub.role == "AXCheckBox" && sub.subrole == "AXToggleButton") {
                    toolbarButtons.append(sub)
                }
            }
        }
        return toolbarButtons
    }

    private func matchToolbarButton(buttons: [AXNodeInfo], panelTitle: String?) -> AXNodeInfo? {
        let normTitle = panelTitle.map { normalizeText($0) } ?? ""
        let usable = buttons.filter { !isNavigationButton($0) && !isTransientCloseButton($0) }

        if !normTitle.isEmpty {
            if let pressedMatch = usable.first(where: { isButtonPressedOrSelected($0.element) && buttonMatchesTitle($0, normTitle: normTitle) }) {
                return pressedMatch
            }
            if let match = usable.first(where: { buttonMatchesTitle($0, normTitle: normTitle) }) {
                return match
            }
        }

        if let pressed = usable.first(where: { isButtonPressedOrSelected($0.element) }) {
            return pressed
        }

        return usable.first { btn in
            let text = "\(btn.title) \(btn.description)".lowercased()
            return genericOpenSidePanelLabels.contains { text.contains($0) }
        }
    }

    private func buttonMatchesTitle(_ btn: AXNodeInfo, normTitle: String) -> Bool {
        let fields = [btn.title, btn.description].map { firstLineNormalized($0) }.filter { !$0.isEmpty }
        for f in fields {
            if f == normTitle || f.contains(normTitle) || normTitle.contains(f) {
                return true
            }
        }
        return false
    }

    // MARK: - Actions: Shortcut / Close / Reopen

    func browserPid(for app: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    func sendShortcut(_ shortcut: ShortcutSpec, toBrowserPid pid: pid_t) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: false)
        else {
            return false
        }

        var flags: CGEventFlags = []
        if shortcut.command { flags.insert(.maskCommand) }
        if shortcut.control { flags.insert(.maskControl) }
        if shortcut.option { flags.insert(.maskAlternate) }
        if shortcut.shift { flags.insert(.maskShift) }

        keyDown.flags = flags
        keyUp.flags = flags

        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        keyDown.timestamp = now
        keyUp.timestamp = now + 2_000_000

        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }

    func closeSidePanel(in window: AXUIElement, app: AXUIElement, detected: DetectedPanel, shortcut: ShortcutSpec?) -> Bool {
        if let shortcut, let pid = browserPid(for: app) {
            if sendShortcut(shortcut, toBrowserPid: pid),
               waitForSidePanelState(in: window, expectedOpen: false, timeoutMs: 220) {
                return true
            }
        }

        if let closeBtn = detected.closeButton {
            _ = axPress(closeBtn)
            if waitForSidePanelState(in: window, expectedOpen: false, timeoutMs: 450) {
                return true
            }
        }

        if let btnName = detected.saved.toolbarButtonName {
            let buttons = collectToolbarButtons(in: window)
            if let btn = buttons.first(where: { buttonMatchesSaved($0, saved: detected.saved, preferredName: btnName) }) {
                _ = axPress(btn.element)
                if waitForSidePanelState(in: window, expectedOpen: false, timeoutMs: 450) {
                    return true
                }
            }
        }

        return !isSidePanelOpenFast(in: window)
    }

    func reopenSidePanel(in window: AXUIElement, app: AXUIElement, savedPanel: SavedPanel, shortcut: ShortcutSpec?) -> (reopened: Bool, reason: String) {
        if isSidePanelOpenFast(in: window) {
            return (false, "already_open")
        }

        // Priority 1: Silent user-configured shortcut
        if let shortcut, let pid = browserPid(for: app) {
            for attempt in 0..<3 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.12) }
                if isSidePanelOpenFast(in: window) {
                    return (true, "reopened_via_shortcut")
                }
                if sendShortcut(shortcut, toBrowserPid: pid),
                   waitForSidePanelState(in: window, expectedOpen: true, timeoutMs: 300) {
                    return (true, "reopened_via_shortcut")
                }
            }
        }

        // Wait briefly for toolbar to reappear after fullscreen exit
        var buttons: [AXNodeInfo] = []
        for _ in 0..<12 {
            if isSidePanelOpenFast(in: window) {
                return (false, "already_open")
            }
            buttons = collectToolbarButtons(in: window)
            if !buttons.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.05)
        }

        // Priority 2: Pinned toolbar button (silent)
        if let btn = findBestRestoreToolbarButton(buttons: buttons, saved: savedPanel) {
            _ = axPress(btn.element)
            if waitForSidePanelState(in: window, expectedOpen: true, timeoutMs: 600) {
                return (true, "reopened_via_toolbar")
            }
        }

        // Priority 3: Built-in Chrome menu bar
        if let kind = savedPanel.builtinKind {
            if reopenViaMenuBar(app: app, builtinKind: kind) {
                if waitForSidePanelState(in: window, expectedOpen: true, timeoutMs: 700) {
                    return (true, "reopened_via_menubar")
                }
            }
        }

        // Priority 4: Unpinned extension menu (fallback with AXScrollToVisible)
        if let title = savedPanel.title, !title.isEmpty {
            if reopenViaExtensionsMenu(app: app, window: window, toolbarButtons: buttons, extensionTitle: title) {
                if waitForSidePanelState(in: window, expectedOpen: true, timeoutMs: 700) {
                    return (true, "reopened_via_extensions_menu")
                }
            }
        }

        // Priority 5: Generic "Show side panel" button
        if let genericBtn = buttons.first(where: { btn in
            let text = "\(btn.title) \(btn.description)".lowercased()
            return genericOpenSidePanelLabels.contains { text.contains($0) }
        }) {
            _ = axPress(genericBtn.element)
            if waitForSidePanelState(in: window, expectedOpen: true, timeoutMs: 600) {
                return (true, "reopened_via_generic_button")
            }
        }

        return (false, "restore_target_not_found")
    }

    private func buttonMatchesSaved(_ btn: AXNodeInfo, saved: SavedPanel, preferredName: String? = nil) -> Bool {
        if isNavigationButton(btn) || isTransientCloseButton(btn) { return false }
        let candidates = [preferredName, saved.toolbarButtonName, saved.toolbarButtonDescription, saved.title]
            .compactMap { $0 }
            .map { normalizeText($0) }
            .filter { !$0.isEmpty }
        let fields = [btn.title, btn.description].map { firstLineNormalized($0) }.filter { !$0.isEmpty }
        for c in candidates {
            for f in fields {
                if f == c || f.contains(c) || c.contains(f) { return true }
            }
        }
        return false
    }

    private func findBestRestoreToolbarButton(buttons: [AXNodeInfo], saved: SavedPanel) -> AXNodeInfo? {
        if let name = saved.toolbarButtonName, !name.isEmpty {
            let norm = firstLineNormalized(name)
            if let exact = buttons.first(where: {
                !isNavigationButton($0) && !isTransientCloseButton($0)
                    && (firstLineNormalized($0.title) == norm || firstLineNormalized($0.description) == norm)
            }) {
                return exact
            }
        }
        return buttons.first(where: { buttonMatchesSaved($0, saved: saved) })
    }

    private func reopenViaMenuBar(app: AXUIElement, builtinKind: String) -> Bool {
        guard let menuBarRef = axCopyAttribute(app, kAXMenuBarAttribute) else { return false }
        let menuBar = menuBarRef as! AXUIElement

        let targets: [(topMenus: [String], itemKeywords: [String])]
        switch builtinKind {
        case "bookmarks":
            targets = [(["bookmarks", "书签", "書籤"], ["show bookmarks in side panel", "在侧边栏中显示书签", "show all bookmarks", "显示所有书签"])]
        case "reading_list":
            targets = [(["bookmarks", "书签", "書籤"], ["reading list", "阅读清单", "閱讀清單"])]
        case "reading_mode":
            targets = [(["view", "查看", "顯示方式"], ["reading mode", "阅读模式", "閱讀模式"])]
        case "history":
            targets = [(["history", "历史记录", "歷史記錄"], ["show history in side panel", "在侧边栏中显示历史记录"])]
        default:
            return false
        }

        for target in targets {
            for topItem in axChildren(menuBar) {
                let topTitle = normalizeText(axString(topItem, kAXTitleAttribute))
                guard target.topMenus.contains(where: { topTitle.contains($0) }) else { continue }
                for (node, _) in collectChromeNodes(in: topItem, maxDepth: 4, maxNodes: 120) where node.role == "AXMenuItem" {
                    let itemTitle = normalizeText(node.title)
                    if target.itemKeywords.contains(where: { itemTitle.contains($0) }) {
                        if axPress(node.element) { return true }
                    }
                }
            }
        }
        return false
    }

    private func extractTitleCandidates(_ rawTitle: String) -> [String] {
        let full = normalizeText(rawTitle)
        var candidates: [String] = []
        if !full.isEmpty { candidates.append(full) }
        for sep in [": ", "：", " - ", " — "] {
            if let range = rawTitle.range(of: sep) {
                let prefix = normalizeText(String(rawTitle[..<range.lowerBound]))
                if prefix.count >= 2 && !candidates.contains(prefix) {
                    candidates.append(prefix)
                }
            }
        }
        return candidates
    }

    private func reopenViaExtensionsMenu(app: AXUIElement, window: AXUIElement, toolbarButtons: [AXNodeInfo], extensionTitle: String) -> Bool {
        let buttons = toolbarButtons.isEmpty ? collectToolbarButtons(in: window) : toolbarButtons
        guard let extButton = buttons.first(where: { btn in
            let text = "\(btn.title) \(btn.description)".lowercased()
            return extensionsButtonLabels.contains { text.contains($0) }
        }) else {
            return false
        }

        let existingCount = ((axCopyAttribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []).count
        guard axPress(extButton.element) else { return false }

        let titleCandidates = extractTitleCandidates(extensionTitle)
        let deadline = Date().addingTimeInterval(0.75)

        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.035)
            let windows = (axCopyAttribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [window]
            let searchOrder = windows.count > existingCount
                ? windows.filter { !CFEqual($0, window) } + [window]
                : windows

            for win in searchOrder {
                let nodes = collectChromeNodes(in: win, maxDepth: 12, maxNodes: 2000)
                if let match = nodes.first(where: { info, _ in
                    guard info.role == "AXButton" || info.role == "AXMenuItem" || info.role == "AXPopUpButton" else { return false }
                    let text = firstLineNormalized(info.primaryLabel)
                    guard !text.isEmpty, !isNavigationButton(info), !isTransientCloseButton(info) else { return false }
                    return titleCandidates.contains { cand in
                        text == cand || text.contains(cand) || (text.count >= 3 && cand.contains(text))
                    }
                }) {
                    _ = AXUIElementPerformAction(match.0.element, "AXScrollToVisible" as CFString)
                    Thread.sleep(forTimeInterval: 0.04)
                    return axPress(match.0.element)
                }
            }
        }

        return false
    }

    private func waitForSidePanelState(in window: AXUIElement, expectedOpen: Bool, timeoutMs: Int) -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if isSidePanelOpenFast(in: window) == expectedOpen {
                return true
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return isSidePanelOpenFast(in: window) == expectedOpen
    }
}

// MARK: - Standalone Fullscreen Watcher (Zero Browser Extension Needed)

final class FullscreenMonitorEngine {
    struct WindowSession {
        var inContentFullscreen: Bool = false
        var nonFullscreenStreak: Int = 0
        var autoClosedByUs: Bool = false
        var userToggledDuringFullscreen: Bool = false
        var savedPanel: SavedPanel?
        var graceUntil: Date = .distantPast
    }

    private let controller: ChromeController
    private let queue = DispatchQueue(label: "com.autosidepanel.watcher", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var sessions: [AXWindowKey: WindowSession] = [:]

    init(controller: ChromeController) {
        self.controller = controller
    }

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        guard SettingsStore.shared.isEnabled, controller.checkAccessibility() else {
            return
        }

        var seenKeys = Set<AXWindowKey>()

        for app in controller.runningBrowserApplications() {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            var candidateWindows: [AXUIElement] = []
            var appWindowKeys = Set<AXWindowKey>()

            func appendWindow(_ w: AXUIElement) {
                let k = AXWindowKey(element: w)
                if appWindowKeys.insert(k).inserted {
                    candidateWindows.append(w)
                }
            }

            if let list = axCopyAttribute(appEl, kAXWindowsAttribute) as? [AXUIElement] {
                for w in list { appendWindow(w) }
            }
            // Windows in macOS fullscreen Spaces may be omitted from kAXWindowsAttribute when the watcher is on another Space.
            if let focused = axCopyAttribute(appEl, kAXFocusedWindowAttribute) {
                appendWindow(focused as! AXUIElement)
            }
            if let main = axCopyAttribute(appEl, kAXMainWindowAttribute) {
                appendWindow(main as! AXUIElement)
            }

            for win in candidateWindows {
                let key = AXWindowKey(element: win)
                seenKeys.insert(key)

                let (isWinFull, isContentFull) = controller.checkWindowFullscreenState(in: win)
                var session = sessions[key] ?? WindowSession()

                if isContentFull {
                    session.nonFullscreenStreak = 0
                    if !session.inContentFullscreen {
                        // Transition: entered web content fullscreen
                        session.inContentFullscreen = true
                        session.autoClosedByUs = false
                        session.userToggledDuringFullscreen = false
                        session.savedPanel = nil

                        let detected = controller.inspectSidePanel(in: win)
                        if detected.saved.isOpen {
                            let shortcut = SettingsStore.shared.findMatchingShortcut(for: detected.saved)
                            let closed = controller.closeSidePanel(in: win, app: appEl, detected: detected, shortcut: shortcut)
                            logEvent("enter_fullscreen title=\(detected.saved.title ?? "nil") closed=\(closed) shortcut=\(shortcut?.display ?? "none")")
                            if closed {
                                session.autoClosedByUs = true
                                session.savedPanel = detected.saved
                                session.graceUntil = Date().addingTimeInterval(0.5)
                            }
                        }
                    } else if session.autoClosedByUs && !session.userToggledDuringFullscreen && Date() >= session.graceUntil {
                        // Monitor manual user toggle during fullscreen
                        if controller.isSidePanelOpenFast(in: win) {
                            session.userToggledDuringFullscreen = true
                            logEvent("user_toggled_during_fullscreen detected")
                        }
                    }
                } else if session.inContentFullscreen {
                    // Immediate exit if macOS window exited fullscreen; brief 2-tick debounce if still in green-button fullscreen
                    session.nonFullscreenStreak += 1
                    let confirmedExit = !isWinFull || session.nonFullscreenStreak >= 2
                    if confirmedExit {
                        let shouldReopen = session.autoClosedByUs && !session.userToggledDuringFullscreen
                        let savedPanel = session.savedPanel

                        session = WindowSession()
                        sessions[key] = session

                        if shouldReopen, let saved = savedPanel {
                            let shortcut = SettingsStore.shared.findMatchingShortcut(for: saved)
                            let res = controller.reopenSidePanel(in: win, app: appEl, savedPanel: saved, shortcut: shortcut)
                            logEvent("exit_fullscreen reopen=\(res.reopened) reason=\(res.reason) shortcut=\(shortcut?.display ?? "none")")
                        } else {
                            logEvent("exit_fullscreen skipped (autoClosed=\(shouldReopen))")
                        }
                        continue
                    }
                }

                sessions[key] = session
            }
        }

        // Prune closed windows
        sessions = sessions.filter { seenKeys.contains($0.key) }
    }
}

// MARK: - Native Direct Shortcut Recorder View (Zero Chrome Interception)

final class ShortcutRecorderView: NSView {
    var onShortcutRecorded: ((ShortcutSpec) -> Void)?
    private(set) var recordedShortcut: ShortcutSpec?

    private let label = NSTextField(labelWithString: "点击后直接按快捷键")
    private var isRecording = false
    private var keyMonitor: Any?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1

        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopRecording()
    }

    func clear() {
        recordedShortcut = nil
        stopRecording()
        updateAppearance()
    }

    func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        window?.makeFirstResponder(self)
        updateAppearance()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.handleKeyEvent(event)
            return nil // Consume event so ⌘M / ⌘W / ⌘H never trigger app menu actions while recording
        }
    }

    func stopRecording() {
        isRecording = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            stopRecording()
        } else {
            beginRecording()
        }
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    private func handleKeyEvent(_ event: NSEvent) {
        let code = event.keyCode
        if code == UInt16(kVK_Escape) {
            stopRecording()
            return
        }
        if code == UInt16(kVK_Delete) || code == UInt16(kVK_ForwardDelete) {
            clear()
            return
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let hasCmd = mods.contains(.command)
        let hasCtrl = mods.contains(.control)
        let hasOpt = mods.contains(.option)
        let hasShift = mods.contains(.shift)

        let isFunctionKey = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F].contains(Int(code))
        if !hasCmd && !hasCtrl && !hasOpt && !isFunctionKey {
            NSSound.beep()
            return
        }

        let display = formatShortcutDisplay(
            keyCode: code,
            command: hasCmd,
            control: hasCtrl,
            option: hasOpt,
            shift: hasShift
        )
        let spec = ShortcutSpec(
            keyCode: code,
            command: hasCmd,
            control: hasCtrl,
            option: hasOpt,
            shift: hasShift,
            display: display
        )
        recordedShortcut = spec
        stopRecording()
        onShortcutRecorded?(spec)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        if isRecording {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            label.stringValue = "请按下快捷键…"
            label.textColor = .controlAccentColor
        } else if let sc = recordedShortcut {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            label.stringValue = sc.display
            label.textColor = .labelColor
        } else {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            label.stringValue = "点击后直接按快捷键"
            label.textColor = .secondaryLabelColor
        }
    }
}

// MARK: - Main Settings Window

final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let controller: ChromeController
    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let enableSwitch = NSSwitch()

    private let permissionBox = NSView()
    private let permissionLabel = NSTextField(wrappingLabelWithString: "")
    private let permissionButton = NSButton(title: "开启辅助功能权限", target: nil, action: nil)

    private let matchField = NSTextField()
    private let recorderView = ShortcutRecorderView()
    private let addButton = NSButton(title: "添加", target: nil, action: nil)
    private let detectButton = NSButton(title: "读取当前侧边栏", target: nil, action: nil)
    private let feedbackLabel = NSTextField(labelWithString: "")
    private let rulesStack = NSStackView()
    private let emptyRulesLabel = NSTextField(labelWithString: "暂未配置快捷键。建议为常用侧边栏（如 Sider）配置快捷键，或将其固定到 Chrome 工具栏。")

    private let loginCheckbox = NSButton(checkboxWithTitle: "开机自动启动", target: nil, action: nil)
    private let hideButton = NSButton(title: "隐藏到菜单栏", target: nil, action: nil)

    private var refreshTimer: Timer?
    var onStatusChange: ((Bool, Bool) -> Void)?

    init(controller: ChromeController) {
        self.controller = controller
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 470),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Auto Side Panel"
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        setupUI()
        refreshState()
        reloadRulesUI()
        startPolling()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -18)
        ])

        // 1. Header
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 40),
            iconView.heightAnchor.constraint(equalToConstant: 40)
        ])

        let titleCol = NSStackView()
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 3

        let titleField = NSTextField(labelWithString: "Auto Side Panel")
        titleField.font = NSFont.systemFont(ofSize: 15, weight: .semibold)

        let statusRow = NSStackView()
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 9),
            statusDot.heightAnchor.constraint(equalToConstant: 9)
        ])

        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusRow.addArrangedSubview(statusDot)
        statusRow.addArrangedSubview(statusLabel)

        titleCol.addArrangedSubview(titleField)
        titleCol.addArrangedSubview(statusRow)

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        enableSwitch.target = self
        enableSwitch.action = #selector(onToggleEnabled)

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(titleCol)
        headerRow.addArrangedSubview(headerSpacer)
        headerRow.addArrangedSubview(enableSwitch)
        root.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // 2. Permission banner (hidden once granted)
        permissionBox.wantsLayer = true
        permissionBox.layer?.cornerRadius = 10
        permissionBox.layer?.borderWidth = 1
        permissionBox.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.10).cgColor
        permissionBox.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.35).cgColor
        permissionBox.translatesAutoresizingMaskIntoConstraints = false

        let permStack = NSStackView()
        permStack.orientation = .vertical
        permStack.alignment = .leading
        permStack.spacing = 8
        permStack.translatesAutoresizingMaskIntoConstraints = false
        permissionBox.addSubview(permStack)

        NSLayoutConstraint.activate([
            permStack.topAnchor.constraint(equalTo: permissionBox.topAnchor, constant: 12),
            permStack.bottomAnchor.constraint(equalTo: permissionBox.bottomAnchor, constant: -12),
            permStack.leadingAnchor.constraint(equalTo: permissionBox.leadingAnchor, constant: 14),
            permStack.trailingAnchor.constraint(equalTo: permissionBox.trailingAnchor, constant: -14)
        ])

        permissionLabel.font = NSFont.systemFont(ofSize: 12.5)
        permissionLabel.preferredMaxLayoutWidth = 420
        if #available(macOS 27.3, *) {
            permissionLabel.stringValue = "需要辅助功能权限：点击下方按钮前往「辅助功能」，点左下角「+」添加 Auto Side Panel，再点「选取 App」选中 Google Chrome。"
        } else {
            permissionLabel.stringValue = "需要辅助功能权限：点击下方按钮前往「辅助功能」，勾选开启 Auto Side Panel。"
        }

        permissionButton.bezelStyle = .rounded
        permissionButton.target = self
        permissionButton.action = #selector(onRequestPermission)

        permStack.addArrangedSubview(permissionLabel)
        permStack.addArrangedSubview(permissionButton)

        root.addArrangedSubview(permissionBox)
        permissionBox.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // 3. Shortcut settings section
        let sectionHead = NSStackView()
        sectionHead.orientation = .horizontal
        sectionHead.alignment = .centerY
        sectionHead.translatesAutoresizingMaskIntoConstraints = false

        let sectionTitle = NSTextField(labelWithString: "侧边栏快捷键（优先无感开关）")
        sectionTitle.font = NSFont.systemFont(ofSize: 13, weight: .semibold)

        let secSpacer = NSView()
        secSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        detectButton.bezelStyle = .rounded
        detectButton.controlSize = .small
        detectButton.target = self
        detectButton.action = #selector(onDetectCurrentPanel)

        sectionHead.addArrangedSubview(sectionTitle)
        sectionHead.addArrangedSubview(secSpacer)
        sectionHead.addArrangedSubview(detectButton)
        root.addArrangedSubview(sectionHead)
        sectionHead.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let inputRow = NSStackView()
        inputRow.orientation = .horizontal
        inputRow.alignment = .centerY
        inputRow.spacing = 8
        inputRow.translatesAutoresizingMaskIntoConstraints = false

        matchField.placeholderString = "侧边栏名称，如 Sider"
        matchField.font = NSFont.systemFont(ofSize: 12.5)
        matchField.translatesAutoresizingMaskIntoConstraints = false
        matchField.heightAnchor.constraint(equalToConstant: 28).isActive = true

        recorderView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            recorderView.widthAnchor.constraint(equalToConstant: 146),
            recorderView.heightAnchor.constraint(equalToConstant: 28)
        ])

        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(onAddShortcut)

        inputRow.addArrangedSubview(matchField)
        inputRow.addArrangedSubview(recorderView)
        inputRow.addArrangedSubview(addButton)
        root.addArrangedSubview(inputRow)
        inputRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        feedbackLabel.font = NSFont.systemFont(ofSize: 11.5)
        feedbackLabel.textColor = .secondaryLabelColor
        feedbackLabel.isHidden = true
        root.addArrangedSubview(feedbackLabel)

        rulesStack.orientation = .vertical
        rulesStack.alignment = .leading
        rulesStack.spacing = 6
        rulesStack.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(rulesStack)
        rulesStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        emptyRulesLabel.font = NSFont.systemFont(ofSize: 12)
        emptyRulesLabel.textColor = .secondaryLabelColor
        emptyRulesLabel.maximumNumberOfLines = 2
        emptyRulesLabel.preferredMaxLayoutWidth = 450
        root.addArrangedSubview(emptyRulesLabel)

        // 4. Concise priority & limitation note
        let noteBox = NSView()
        noteBox.wantsLayer = true
        noteBox.layer?.cornerRadius = 8
        noteBox.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        noteBox.layer?.borderWidth = 1
        noteBox.layer?.borderColor = NSColor.separatorColor.cgColor
        noteBox.translatesAutoresizingMaskIntoConstraints = false

        let noteLabel = NSTextField(wrappingLabelWithString: "恢复优先级：自定义快捷键（无感） → 已固定到工具栏的按钮（无感） → 扩展程序菜单兜底。\n提示：未固定且未配快捷键的扩展，若在下拉列表中需要滚动或不支持直接点击开关，可能无法自动恢复，建议配置快捷键或固定到工具栏。")
        noteLabel.font = NSFont.systemFont(ofSize: 11.5)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.preferredMaxLayoutWidth = 426
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteBox.addSubview(noteLabel)
        NSLayoutConstraint.activate([
            noteLabel.topAnchor.constraint(equalTo: noteBox.topAnchor, constant: 10),
            noteLabel.bottomAnchor.constraint(equalTo: noteBox.bottomAnchor, constant: -10),
            noteLabel.leadingAnchor.constraint(equalTo: noteBox.leadingAnchor, constant: 12),
            noteLabel.trailingAnchor.constraint(equalTo: noteBox.trailingAnchor, constant: -12)
        ])
        root.addArrangedSubview(noteBox)
        noteBox.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // 5. Footer
        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        loginCheckbox.target = self
        loginCheckbox.action = #selector(onToggleLoginItem)
        loginCheckbox.font = NSFont.systemFont(ofSize: 12)

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        hideButton.bezelStyle = .rounded
        hideButton.target = self
        hideButton.action = #selector(onHideWindow)

        footerRow.addArrangedSubview(loginCheckbox)
        footerRow.addArrangedSubview(footerSpacer)
        footerRow.addArrangedSubview(hideButton)
        root.addArrangedSubview(footerRow)
        footerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func startPolling() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshState()
        }
    }

    func refreshState() {
        let trusted = controller.checkAccessibility()
        let enabled = SettingsStore.shared.isEnabled
        enableSwitch.state = enabled ? .on : .off

        if #available(macOS 13.0, *) {
            loginCheckbox.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            loginCheckbox.isHidden = false
        } else {
            loginCheckbox.isHidden = true
        }

        permissionBox.isHidden = trusted

        if !trusted {
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = "需要辅助功能权限"
        } else if !enabled {
            statusDot.layer?.backgroundColor = NSColor.systemGray.cgColor
            statusLabel.stringValue = "已暂停"
        } else {
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "运行正常"
        }

        onStatusChange?(trusted, enabled)
    }

    private func reloadRulesUI() {
        for view in rulesStack.arrangedSubviews {
            rulesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let rules = SettingsStore.shared.rules
        emptyRulesLabel.isHidden = !rules.isEmpty
        rulesStack.isHidden = rules.isEmpty

        for rule in rules {
            let row = NSView()
            row.wantsLayer = true
            row.layer?.cornerRadius = 7
            row.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            row.layer?.borderWidth = 1
            row.layer?.borderColor = NSColor.separatorColor.cgColor
            row.translatesAutoresizingMaskIntoConstraints = false

            let hStack = NSStackView()
            hStack.orientation = .horizontal
            hStack.alignment = .centerY
            hStack.spacing = 8
            hStack.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(hStack)

            NSLayoutConstraint.activate([
                hStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
                hStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
                hStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
                hStack.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8)
            ])

            let nameLabel = NSTextField(labelWithString: rule.match)
            nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            nameLabel.lineBreakMode = .byTruncatingTail

            let badge = NSTextField(labelWithString: rule.shortcut.display)
            badge.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            badge.textColor = .controlAccentColor

            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

            let delBtn = NSButton(title: "删除", target: self, action: #selector(onDeleteRule(_:)))
            delBtn.bezelStyle = .rounded
            delBtn.controlSize = .small
            delBtn.identifier = NSUserInterfaceItemIdentifier(rule.id)

            hStack.addArrangedSubview(nameLabel)
            hStack.addArrangedSubview(badge)
            hStack.addArrangedSubview(spacer)
            hStack.addArrangedSubview(delBtn)

            rulesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rulesStack.widthAnchor).isActive = true
        }
    }

    private func showFeedback(_ text: String, isError: Bool = false) {
        feedbackLabel.stringValue = text
        feedbackLabel.textColor = isError ? .systemRed : .systemGreen
        feedbackLabel.isHidden = false
    }

    @objc private func onToggleEnabled() {
        SettingsStore.shared.isEnabled = (enableSwitch.state == .on)
        refreshState()
    }

    @objc private func onRequestPermission() {
        _ = controller.requestAccessibilityPromptAndOpenSettings()
        refreshState()
    }

    @objc private func onDetectCurrentPanel() {
        guard controller.checkAccessibility() else {
            showFeedback("请先开启辅助功能权限。", isError: true)
            return
        }
        guard let target = controller.findPrimaryBrowserWindow() else {
            showFeedback("未检测到运行中的 Chrome 窗口。", isError: true)
            return
        }
        let detected = controller.inspectSidePanel(in: target.window)
        if detected.saved.isOpen, let rawTitle = detected.saved.title, !rawTitle.isEmpty {
            let simplified = simplifyPanelTitle(rawTitle)
            matchField.stringValue = simplified
            recorderView.beginRecording()
            showFeedback("已识别「\(simplified)」，请直接按下它的切换快捷键。")
        } else {
            showFeedback("当前 Chrome 未检测到打开的侧边栏，请先打开目标侧边栏再试。", isError: true)
        }
    }

    @objc private func onAddShortcut() {
        let match = matchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !match.isEmpty else {
            showFeedback("请输入侧边栏名称（或点「读取当前侧边栏」）。", isError: true)
            return
        }
        guard let sc = recorderView.recordedShortcut else {
            showFeedback("请点击快捷键框并直接按下组合键。", isError: true)
            recorderView.beginRecording()
            return
        }

        SettingsStore.shared.upsertRule(match: match, shortcut: sc)
        matchField.stringValue = ""
        recorderView.clear()
        reloadRulesUI()
        showFeedback("已保存「\(match)」的快捷键：\(sc.display)")
    }

    @objc private func onDeleteRule(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        SettingsStore.shared.removeRule(id: id)
        reloadRulesUI()
    }

    @objc private func onToggleLoginItem() {
        if #available(macOS 13.0, *) {
            do {
                if loginCheckbox.state == .on {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                loginCheckbox.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            }
        }
    }

    @objc private func onHideWindow() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        recorderView.stopRecording()
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let startInBackground: Bool
    private let controller = ChromeController()
    private var watcher: FullscreenMonitorEngine?
    private var windowController: MainWindowController?
    private var statusItem: NSStatusItem?

    private let statusMenuItem = NSMenuItem(title: "状态：检测中…", action: nil, keyEquivalent: "")
    private let enabledMenuItem = NSMenuItem(title: "启用自动收起", action: #selector(onToggleMenuEnabled), keyEquivalent: "")

    init(startInBackground: Bool) {
        self.startInBackground = startInBackground
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleId = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let existing = others.first {
                existing.activate()
                NSApp.terminate(nil)
                return
            }
        }

        let engine = FullscreenMonitorEngine(controller: controller)
        engine.start()
        watcher = engine

        setupStatusBar()

        let wc = MainWindowController(controller: controller)
        wc.onStatusChange = { [weak self] trusted, enabled in
            guard let self else { return }
            if !trusted {
                self.statusMenuItem.title = "状态：需要辅助功能权限"
            } else if !enabled {
                self.statusMenuItem.title = "状态：已暂停"
            } else {
                self.statusMenuItem.title = "状态：运行正常"
            }
            self.enabledMenuItem.state = enabled ? .on : .off
        }
        windowController = wc

        let trusted = controller.checkAccessibility()
        if startInBackground && trusted {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showMainWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        watcher?.stop()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Auto Side Panel") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "SP"
            }
        }

        let menu = NSMenu()
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        enabledMenuItem.target = self
        enabledMenuItem.state = SettingsStore.shared.isEnabled ? .on : .off
        menu.addItem(enabledMenuItem)

        menu.addItem(NSMenuItem.separator())

        let openItem = NSMenuItem(title: "打开设置窗口", action: #selector(onOpenWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "退出", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    @objc private func onToggleMenuEnabled() {
        SettingsStore.shared.isEnabled = !SettingsStore.shared.isEnabled
        windowController?.refreshState()
    }

    @objc private func onOpenWindow() {
        showMainWindow()
    }

    @objc private func onQuit() {
        NSApp.terminate(nil)
    }

    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        windowController?.refreshState()
        windowController?.showWindow(nil)
        windowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Entry Point

let cliArgs = Array(CommandLine.arguments.dropFirst())
if cliArgs.first == "--inspect" {
    let controller = ChromeController()
    let trusted = controller.checkAccessibility()
    var result: [String: Any] = ["accessibilityGranted": trusted]
    if trusted, let target = controller.findPrimaryBrowserWindow() {
        let fs = controller.checkWindowFullscreenDetails(in: target.window)
        let panel = controller.inspectSidePanel(in: target.window)
        let windowsCount = (axCopyAttribute(target.app, kAXWindowsAttribute) as? [AXUIElement])?.count ?? 0
        result["windowsAttributeCount"] = windowsCount
        result["isWindowFullscreen"] = fs.isWindowFullscreen
        result["isContentFullscreen"] = fs.isContentFullscreen
        result["hasVisibleToolbar"] = fs.hasVisibleToolbar
        result["visitedNodes"] = fs.visitedNodes
        if let f = fs.screenFrame { result["screenFrame"] = "\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width))x\(Int(f.height))" }
        if let f = fs.winFrame { result["winFrame"] = "\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width))x\(Int(f.height))" }
        if let f = fs.toolbarFrame { result["toolbarFrame"] = "\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width))x\(Int(f.height))" }
        if let f = fs.webAreaFrame { result["webAreaFrame"] = "\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width))x\(Int(f.height))" }
        result["panelOpen"] = panel.saved.isOpen
        result["panelTitle"] = panel.saved.title ?? ""
        result["isPinned"] = panel.saved.isPinned as Any
    }
    if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }
    exit(0)
}

let startInBackground = cliArgs.contains("--background")
let app = NSApplication.shared
let delegate = AppDelegate(startInBackground: startInBackground)
app.delegate = delegate
app.run()
