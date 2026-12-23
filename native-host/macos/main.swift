import ApplicationServices
import Cocoa
import Darwin
import Foundation
import ServiceManagement

// MARK: - Constants & Paths

let kAppSupportSubdir = "Library/Application Support/AutoSidePanel"
let kSocketFilename = "helper.sock"
let kHostName = "com.autosidepanel.host"
let kDefaultExtensionId = "gmmdjjeopefcaehplgjldldlbobpljie"

func helperSupportDirectoryURL() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(kAppSupportSubdir, isDirectory: true)
}

func helperSocketPath() -> String {
    helperSupportDirectoryURL().appendingPathComponent(kSocketFilename).path
}

let kBrowserBundleIdentifiers: Set<String> = [
    "com.google.Chrome",
    "com.google.Chrome.canary",
    "com.google.Chrome.beta",
    "com.google.Chrome.dev",
    "org.chromium.Chromium",
    "com.microsoft.edgemac",
    "com.brave.Browser"
]

// MARK: - Protocol Models

struct WindowHint: Codable {
    let windowId: Int?
    let tabTitle: String?
    let left: Double?
    let top: Double?
    let width: Double?
    let height: Double?
    let state: String?
}

struct SavedPanel: Codable {
    let isOpen: Bool
    let title: String?
    let toolbarButtonName: String?
    let toolbarButtonDescription: String?
    let isPinned: Bool?
    let builtinKind: String?
}

struct ShortcutSpec: Codable {
    let code: String
    let meta: Bool?
    let ctrl: Bool?
    let alt: Bool?
    let shift: Bool?
    let display: String?
}

struct ShortcutRule: Codable {
    let match: String
    let shortcut: ShortcutSpec
}

struct IncomingMessage: Codable {
    let requestId: String?
    let action: String
    let sessionId: String?
    let shouldReopen: Bool?
    let savedPanel: SavedPanel?
    let shortcut: ShortcutSpec?
    let shortcutRules: [ShortcutRule]?
    let window: WindowHint?
    let browserPid: Int32?
}

// MARK: - Framed Socket Transport

final class FramedMessenger {
    private let readFD: Int32
    private let writeFD: Int32
    private let writeLock = NSLock()

    init(readFD: Int32, writeFD: Int32) {
        self.readFD = readFD
        self.writeFD = writeFD
    }

    func readFrame() -> Data? {
        var lengthBytes = [UInt8](repeating: 0, count: 4)
        guard Self.readExact(fd: readFD, into: &lengthBytes, count: 4) else {
            return nil
        }

        let length = UInt32(lengthBytes[0])
            | (UInt32(lengthBytes[1]) << 8)
            | (UInt32(lengthBytes[2]) << 16)
            | (UInt32(lengthBytes[3]) << 24)

        if length == 0 || length > 10 * 1024 * 1024 {
            return nil
        }

        var payload = [UInt8](repeating: 0, count: Int(length))
        guard Self.readExact(fd: readFD, into: &payload, count: Int(length)) else {
            return nil
        }
        return Data(payload)
    }

    @discardableResult
    func sendFrame(_ data: Data) -> Bool {
        var length = UInt32(data.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(data)

        writeLock.lock()
        defer { writeLock.unlock() }
        return Self.writeExact(fd: writeFD, data: frame)
    }

    @discardableResult
    func sendJSON(_ dict: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
            return false
        }
        return sendFrame(data)
    }

    static func readExact(fd: Int32, into buffer: inout [UInt8], count: Int) -> Bool {
        var totalRead = 0
        while totalRead < count {
            let n = buffer.withUnsafeMutableBytes { rawPtr -> Int in
                guard let base = rawPtr.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: totalRead), count - totalRead)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            totalRead += n
        }
        return true
    }

    static func writeExact(fd: Int32, data: Data) -> Bool {
        var totalWritten = 0
        let count = data.count
        return data.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            while totalWritten < count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), count - totalWritten)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                totalWritten += n
            }
            return true
        }
    }
}

func createServerSocket(path: String) -> Int32? {
    let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

    Darwin.unlink(path)

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return nil }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    if pathBytes.count >= maxLen {
        Darwin.close(fd)
        return nil
    }

    withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
        rawPtr.copyBytes(from: pathBytes)
        rawPtr[pathBytes.count] = 0
    }

    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.bind(fd, sockPtr, addrLen)
        }
    }

    guard bindRes == 0 else {
        Darwin.close(fd)
        return nil
    }

    Darwin.chmod(path, 0o600)

    guard Darwin.listen(fd, 16) == 0 else {
        Darwin.close(fd)
        return nil
    }

    return fd
}

// MARK: - AXUIElement Helpers

struct AXNodeInfo {
    let element: AXUIElement
    let role: String
    let subrole: String
    let roleDescription: String
    let title: String
    let description: String
    let help: String
    let identifier: String
    let valueString: String
    let frame: CGRect?

    var combinedText: String {
        [title, description, help, roleDescription, identifier, valueString]
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
    }

