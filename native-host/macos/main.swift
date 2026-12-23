import ApplicationServices
import Cocoa
import Darwin
import Foundation

// MARK: - Constants & Socket Path

let kAppSupportSubdir = "Library/Application Support/AutoSidePanel"
let kSocketFilename = "helper.sock"
let kLaunchAgentLabel = "com.autosidepanel.helper"

func helperSupportDirectoryURL() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(kAppSupportSubdir, isDirectory: true)
}

func helperSocketPath() -> String {
    helperSupportDirectoryURL().appendingPathComponent(kSocketFilename).path
}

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

struct IncomingMessage: Codable {
    let requestId: String?
    let action: String
    let sessionId: String?
    let shouldReopen: Bool?
    let savedPanel: SavedPanel?
    let window: WindowHint?
    let browserPid: Int32?
}

// MARK: - Framing Transport (FD-based, works for stdio and Unix sockets)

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
            if n == 0 {
                return false
            }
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
                if n == 0 {
                    return false
                }
                totalWritten += n
            }
            return true
        }
    }
}

// MARK: - Unix Domain Socket Helpers

func connectToDaemonSocket(path: String, retries: Int = 12, retryDelayMs: Int = 100) -> Int32? {
    for attempt in 0..<retries {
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
        let res = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }

        if res == 0 {
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            return fd
        }

        Darwin.close(fd)

        if attempt == 0 {
            // Best-effort nudge launchd in case the LaunchAgent is loaded but not yet running
            kickstartLaunchAgent()
        }

        if attempt + 1 < retries {
            Thread.sleep(forTimeInterval: Double(retryDelayMs) / 1000.0)
        }
    }
    return nil
}

func kickstartLaunchAgent() {
    let uid = getuid()
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    proc.arguments = ["kickstart", "gui/\(uid)/\(kLaunchAgentLabel)"]
    proc.standardOutput = Pipe()
    proc.standardError = Pipe()
    try? proc.run()
    proc.waitUntilExit()
}