    var primaryLabel: String {
        if !title.isEmpty { return title }
        if !description.isEmpty { return description }
        if !help.isEmpty { return help }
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

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    guard let arr = axCopyAttribute(element, kAXChildrenAttribute) as? [AXUIElement] else {
        return []
    }
    return arr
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

func axNodeInfo(_ element: AXUIElement) -> AXNodeInfo {
    AXNodeInfo(
        element: element,
        role: axString(element, kAXRoleAttribute),
        subrole: axString(element, kAXSubroleAttribute),
        roleDescription: axString(element, kAXRoleDescriptionAttribute),
        title: axString(element, kAXTitleAttribute),
        description: axString(element, kAXDescriptionAttribute),
        help: axString(element, kAXHelpAttribute),
        identifier: axString(element, kAXIdentifierAttribute),
        valueString: axString(element, kAXValueAttribute),
        frame: axFrame(element)
    )
}

func axPress(_ element: AXUIElement) -> Bool {
    let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
    return err == .success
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

// MARK: - Chrome Side Panel Controller

struct DetectedPanel {
    let container: AXUIElement?
    let resizeHandle: AXUIElement?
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

    private let genericCloseLabels = [
        "close",
        "关闭",
        "關閉"
    ]

    private let pinLabels = [
        "pin",
        "pin to toolbar",
        "固定",
        "固定到工具栏",
        "固定到工具列"
    ]

    private let unpinLabels = [
        "unpin",
        "unpin from toolbar",
        "取消固定",
        "从工具栏取消固定",
        "取消固定到工具栏"
    ]

    private let genericOpenSidePanelLabels = [
        "show side panel",
        "open side panel",
        "显示侧边栏",
        "打开侧边栏",
        "顯示側邊欄",
        "開啟側邊欄"
    ]

    private let extensionsButtonLabels = [
        "extensions",
        "extensions menu",
        "扩展程序",
        "扩展程序菜单",
        "擴充功能"
    ]

    private let devToolsKeywords = [
        "devtools",
        "developer tools",
        "开发者工具",
        "開發人員工具"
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
                // Always open System Settings -> Privacy & Security -> Accessibility
                // so the user gets immediate action even if macOS throttles the system alert.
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
            DispatchQueue.main.sync {
                invoke()
            }
        }
        return granted
    }

    func findBrowserAppElement(preferredPid: pid_t? = nil) -> AXUIElement? {
        if let pid = preferredPid, pid > 1,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            return AXUIElementCreateApplication(pid)
        }

        let running = NSWorkspace.shared.runningApplications
        if let front = running.first(where: { app in
            app.isActive && app.bundleIdentifier.map { kBrowserBundleIdentifiers.contains($0) } == true
        }) {
            return AXUIElementCreateApplication(front.processIdentifier)
        }

        if let chrome = running.first(where: { $0.bundleIdentifier == "com.google.Chrome" }) {
            return AXUIElementCreateApplication(chrome.processIdentifier)
        }

        if let anyBrowser = running.first(where: { app in
            app.bundleIdentifier.map { kBrowserBundleIdentifiers.contains($0) } == true
        }) {
            return AXUIElementCreateApplication(anyBrowser.processIdentifier)
        }

        return nil
    }

    func findTargetWindow(app: AXUIElement, hint: WindowHint?) -> AXUIElement? {
        let windows = (axCopyAttribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if windows.isEmpty {
            if let focused = axCopyAttribute(app, kAXFocusedWindowAttribute) {
                return (focused as! AXUIElement)
            }
            return nil
        }

        if let tabTitle = hint?.tabTitle, !tabTitle.isEmpty {
            if let matched = windows.first(where: { win in
                let title = axString(win, kAXTitleAttribute)
                return !title.isEmpty && title.localizedCaseInsensitiveContains(tabTitle)
            }) {
                return matched
            }
        }

        if let hLeft = hint?.left, let hTop = hint?.top, let hWidth = hint?.width, let hHeight = hint?.height,
           hWidth > 0, hHeight > 0 {
            var bestWindow: AXUIElement?
            var bestScore = Double.greatestFiniteMagnitude
            for win in windows {
                guard let frame = axFrame(win) else { continue }
                let score = abs(Double(frame.origin.x) - hLeft)
                    + abs(Double(frame.origin.y) - hTop)
                    + abs(Double(frame.size.width) - hWidth)
                    + abs(Double(frame.size.height) - hHeight)
                if score < bestScore {
                    bestScore = score
                    bestWindow = win
                }
            }
            if let bestWindow, bestScore < 200 {
                return bestWindow
            }
        }

        if let focused = axCopyAttribute(app, kAXFocusedWindowAttribute) {
            return (focused as! AXUIElement)
        }

        return windows.first
    }

    private func collectChromeNodes(in root: AXUIElement, maxDepth: Int = 14, maxNodes: Int = 600, skipContainers: Bool = true) -> [(AXNodeInfo, AXUIElement?)] {
        var result: [(AXNodeInfo, AXUIElement?)] = []
        var stack: [(AXUIElement, AXUIElement?, Int)] = [(root, nil, 0)]

        while !stack.isEmpty && result.count < maxNodes {
            let (el, parent, depth) = stack.removeLast()
            let role = axString(el, kAXRoleAttribute)

            // Skip web page DOM and tab strip subtrees for 10x faster traversal
            if role == "AXWebArea" {
                continue
            }
            if skipContainers && (role == "AXTabGroup" || role == "AXRadioButton") {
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
                let info = AXNodeInfo(
                    element: el,
                    role: role,
                    subrole: subrole,
                    roleDescription: "",
                    title: title,
                    description: desc,
                    help: "",
                    identifier: "",
                    valueString: valStr,
                    frame: nil
                )
                result.append((info, parent))
            }

            if depth >= maxDepth {
                continue
            }

            let children = axChildren(el)
            for child in children.reversed() {
                stack.append((child, el, depth + 1))
            }
        }
        return result
    }

    // Ultra-fast short-circuit check used for polling and post-action verification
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

    private func isDevToolsText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return devToolsKeywords.contains { lower.contains($0) }
    }

    private func normalizeText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
        if lower.contains("customize chrome") || lower.contains("自定义 chrome") { return "customize_chrome" }
        if lower.contains("other devices") || lower.contains("其他设备") { return "other_devices" }
        return nil
    }