func createDaemonServerSocket(path: String) -> Int32? {
    let dir = helperSupportDirectoryURL()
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

// MARK: - Process Tree Helper (No Accessibility / TCC API used)

let kBrowserBundleIdentifiers: Set<String> = [
    "com.google.Chrome",
    "com.google.Chrome.canary",
    "com.google.Chrome.beta",
    "com.google.Chrome.dev",
    "org.chromium.Chromium",
    "com.microsoft.edgemac",
    "com.brave.Browser"
]

func findBrowserPidInParentChain() -> pid_t? {
    var pid = getppid()
    var steps = 0
    while pid > 1 && steps < 8 {
        if let app = NSRunningApplication(processIdentifier: pid),
           let bundleId = app.bundleIdentifier,
           kBrowserBundleIdentifiers.contains(bundleId) {
            return pid
        }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        if sysctl(&mib, 4, &info, &size, nil, 0) != 0 {
            break
        }
        let nextPid = info.kp_eproc.e_ppid
        if nextPid == pid { break }
        pid = nextPid
        steps += 1
    }
    return nil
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

    func requestAccessibilityPrompt() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        return trusted
    }

    func findBrowserAppElement(preferredPid: pid_t? = nil) -> AXUIElement? {
        if let pid = preferredPid, pid > 1,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            return AXUIElementCreateApplication(pid)
        }

        if let parentBrowserPid = findBrowserPidInParentChain() {
            return AXUIElementCreateApplication(parentBrowserPid)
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

    private func collectChromeNodes(in root: AXUIElement, maxDepth: Int = 14, maxNodes: Int = 1200) -> [(AXNodeInfo, AXUIElement?)] {
        var result: [(AXNodeInfo, AXUIElement?)] = []
        var stack: [(AXUIElement, AXUIElement?, Int)] = [(root, nil, 0)]

        while !stack.isEmpty && result.count < maxNodes {
            let (el, parent, depth) = stack.removeLast()
            let info = axNodeInfo(el)
            result.append((info, parent))

            if info.role == "AXWebArea" || depth >= maxDepth {
                continue
            }

            let children = axChildren(el)
            for child in children.reversed() {
                stack.append((child, el, depth + 1))
            }
        }
        return result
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

                    if unpinLabels.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
                        isPinned = true
                    } else if pinLabels.contains(where: { lower == $0 || lower.hasPrefix($0) }) {
                        isPinned = false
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
            if info.role == "AXWindow" {
                break
            }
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
            for (sub, _) in subNodes where sub.role == "AXButton" || sub.role == "AXPopUpButton" || sub.role == "AXMenuButton" {
                toolbarButtons.append(sub)
            }
        }
        if !toolbarButtons.isEmpty {
            return toolbarButtons
        }

        let winTop = axFrame(window)?.minY ?? 0
        return nodes.compactMap { info, _ in
            guard info.role == "AXButton" || info.role == "AXMenuButton" else { return nil }
            if let f = info.frame, (f.minY - winTop) <= 120 {
                return info
            }
            return nil
        }
    }

    private func matchToolbarButton(buttons: [AXNodeInfo], panelTitle: String?) -> AXNodeInfo? {
        let normTitle = panelTitle.map { normalizeText($0) } ?? ""

        if !normTitle.isEmpty {
            if let exactPressed = buttons.first(where: { btn in
                isButtonPressedOrSelected(btn.element) && buttonMatchesTitle(btn, normTitle: normTitle)
            }) {
                return exactPressed
            }
        }

        if !normTitle.isEmpty {
            if let matched = buttons.first(where: { buttonMatchesTitle($0, normTitle: normTitle) }) {
                return matched
            }
        }

        if let pressedSidePanel = buttons.first(where: { btn in
            isButtonPressedOrSelected(btn.element) && !isNavigationButton(btn)
        }) {
            return pressedSidePanel
        }

        if let genericBtn = buttons.first(where: { btn in
            let text = "\(btn.title) \(btn.description) \(btn.help)".lowercased()
            return genericOpenSidePanelLabels.contains { text.contains($0) }
        }) {
            return genericBtn
        }

        return nil
    }

    private func buttonMatchesTitle(_ btn: AXNodeInfo, normTitle: String) -> Bool {
        let fields = [btn.title, btn.description, btn.help].map { normalizeText($0) }.filter { !$0.isEmpty }
        for f in fields {
            if f == normTitle || f.contains(normTitle) || normTitle.contains(f) {
                if isNavigationButton(btn) { continue }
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

    func closeSidePanel(in window: AXUIElement, detected: DetectedPanel) -> Bool {
        if let closeBtn = detected.closeButton {
            _ = axPress(closeBtn)
            if waitForSidePanelState(in: window, expectedOpen: false, timeoutMs: 800) {
                return true
            }
        }

        if let btnName = detected.saved.toolbarButtonName {
            let buttons = collectToolbarButtons(in: window)
            if let btn = buttons.first(where: { buttonMatchesSaved($0, saved: detected.saved, preferredName: btnName) }) {
                _ = axPress(btn.element)
                if waitForSidePanelState(in: window, expectedOpen: false, timeoutMs: 800) {
                    return true
                }
            }
        }

        return !inspectSidePanel(in: window).saved.isOpen
    }

    func reopenSidePanel(app: AXUIElement, hint: WindowHint?, savedPanel: SavedPanel?) -> (reopened: Bool, reason: String) {
        Thread.sleep(forTimeInterval: 0.32)

        guard let window = findTargetWindow(app: app, hint: hint) else {
            return (false, "window_not_found")
        }

        if inspectSidePanel(in: window).saved.isOpen {
            return (false, "already_open")
        }

        for attempt in 0..<6 {
            let currentWindow = findTargetWindow(app: app, hint: hint) ?? window
            if inspectSidePanel(in: currentWindow).saved.isOpen {
                return (false, "already_open")
            }

            let buttons = collectToolbarButtons(in: currentWindow)

            if let saved = savedPanel {
                if let btn = findBestRestoreToolbarButton(buttons: buttons, saved: saved) {
                    _ = axPress(btn.element)
                    if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 900) {
                        return (true, "reopened_via_toolbar")
                    }
                }
            }

            if !buttons.isEmpty && attempt >= 1 {
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }

        let currentWindow = findTargetWindow(app: app, hint: hint) ?? window

        if let kind = savedPanel?.builtinKind {
            if reopenViaMenuBar(app: app, builtinKind: kind) {
                if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 1000) {
                    return (true, "reopened_via_menubar")
                }
            }
        }

        if let title = savedPanel?.title, !title.isEmpty {
            if reopenViaExtensionsMenu(app: app, window: currentWindow, extensionTitle: title) {
                if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 1000) {
                    return (true, "reopened_via_extensions_menu")
                }
            }
        }

        let buttons = collectToolbarButtons(in: currentWindow)
        if let genericBtn = buttons.first(where: { btn in
            let text = "\(btn.title) \(btn.description) \(btn.help)".lowercased()
            return genericOpenSidePanelLabels.contains { text.contains($0) }
        }) {
            _ = axPress(genericBtn.element)
            if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 900) {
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

    private func reopenViaExtensionsMenu(app: AXUIElement, window: AXUIElement, extensionTitle: String) -> Bool {
        let buttons = collectToolbarButtons(in: window)
        guard let extButton = buttons.first(where: { btn in
            let text = "\(btn.title) \(btn.description) \(btn.help)".lowercased()
            return extensionsButtonLabels.contains { text.contains($0) }
        }) else {
            return false
        }

        guard axPress(extButton.element) else { return false }
        Thread.sleep(forTimeInterval: 0.25)

        let normTitle = normalizeText(extensionTitle)
        let windows = (axCopyAttribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [window]
        for win in windows {
            let nodes = collectChromeNodes(in: win, maxDepth: 10, maxNodes: 600)
            if let match = nodes.first(where: { info, _ in
                guard info.role == "AXButton" || info.role == "AXMenuItem" else { return false }
                let text = normalizeText(info.primaryLabel)
                return !text.isEmpty && (text == normTitle || text.contains(normTitle))
            }) {
                return axPress(match.0.element)
            }
        }

        return false
    }

    private func waitForSidePanelState(in window: AXUIElement, expectedOpen: Bool, timeoutMs: Int) -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if inspectSidePanel(in: window).saved.isOpen == expectedOpen {
                return true
            }
            Thread.sleep(forTimeInterval: 0.08)
        }
        return inspectSidePanel(in: window).saved.isOpen == expectedOpen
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

            let detected = controller.inspectSidePanel(in: window)
            if detected.saved.isOpen {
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

// MARK: - Protocol Handler (Runs inside Daemon or Direct Mode)

func encodeToDict<T: Encodable>(_ value: T) -> [String: Any]? {
    guard let data = try? JSONEncoder().encode(value),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
        return nil
    }
    return obj
}

func serveConnection(messenger: FramedMessenger, controller: ChromeController) {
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
        let trusted = controller.checkAccessibility()

        switch msg.action {
        case "ping":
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
                "version": "1.1.0",
                "accessibilityGranted": trusted,
                "panel": panelDict
            ])

        case "request_permission":
            let granted = controller.requestAccessibilityPrompt()
            messenger.sendJSON([
                "requestId": requestId,
                "ok": true,
                "platform": "macos",
                "accessibilityGranted": granted
            ])

        case "enter_fullscreen":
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

            let closed = controller.closeSidePanel(in: window, detected: detected)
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

            let result = controller.reopenSidePanel(app: app, hint: msg.window, savedPanel: msg.savedPanel)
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

// MARK: - Daemon Mode (Owned by launchd, holds independent macOS Accessibility TCC permission)

func runDaemon(socketPath: String) -> Int32 {
    signal(SIGPIPE, SIG_IGN)

    guard let serverFD = createDaemonServerSocket(path: socketPath) else {
        fputs("ERROR: Failed to bind daemon socket at \(socketPath)\n", stderr)
        return 1
    }

    let controller = ChromeController()
    let acceptQueue = DispatchQueue(label: "com.autosidepanel.daemon.accept", attributes: .concurrent)

    while true {
        let clientFD = Darwin.accept(serverFD, nil, nil)
        if clientFD < 0 {
            if errno == EINTR { continue }
            break
        }

        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        acceptQueue.async {
            defer { Darwin.close(clientFD) }
            let messenger = FramedMessenger(readFD: clientFD, writeFD: clientFD)
            serveConnection(messenger: messenger, controller: controller)
        }
    }

    Darwin.close(serverFD)
    Darwin.unlink(socketPath)
    return 0
}

// MARK: - Bridge Mode (Spawned by Chrome Native Messaging, never calls AX* APIs)

func runNativeBridge(socketPath: String) -> Int32 {
    signal(SIGPIPE, SIG_IGN)

    guard let sockFD = connectToDaemonSocket(path: socketPath) else {
        // Respond cleanly to the first Chrome request if daemon isn't running
        let stdio = FramedMessenger(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO)
        if let data = stdio.readFrame(),
           let msg = try? JSONDecoder().decode(IncomingMessage.self, from: data) {
            stdio.sendJSON([
                "requestId": msg.requestId ?? "",
                "ok": false,
                "platform": "macos",
                "accessibilityGranted": false,
                "error": "daemon_not_running"
            ])
        }
        return 1
    }

    defer { Darwin.close(sockFD) }

    let stdio = FramedMessenger(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO)
    let daemon = FramedMessenger(readFD: sockFD, writeFD: sockFD)

    // Register parent browser PID so daemon targets the exact browser process
    if let parentPid = findBrowserPidInParentChain() {
        daemon.sendJSON([
            "action": "_register_bridge",
            "browserPid": Int(parentPid)
        ])
    }

    let done = DispatchGroup()
    done.enter()

    // Daemon -> Chrome stdout
    DispatchQueue.global(qos: .userInitiated).async {
        defer { done.leave() }
        while let frame = daemon.readFrame() {
            if !stdio.sendFrame(frame) {
                break
            }
        }
    }

    // Chrome stdin -> Daemon
    while let frame = stdio.readFrame() {
        if !daemon.sendFrame(frame) {
            break
        }
    }

    Darwin.shutdown(sockFD, SHUT_WR)
    _ = done.wait(timeout: .now() + .seconds(2))
    return 0
}

// MARK: - CLI Diagnostic / Control Commands

func sendSingleCommandToDaemon(socketPath: String, payload: [String: Any]) -> [String: Any]? {
    guard let sockFD = connectToDaemonSocket(path: socketPath, retries: 15, retryDelayMs: 120) else {
        return nil
    }
    defer { Darwin.close(sockFD) }
    let daemon = FramedMessenger(readFD: sockFD, writeFD: sockFD)
    guard daemon.sendJSON(payload),
          let reply = daemon.readFrame(),
          let obj = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
    else {
        return nil
    }
    return obj
}

func runCLICommand(_ args: [String]) -> Int32 {
    let cmd = args[0]
    var customSocket = helperSocketPath()
    if let idx = args.firstIndex(of: "--socket"), idx + 1 < args.count {
        customSocket = args[idx + 1]
    }

    switch cmd {
    case "--daemon":
        return runDaemon(socketPath: customSocket)

    case "--direct":
        let stdio = FramedMessenger(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO)
        serveConnection(messenger: stdio, controller: ChromeController())
        return 0

    case "--request-permission":
        if let res = sendSingleCommandToDaemon(socketPath: customSocket, payload: [
            "requestId": "cli-req",
            "action": "request_permission"
        ]) {
            let granted = (res["accessibilityGranted"] as? Bool) ?? false
            print("accessibilityGranted=\(granted)")
            return granted ? 0 : 2
        }
        fputs("ERROR: Daemon is not running at \(customSocket)\n", stderr)
        return 1

    case "--check-permission":
        if let res = sendSingleCommandToDaemon(socketPath: customSocket, payload: [
            "requestId": "cli-check",
            "action": "ping"
        ]) {
            let granted = (res["accessibilityGranted"] as? Bool) ?? false
            print("accessibilityGranted=\(granted)")
            return granted ? 0 : 2
        }
        let trusted = AXIsProcessTrusted()
        print("accessibilityGranted=\(trusted)")
        return trusted ? 0 : 2

    case "--inspect":
        if let res = sendSingleCommandToDaemon(socketPath: customSocket, payload: [
            "requestId": "cli-inspect",
            "action": "ping"
        ]),
           let data = try? JSONSerialization.data(withJSONObject: res, options: [.prettyPrinted]),
           let json = String(data: data, encoding: .utf8) {
            print(json)
            return 0
        }
        fputs("ERROR: Daemon is not running at \(customSocket)\n", stderr)
        return 1

    default:
        return runNativeBridge(socketPath: customSocket)
    }
}

// MARK: - Main Entry

let cliArgs = Array(CommandLine.arguments.dropFirst())
if cliArgs.isEmpty {
    exit(runNativeBridge(socketPath: helperSocketPath()))
} else if cliArgs[0] == "--socket", cliArgs.count >= 2 {
    exit(runNativeBridge(socketPath: cliArgs[1]))
} else if cliArgs[0].hasPrefix("--") {
    exit(runCLICommand(cliArgs))
} else {
    // Chrome on macOS passes the caller extension origin (chrome-extension://...) as argv[1]
    exit(runNativeBridge(socketPath: helperSocketPath()))
}