    func inspectSidePanel(in window: AXUIElement) -> DetectedPanel {
        let nodes = collectChromeNodes(in: window, maxDepth: 14, maxNodes: 1500)
        let windowFrame = axFrame(window)

        var resizeHandle: AXUIElement?
        var explicitCloseBtn: AXUIElement?
        var sidePanelContainer: AXUIElement?

        for (info, _) in nodes {
            let lowerAll = info.combinedText.lowercased()
            if isDevToolsText(lowerAll) {
                continue
            }

            if resizeHandle == nil && resizeHandleKeywords.contains(where: { lowerAll.contains($0) }) {
                resizeHandle = info.element
            }

            if explicitCloseBtn == nil && info.role == "AXButton" {
                let btnText = "\(info.title) \(info.description) \(info.help)".lowercased()
                if closePanelExactKeywords.contains(where: { btnText.contains($0) }) {
                    explicitCloseBtn = info.element
                }
            }

            if sidePanelContainer == nil && info.role != "AXButton" && info.role != "AXMenuItem" {
                let labelLower = normalizeText(info.primaryLabel)
                let roleDescLower = normalizeText(info.roleDescription)
                let idLower = normalizeText(info.identifier)
                let isNamedSidePanel =
                    labelLower == "side panel"
                    || labelLower == "侧边栏"
                    || labelLower == "側邊欄"
                    || roleDescLower.contains("side panel")
                    || roleDescLower.contains("侧边栏")
                    || idLower.contains("sidepanel")
                    || idLower.contains("side_panel")

                if isNamedSidePanel {
                    if let frame = info.frame, frame.width >= 120 && frame.height >= 120 {
                        sidePanelContainer = info.element
                    } else if info.frame == nil {
                        sidePanelContainer = info.element
                    }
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
                resizeHandle: nil,
                closeButton: nil,
                saved: SavedPanel(
                    isOpen: false,
                    title: nil,
                    toolbarButtonName: nil,
                    toolbarButtonDescription: nil,
                    isPinned: nil,
                    builtinKind: nil
                )
            )
        }

        var panelTitle: String?
        var isPinned: Bool?
        var closeButton = explicitCloseBtn

        // Check pin/unpin toggle anywhere in window chrome nodes (Chrome 159 uses AXCheckBox AXToggleButton)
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
            let panelNodes = collectChromeNodes(in: container, maxDepth: 8, maxNodes: 250)
            let containerFrame = axFrame(container)
            var closeCandidates: [(AXNodeInfo, CGFloat)] = []

            for (info, _) in panelNodes {
                let label = info.primaryLabel
                let lower = normalizeText(label)

                if info.role == "AXButton" {
                    if closeButton == nil {
                        if closePanelExactKeywords.contains(where: { lower.contains($0) }) {
                            closeButton = info.element
                        } else if genericCloseLabels.contains(lower) {
                            let yDist = abs((info.frame?.minY ?? 0) - (containerFrame?.minY ?? 0))
                            if yDist < 90 {
                                closeCandidates.append((info, info.frame?.maxX ?? 0))
                            }
                        }
                    }
                }

                if panelTitle == nil && (info.role == "AXStaticText" || info.role == "AXHeading" || info.role == "AXPopUpButton" || info.role == "AXComboBox") {
                    if !label.isEmpty && !isGenericSidePanelLabel(lower) {
                        if let cf = containerFrame, let nf = info.frame {
                            if nf.minY - cf.minY < 80 {
                                panelTitle = label
                            }
                        } else {
                            panelTitle = label
                        }
                    }
                }
            }

            if closeButton == nil, let rightMost = closeCandidates.max(by: { $0.1 < $1.1 }) {
                closeButton = rightMost.0.element
            }
        }

        let toolbarButtons = collectToolbarButtons(in: window, allNodes: nodes)
        let matchedToolbar = matchToolbarButton(buttons: toolbarButtons, panelTitle: panelTitle)

        let effectiveTitle = panelTitle ?? matchedToolbar?.primaryLabel
        let builtinKind = effectiveTitle.flatMap { classifyBuiltinKind(title: $0) }

        return DetectedPanel(
            container: sidePanelContainer,
            resizeHandle: resizeHandle,
            closeButton: closeButton,
            saved: SavedPanel(
                isOpen: true,
                title: effectiveTitle,
                toolbarButtonName: matchedToolbar?.title.isEmpty == false ? matchedToolbar?.title : matchedToolbar?.primaryLabel,
                toolbarButtonDescription: matchedToolbar?.description.isEmpty == false ? matchedToolbar?.description : matchedToolbar?.help,
                isPinned: isPinned,
                builtinKind: builtinKind
            )
        )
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

    private func findEnclosingSidePanelContainer(from element: AXUIElement, windowFrame: CGRect?) -> AXUIElement? {
        var current: AXUIElement? = element
        var best: AXUIElement?
        var depth = 0

        while let el = current, depth < 8 {
            let info = axNodeInfo(el)
            if info.role == "AXWindow" { break }
            if let frame = info.frame {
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
        let nodes = allNodes ?? collectChromeNodes(in: window, maxDepth: 12, maxNodes: 1000)

        var toolbarButtons: [AXNodeInfo] = []
        for (info, _) in nodes where info.role == "AXToolbar" {
            let subNodes = collectChromeNodes(in: info.element, maxDepth: 8, maxNodes: 300)
            for (sub, _) in subNodes {
                if sub.role == "AXButton"
                    || sub.role == "AXPopUpButton"
                    || sub.role == "AXMenuButton"
                    || (sub.role == "AXCheckBox" && sub.subrole == "AXToggleButton") {
                    toolbarButtons.append(sub)
                }
            }
        }
        if !toolbarButtons.isEmpty {
            return toolbarButtons
        }

        let winTop = axFrame(window)?.minY ?? 0
        return nodes.compactMap { info, _ in
            guard info.role == "AXButton" || info.role == "AXMenuButton" || info.role == "AXPopUpButton" else { return nil }
            if let f = info.frame, (f.minY - winTop) <= 120 {
                return info
            }
            return nil
        }
    }

    private func firstLineNormalized(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return normalizeText(first)
    }

    private func isTransientCloseButton(_ btn: AXNodeInfo) -> Bool {
        let lower = firstLineNormalized(btn.primaryLabel)
        return closePanelExactKeywords.contains { lower.contains($0) } || genericCloseLabels.contains(lower)
    }

    private func matchToolbarButton(buttons: [AXNodeInfo], panelTitle: String?) -> AXNodeInfo? {
        let normTitle = panelTitle.map { normalizeText($0) } ?? ""
        let usable = buttons.filter { !isNavigationButton($0) && !isTransientCloseButton($0) }

        if !normTitle.isEmpty {
            if let exactPressed = usable.first(where: { btn in
                isButtonPressedOrSelected(btn.element) && buttonMatchesTitle(btn, normTitle: normTitle)
            }) {
                return exactPressed
            }
        }

        if !normTitle.isEmpty {
            if let matched = usable.first(where: { buttonMatchesTitle($0, normTitle: normTitle) }) {
                return matched
            }
        }

        if let pressedSidePanel = usable.first(where: { btn in
            isButtonPressedOrSelected(btn.element)
        }) {
            return pressedSidePanel
        }

        if let genericBtn = usable.first(where: { btn in
            let text = "\(btn.title) \(btn.description) \(btn.help)".lowercased()
            return genericOpenSidePanelLabels.contains { text.contains($0) }
        }) {
            return genericBtn
        }

        return nil
    }

    private func buttonMatchesTitle(_ btn: AXNodeInfo, normTitle: String) -> Bool {
        let fields = [btn.title, btn.description, btn.help]
            .map { firstLineNormalized($0) }
            .filter { !$0.isEmpty }
        for f in fields {
            if f == normTitle || f.contains(normTitle) || normTitle.contains(f) {
                if isNavigationButton(btn) || isTransientCloseButton(btn) { continue }
                return true
            }
        }
        return false
    }

    private func isNavigationButton(_ btn: AXNodeInfo) -> Bool {
        let lower = normalizeText(btn.primaryLabel)
        let navLabels = [
            "back", "forward", "reload", "home", "close", "minimize", "zoom",
            "chrome", "extensions", "profile", "more", "customize and control google chrome",
            "返回", "前进", "重新加载", "主页", "关闭", "最小化", "缩放",
            "扩展程序", "扩展程序菜单", "自定义及控制 google chrome"
        ]
        return navLabels.contains(lower)
    }

    func dumpWindowChromeNodes(in window: AXUIElement) -> [[String: Any]] {
        let nodes = collectChromeNodes(in: window, maxDepth: 14, maxNodes: 800)
        return nodes.compactMap { info, _ in
            let interesting = !info.title.isEmpty || !info.description.isEmpty || !info.help.isEmpty
                || !info.identifier.isEmpty || info.role == "AXButton" || info.role == "AXToolbar"
                || info.role == "AXSplitter" || info.role == "AXPopUpButton" || info.role == "AXMenuButton"
            guard interesting else { return nil }
            var dict: [String: Any] = ["role": info.role]
            if !info.subrole.isEmpty { dict["subrole"] = info.subrole }
            if !info.roleDescription.isEmpty { dict["roleDesc"] = info.roleDescription }
            if !info.title.isEmpty { dict["title"] = info.title }
            if !info.description.isEmpty { dict["desc"] = info.description }
            if !info.help.isEmpty { dict["help"] = info.help }
            if !info.identifier.isEmpty { dict["id"] = info.identifier }
            if let f = info.frame {
                dict["frame"] = [Int(f.origin.x), Int(f.origin.y), Int(f.size.width), Int(f.size.height)]
            }
            if info.role == "AXButton" || info.role == "AXMenuButton" {
                dict["pressed"] = isButtonPressedOrSelected(info.element)
            }
            return dict
        }
    }

    // MARK: - Keyboard Shortcut Dispatch (Silent, Highest Priority)

    private static let codeToKeyCode: [String: CGKeyCode] = [
        "KeyA": 0x00, "KeyS": 0x01, "KeyD": 0x02, "KeyF": 0x03, "KeyH": 0x04,
        "KeyG": 0x05, "KeyZ": 0x06, "KeyX": 0x07, "KeyC": 0x08, "KeyV": 0x09,
        "KeyB": 0x0B, "KeyQ": 0x0C, "KeyW": 0x0D, "KeyE": 0x0E, "KeyR": 0x0F,
        "KeyY": 0x10, "KeyT": 0x11, "Digit1": 0x12, "Digit2": 0x13, "Digit3": 0x14,
        "Digit4": 0x15, "Digit6": 0x16, "Digit5": 0x17, "Equal": 0x18, "Digit9": 0x19,
        "Digit7": 0x1A, "Minus": 0x1B, "Digit8": 0x1C, "Digit0": 0x1D, "BracketRight": 0x1E,
        "KeyO": 0x1F, "KeyU": 0x20, "BracketLeft": 0x21, "KeyI": 0x22, "KeyP": 0x23,
        "Enter": 0x24, "KeyL": 0x25, "KeyJ": 0x26, "Quote": 0x27, "KeyK": 0x28,
        "Semicolon": 0x29, "Backslash": 0x2A, "Comma": 0x2B, "Slash": 0x2C, "KeyN": 0x2D,
        "KeyM": 0x2E, "Period": 0x2F, "Tab": 0x30, "Space": 0x31, "Backquote": 0x32,
        "Backspace": 0x33, "Escape": 0x35,
        "F1": 0x7A, "F2": 0x78, "F3": 0x63, "F4": 0x76, "F5": 0x60, "F6": 0x61,
        "F7": 0x62, "F8": 0x64, "F9": 0x65, "F10": 0x6D, "F11": 0x67, "F12": 0x6F,
        "ArrowLeft": 0x7B, "ArrowRight": 0x7C, "ArrowDown": 0x7D, "ArrowUp": 0x7E
    ]

    func findMatchingShortcut(panel: SavedPanel, rules: [ShortcutRule]?) -> ShortcutSpec? {
        guard let rules, !rules.isEmpty else { return nil }
        let fields = [panel.title, panel.toolbarButtonName, panel.toolbarButtonDescription]
            .compactMap { $0 }
            .map { normalizeText($0) }
            .filter { !$0.isEmpty }
        guard !fields.isEmpty else { return nil }

        for rule in rules {
            let normMatch = normalizeText(rule.match)
            if normMatch.isEmpty { continue }
            if fields.contains(where: { $0 == normMatch || $0.contains(normMatch) || normMatch.contains($0) }) {
                return rule.shortcut
            }
        }
        return nil
    }

    func sendShortcut(_ shortcut: ShortcutSpec, toBrowserPid pid: pid_t) -> Bool {
        guard let keyCode = Self.codeToKeyCode[shortcut.code],
              let source = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return false
        }

        var flags: CGEventFlags = []
        if shortcut.meta == true { flags.insert(.maskCommand) }
        if shortcut.ctrl == true { flags.insert(.maskControl) }
        if shortcut.alt == true { flags.insert(.maskAlternate) }
        if shortcut.shift == true { flags.insert(.maskShift) }

        keyDown.flags = flags
        keyUp.flags = flags

        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        keyDown.timestamp = now
        keyUp.timestamp = now + 2_000_000

        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }

    func browserPid(for app: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    func closeSidePanel(in window: AXUIElement, app: AXUIElement, detected: DetectedPanel, shortcut: ShortcutSpec? = nil) -> Bool {
        // Priority 1: Silent user-configured shortcut
        if let shortcut, let pid = browserPid(for: app) {
            if sendShortcut(shortcut, toBrowserPid: pid),
               waitForSidePanelState(in: window, expectedOpen: false, timeoutMs: 220) {
                return true
            }
        }

        // Priority 2: Direct side panel close button (silent, no menu flash)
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

    func reopenSidePanel(app: AXUIElement, hint: WindowHint?, savedPanel: SavedPanel?, shortcut: ShortcutSpec? = nil) -> (reopened: Bool, reason: String) {
        guard let window = findTargetWindow(app: app, hint: hint) else {
            return (false, "window_not_found")
        }

        if isSidePanelOpenFast(in: window) {
            return (false, "already_open")
        }

        // Priority 1: Silent user-configured shortcut (zero UI flash, fastest)
        if let shortcut, let pid = browserPid(for: app) {
            // Brief retry loop in case Chrome is still finishing fullscreen exit transition
            for attempt in 0..<3 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.12) }
                let curWin = findTargetWindow(app: app, hint: hint) ?? window
                if isSidePanelOpenFast(in: curWin) {
                    return (true, "reopened_via_shortcut")
                }
                if sendShortcut(shortcut, toBrowserPid: pid),
                   waitForSidePanelState(in: curWin, expectedOpen: true, timeoutMs: 300) {
                    return (true, "reopened_via_shortcut")
                }
            }
        }

        // Wait briefly only until the toolbar becomes available after fullscreen exit
        var currentWindow = window
        var buttons: [AXNodeInfo] = []
        for _ in 0..<12 {
            currentWindow = findTargetWindow(app: app, hint: hint) ?? window
            if isSidePanelOpenFast(in: currentWindow) {
                return (false, "already_open")
            }
            buttons = collectToolbarButtons(in: currentWindow)
            if !buttons.isEmpty {
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        // Priority 2: Pinned or directly matched toolbar button (silent, no popup flash)
        if let saved = savedPanel,
           let btn = findBestRestoreToolbarButton(buttons: buttons, saved: saved) {
            _ = axPress(btn.element)
            if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 600) {
                return (true, "reopened_via_toolbar")
            }
        }

        // Priority 3: Chrome built-in menu bar items
        if let kind = savedPanel?.builtinKind {
            if reopenViaMenuBar(app: app, builtinKind: kind) {
                if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 700) {
                    return (true, "reopened_via_menubar")
                }
            }
        }

        // Priority 4: Unpinned extension via Extensions toolbar menu (fallback, with scroll-to-visible)
        if let title = savedPanel?.title, !title.isEmpty {
            if reopenViaExtensionsMenu(app: app, window: currentWindow, toolbarButtons: buttons, extensionTitle: title) {
                if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 700) {
                    return (true, "reopened_via_extensions_menu")
                }
            }
        }

        // Priority 5: Generic "Show side panel" button if present
        if let genericBtn = buttons.first(where: { btn in
            let text = "\(btn.title) \(btn.description) \(btn.help)".lowercased()
            return genericOpenSidePanelLabels.contains { text.contains($0) }
        }) {
            _ = axPress(genericBtn.element)
            if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 600) {
                return (true, "reopened_via_generic_button")
            }
        }

        return (false, "restore_target_not_found")
    }

    private func buttonMatchesSaved(_ btn: AXNodeInfo, saved: SavedPanel, preferredName: String? = nil) -> Bool {
        if isNavigationButton(btn) { return false }
        let candidates = [preferredName, saved.toolbarButtonName, saved.toolbarButtonDescription, saved.title]
            .compactMap { $0 }
            .map { normalizeText($0) }
            .filter { !$0.isEmpty }

        let fields = [btn.title, btn.description, btn.help]
            .map { normalizeText($0) }
            .filter { !$0.isEmpty }

        for c in candidates {
            for f in fields {
                if f == c || f.contains(c) || c.contains(f) {
                    return true
                }
            }
        }
        return false
    }

    private func findBestRestoreToolbarButton(buttons: [AXNodeInfo], saved: SavedPanel) -> AXNodeInfo? {
        if let name = saved.toolbarButtonName, !name.isEmpty {
            let norm = normalizeText(name)
            if let exact = buttons.first(where: {
                !isNavigationButton($0) && (normalizeText($0.title) == norm || normalizeText($0.description) == norm)
            }) {
                return exact
            }
        }
        if let desc = saved.toolbarButtonDescription, !desc.isEmpty {
            let norm = normalizeText(desc)
            if let exactDesc = buttons.first(where: {
                !isNavigationButton($0) && (normalizeText($0.description) == norm || normalizeText($0.help) == norm)
            }) {
                return exactDesc
            }
        }
        if let match = buttons.first(where: { buttonMatchesSaved($0, saved: saved) }) {
            return match
        }
        return nil
    }

    private func reopenViaMenuBar(app: AXUIElement, builtinKind: String) -> Bool {
        guard let menuBarRef = axCopyAttribute(app, kAXMenuBarAttribute) else { return false }
        let menuBar = menuBarRef as! AXUIElement

        let menuTargets: [(topMenus: [String], itemKeywords: [String])]
        switch builtinKind {
        case "bookmarks":
            menuTargets = [(["bookmarks", "书签", "書籤"], ["show bookmarks in side panel", "在侧边栏中显示书签", "show all bookmarks", "显示所有书签"])]
        case "reading_list":
            menuTargets = [(["bookmarks", "书签", "書籤"], ["reading list", "阅读清单", "閱讀清單"])]
        case "reading_mode":
            menuTargets = [(["view", "查看", "顯示方式"], ["reading mode", "阅读模式", "閱讀模式"])]
        case "history":
            menuTargets = [(["history", "历史记录", "歷史記錄"], ["show history in side panel", "在侧边栏中显示历史记录"])]
        default:
            return false
        }

        let topItems = axChildren(menuBar)
        for target in menuTargets {
            for topItem in topItems {
                let topTitle = normalizeText(axString(topItem, kAXTitleAttribute))
                guard target.topMenus.contains(where: { topTitle.contains($0) }) else { continue }
                let subNodes = collectChromeNodes(in: topItem, maxDepth: 4, maxNodes: 120)
                for (node, _) in subNodes where node.role == "AXMenuItem" {
                    let itemTitle = normalizeText(node.title)
                    if target.itemKeywords.contains(where: { itemTitle.contains($0) }) {
                        if axPress(node.element) {
                            return true
                        }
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
            let text = "\(btn.title) \(btn.description) \(btn.help)".lowercased()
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
            let searchOrder: [AXUIElement]
            if windows.count > existingCount {
                searchOrder = windows.filter { !CFEqual($0, window) } + [window]
            } else {
                searchOrder = windows
            }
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
                    // Scroll into view first for items below the visible fold of the Extensions dropdown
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

// MARK: - Fullscreen User-Toggle Monitor

final class SessionMonitor {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.autosidepanel.monitor", qos: .utility)
    private var activeSessions: [String: Bool] = [:]
    private var timers: [String: DispatchSourceTimer] = [:]

    func start(
        sessionId: String,
        preferredPid: pid_t?,
        windowHint: WindowHint?,
        controller: ChromeController,
        messenger: FramedMessenger
    ) {
        stop(sessionId: sessionId)

        lock.lock()
        activeSessions[sessionId] = false
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.isActive(sessionId: sessionId) else {
                self.stop(sessionId: sessionId)
                return
            }

            guard controller.checkAccessibility(),
                  let app = controller.findBrowserAppElement(preferredPid: preferredPid),
                  let window = controller.findTargetWindow(app: app, hint: windowHint)
            else {
                return
            }

            if controller.isSidePanelOpenFast(in: window) {
                self.markUserToggled(sessionId: sessionId)
                self.stopTimerOnly(sessionId: sessionId)
                messenger.sendJSON([
                    "event": "user_toggled_during_fullscreen",
                    "sessionId": sessionId,
                    "windowId": windowHint?.windowId ?? -1
                ])
            }
        }

        lock.lock()
        timers[sessionId] = timer
        lock.unlock()
        timer.resume()
    }

    func didUserToggle(sessionId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeSessions[sessionId] == true
    }

    func stop(sessionId: String) {
        lock.lock()
        let timer = timers.removeValue(forKey: sessionId)
        activeSessions.removeValue(forKey: sessionId)
        lock.unlock()
        timer?.cancel()
    }

    func stopAll() {
        lock.lock()
        let allTimers = Array(timers.values)
        timers.removeAll()
        activeSessions.removeAll()
        lock.unlock()
        allTimers.forEach { $0.cancel() }
    }

    private func stopTimerOnly(sessionId: String) {
        lock.lock()
        let timer = timers.removeValue(forKey: sessionId)
        lock.unlock()
        timer?.cancel()
    }

    private func isActive(sessionId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeSessions[sessionId] == false
    }

    private func markUserToggled(sessionId: String) {
        lock.lock()
        if activeSessions[sessionId] != nil {
            activeSessions[sessionId] = true
        }
        lock.unlock()
    }
}

// MARK: - Socket Server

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

func encodeToDict<T: Encodable>(_ value: T) -> [String: Any]? {
    guard let data = try? JSONEncoder().encode(value),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
        return nil
    }
    return obj
}

final class HelperSocketServer {
    private let socketPath: String
    private let controller: ChromeController
    private let onRequestPermission: (() -> Void)?
    private var serverFD: Int32 = -1
    private let listenQueue = DispatchQueue(label: "com.autosidepanel.socket.listen", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.autosidepanel.socket.client", attributes: .concurrent)

    init(socketPath: String, controller: ChromeController, onRequestPermission: (() -> Void)? = nil) {
        self.socketPath = socketPath
        self.controller = controller
        self.onRequestPermission = onRequestPermission
    }

    func start() -> Bool {
        guard let fd = createServerSocket(path: socketPath) else {
            return false
        }
        serverFD = fd

        listenQueue.async { [weak self] in
            guard let self else { return }
            while true {
                let clientFD = Darwin.accept(fd, nil, nil)
                if clientFD < 0 {
                    if errno == EINTR { continue }
                    break
                }
                var noSigPipe: Int32 = 1
                setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

                self.clientQueue.async { [weak self] in
                    defer { Darwin.close(clientFD) }
                    guard let self else { return }
                    let messenger = FramedMessenger(readFD: clientFD, writeFD: clientFD)
                    self.serveConnection(messenger: messenger)
                }
            }
        }
        return true
    }

    func stop() {
        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        Darwin.unlink(socketPath)
    }

    private func serveConnection(messenger: FramedMessenger) {
        let monitor = SessionMonitor()
        defer { monitor.stopAll() }

        let decoder = JSONDecoder()
        var clientBrowserPid: pid_t? = nil

        while let data = messenger.readFrame() {
            guard let msg = try? decoder.decode(IncomingMessage.self, from: data) else {
                messenger.sendJSON([
                    "ok": false,
                    "platform": "macos",
                    "error": "invalid_json"
                ])
                continue
            }

            if msg.action == "_register_bridge" {
                if let pid = msg.browserPid, pid > 1 {
                    clientBrowserPid = pid
                }
                continue
            }

            let requestId = msg.requestId ?? ""

            switch msg.action {
            case "ping":
                let trusted = controller.checkAccessibility()
                var panelDict: [String: Any] = ["isOpen": false]
                if trusted,
                   let app = controller.findBrowserAppElement(preferredPid: clientBrowserPid),
                   let window = controller.findTargetWindow(app: app, hint: msg.window) {
                    let detected = controller.inspectSidePanel(in: window)
                    if let encoded = encodeToDict(detected.saved) {
                        panelDict = encoded
                    }
                }
                messenger.sendJSON([
                    "requestId": requestId,
                    "ok": true,
                    "platform": "macos",
                    "version": "1.2.0",
                    "accessibilityGranted": trusted,
                    "panel": panelDict
                ])

            case "request_permission":
                onRequestPermission?()
                let granted = controller.requestAccessibilityPromptAndOpenSettings()
                messenger.sendJSON([
                    "requestId": requestId,
                    "ok": true,
                    "platform": "macos",
                    "accessibilityGranted": granted
                ])

            case "dump_ax":
                let trusted = controller.checkAccessibility()
                var items: [[String: Any]] = []
                if trusted,
                   let app = controller.findBrowserAppElement(preferredPid: clientBrowserPid),
                   let window = controller.findTargetWindow(app: app, hint: msg.window) {
                    items = controller.dumpWindowChromeNodes(in: window)
                }
                messenger.sendJSON([
                    "requestId": requestId,
                    "ok": true,
                    "accessibilityGranted": trusted,
                    "count": items.count,
                    "nodes": items
                ])

            case "enter_fullscreen":
                let trusted = controller.checkAccessibility()
                logEvent("enter_fullscreen trusted=\(trusted) tabTitle=\(msg.window?.tabTitle ?? "")")
                guard trusted else {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": false,
                        "platform": "macos",
                        "accessibilityGranted": false,
                        "wasOpen": false,
                        "closed": false,
                        "error": "accessibility_not_granted"
                    ])
                    continue
                }

                guard let app = controller.findBrowserAppElement(preferredPid: clientBrowserPid),
                      let window = controller.findTargetWindow(app: app, hint: msg.window)
                else {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": false,
                        "platform": "macos",
                        "accessibilityGranted": true,
                        "wasOpen": false,
                        "closed": false,
                        "error": "window_not_found"
                    ])
                    continue
                }

                let detected = controller.inspectSidePanel(in: window)
                logEvent("inspect isOpen=\(detected.saved.isOpen) title=\(detected.saved.title ?? "nil") closeBtn=\(detected.closeButton != nil) toolbarBtn=\(detected.saved.toolbarButtonName ?? "nil")")
                if !detected.saved.isOpen {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": true,
                        "platform": "macos",
                        "accessibilityGranted": true,
                        "wasOpen": false,
                        "closed": false
                    ])
                    continue
                }

                let matchedShortcut = msg.shortcut ?? controller.findMatchingShortcut(panel: detected.saved, rules: msg.shortcutRules)
                let closed = controller.closeSidePanel(in: window, app: app, detected: detected, shortcut: matchedShortcut)
                logEvent("closeSidePanel closed=\(closed) shortcut=\(matchedShortcut?.display ?? "none")")
                if closed, let sessionId = msg.sessionId, !sessionId.isEmpty {
                    monitor.start(
                        sessionId: sessionId,
                        preferredPid: clientBrowserPid,
                        windowHint: msg.window,
                        controller: controller,
                        messenger: messenger
                    )
                }

                var response: [String: Any] = [
                    "requestId": requestId,
                    "ok": true,
                    "platform": "macos",
                    "accessibilityGranted": true,
                    "wasOpen": true,
                    "closed": closed
                ]
                if let savedDict = encodeToDict(detected.saved) {
                    response["savedPanel"] = savedDict
                }
                messenger.sendJSON(response)

            case "exit_fullscreen":
                let trusted = controller.checkAccessibility()
                let sessionId = msg.sessionId ?? ""
                let userToggled = !sessionId.isEmpty && monitor.didUserToggle(sessionId: sessionId)
                if !sessionId.isEmpty {
                    monitor.stop(sessionId: sessionId)
                }

                if !trusted {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": false,
                        "platform": "macos",
                        "accessibilityGranted": false,
                        "reopened": false,
                        "reason": "accessibility_not_granted"
                    ])
                    continue
                }

                if userToggled {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": true,
                        "platform": "macos",
                        "accessibilityGranted": true,
                        "reopened": false,
                        "userToggledDuringFullscreen": true,
                        "reason": "user_toggled"
                    ])
                    continue
                }

                guard msg.shouldReopen == true else {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": true,
                        "platform": "macos",
                        "accessibilityGranted": true,
                        "reopened": false,
                        "reason": "skipped"
                    ])
                    continue
                }

                guard let app = controller.findBrowserAppElement(preferredPid: clientBrowserPid) else {
                    messenger.sendJSON([
                        "requestId": requestId,
                        "ok": false,
                        "platform": "macos",
                        "accessibilityGranted": true,
                        "reopened": false,
                        "reason": "browser_not_found"
                    ])
                    continue
                }

                let result = controller.reopenSidePanel(app: app, hint: msg.window, savedPanel: msg.savedPanel, shortcut: msg.shortcut)
                logEvent("exit_fullscreen reopen=\(result.reopened) reason=\(result.reason) shortcut=\(msg.shortcut?.display ?? "none")")
                messenger.sendJSON([
                    "requestId": requestId,
                    "ok": true,
                    "platform": "macos",
                    "accessibilityGranted": true,
                    "reopened": result.reopened,
                    "userToggledDuringFullscreen": false,
                    "reason": result.reason
                ])

            case "stop_monitor":
                let trusted = controller.checkAccessibility()
                if let sessionId = msg.sessionId, !sessionId.isEmpty {
                    monitor.stop(sessionId: sessionId)
                }
                messenger.sendJSON([
                    "requestId": requestId,
                    "ok": true,
                    "platform": "macos",
                    "accessibilityGranted": trusted
                ])

            default:
                messenger.sendJSON([
                    "requestId": requestId,
                    "ok": false,
                    "platform": "macos",
                    "error": "unknown_action"
                ])
            }
        }
    }
}

// MARK: - Browser Manifest Registration

func registerNativeMessagingManifests() {
    guard let bridgeURL = Bundle.main.executableURL?
        .deletingLastPathComponent()
        .appendingPathComponent("native-bridge"),
          FileManager.default.isExecutableFile(atPath: bridgeURL.path)
    else {
        return
    }

    let fm = FileManager.default
    let appSupport = fm.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support", isDirectory: true)

    var targetDirs: [URL] = [
        appSupport.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true)
    ]

    let optionalBrowsers = [
        "Google/Chrome Canary",
        "Chromium",
        "Microsoft Edge",
        "BraveSoftware/Brave-Browser"
    ]
    for rel in optionalBrowsers {
        let root = appSupport.appendingPathComponent(rel, isDirectory: true)
        if fm.fileExists(atPath: root.path) {
            targetDirs.append(root.appendingPathComponent("NativeMessagingHosts", isDirectory: true))
        }
    }

    let manifestObj: [String: Any] = [
        "name": kHostName,
        "description": "Auto Side Panel macOS native messaging bridge",
        "path": bridgeURL.path,
        "type": "stdio",
        "allowed_origins": [
            "chrome-extension://\(kDefaultExtensionId)/"
        ]
    ]

    guard let manifestData = try? JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted]) else {
        return
    }

    for dir in targetDirs {
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(kHostName).json")
        try? manifestData.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Main GUI App (Foreground Session, Menu Bar Resident)

final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let controller: ChromeController
    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let loginCheckbox = NSButton(checkboxWithTitle: "开机自动启动", target: nil, action: nil)
    private let primaryButton = NSButton(title: "", target: nil, action: nil)

    private var refreshTimer: Timer?
    var onStatusChange: ((Bool) -> Void)?

    init(controller: ChromeController) {
        self.controller = controller
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 230),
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
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 22),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            root.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -20)
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 14

        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44)
        ])

        let titleCol = NSStackView()
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 4

        let titleField = NSTextField(labelWithString: "Auto Side Panel")
        titleField.font = NSFont.systemFont(ofSize: 16, weight: .semibold)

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

        header.addArrangedSubview(iconView)
        header.addArrangedSubview(titleCol)

        detailLabel.font = NSFont.systemFont(ofSize: 13)
        detailLabel.textColor = .labelColor
        detailLabel.maximumNumberOfLines = 3
        detailLabel.preferredMaxLayoutWidth = 352

        loginCheckbox.target = self
        loginCheckbox.action = #selector(onToggleLoginItem)
        loginCheckbox.font = NSFont.systemFont(ofSize: 12)

        let actionRow = NSStackView()
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 10
        actionRow.translatesAutoresizingMaskIntoConstraints = false

        primaryButton.bezelStyle = .rounded
        primaryButton.keyEquivalent = "\r"
        primaryButton.target = self
        primaryButton.action = #selector(onPrimaryClick)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        actionRow.addArrangedSubview(loginCheckbox)
        actionRow.addArrangedSubview(spacer)
        actionRow.addArrangedSubview(primaryButton)

        root.addArrangedSubview(header)
        root.addArrangedSubview(detailLabel)
        root.addArrangedSubview(actionRow)

        NSLayoutConstraint.activate([
            actionRow.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
    }

    private func startPolling() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshState()
        }
    }

    func refreshState() {
        let trusted = controller.checkAccessibility()

        if #available(macOS 13.0, *) {
            loginCheckbox.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            loginCheckbox.isHidden = false
        } else {
            loginCheckbox.isHidden = true
        }

        if trusted {
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "运行正常"
            detailLabel.stringValue = "本地助手运行中，关闭窗口后会在顶部菜单栏继续运行。"
            primaryButton.title = "隐藏窗口"
        } else {
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = "需要辅助功能权限"
            if #available(macOS 27.3, *) {
                detailLabel.stringValue = "点击下方按钮前往「辅助功能」，点左下角「+」添加 Auto Side Panel，然后点「选取 App」选中 Google Chrome。"
            } else {
                detailLabel.stringValue = "点击下方按钮前往系统设置，在「辅助功能」中开启 Auto Side Panel。"
            }
            primaryButton.title = "开启辅助功能权限"
        }

        onStatusChange?(trusted)
    }

    @objc private func onPrimaryClick() {
        if controller.checkAccessibility() {
            window?.close()
        } else {
            _ = controller.requestAccessibilityPromptAndOpenSettings()
            refreshState()
        }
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

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let startInBackground: Bool
    private let controller = ChromeController()
    private var socketServer: HelperSocketServer?
    private var windowController: MainWindowController?
    private var statusItem: NSStatusItem?
    private let statusMenuItem = NSMenuItem(title: "状态：检测中…", action: nil, keyEquivalent: "")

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

        registerNativeMessagingManifests()

        let server = HelperSocketServer(
            socketPath: helperSocketPath(),
            controller: controller,
            onRequestPermission: { [weak self] in
                DispatchQueue.main.async {
                    self?.showMainWindow()
                }
            }
        )
        _ = server.start()
        socketServer = server

        setupStatusBar()

        let wc = MainWindowController(controller: controller)
        wc.onStatusChange = { [weak self] trusted in
            self?.statusMenuItem.title = trusted ? "状态：运行正常" : "状态：需要辅助功能权限"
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
        socketServer?.stop()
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
        menu.addItem(NSMenuItem.separator())

        let openItem = NSMenuItem(title: "打开 Auto Side Panel", action: #selector(onOpenWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "退出", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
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

// MARK: - Main Entry

signal(SIGPIPE, SIG_IGN)
let cliArgs = Array(CommandLine.arguments.dropFirst())

if cliArgs.first == "--daemon" {
    // Headless socket server mode for automated protocol tests
    var socketPath = helperSocketPath()
    if let idx = cliArgs.firstIndex(of: "--socket"), idx + 1 < cliArgs.count {
        socketPath = cliArgs[idx + 1]
    }
    let server = HelperSocketServer(socketPath: socketPath, controller: ChromeController())
    guard server.start() else {
        fputs("ERROR: Failed to bind socket at \(socketPath)\n", stderr)
        exit(1)
    }
    dispatchMain()
} else {
    let startInBackground = cliArgs.contains("--background")
    let app = NSApplication.shared
    let delegate = AppDelegate(startInBackground: startInBackground)
    app.delegate = delegate
    app.run()
}
