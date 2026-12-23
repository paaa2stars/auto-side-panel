import ApplicationServices
import Cocoa
import Foundation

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
}

// MARK: - Native Messaging Framing

final class NativeMessenger {
    private let writeLock = NSLock()

    func readMessage() -> Data? {
        var lengthBytes = [UInt8](repeating: 0, count: 4)
        let headerRead = readExact(into: &lengthBytes, count: 4)
        if !headerRead {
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
        guard readExact(into: &payload, count: Int(length)) else {
            return nil
        }
        return Data(payload)
    }

    func sendJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
            return
        }
        var length = UInt32(data.count).littleEndian
        let header = Data(bytes: &length, count: 4)

        writeLock.lock()
        defer { writeLock.unlock() }
        FileHandle.standardOutput.write(header)
        FileHandle.standardOutput.write(data)
    }

    private func readExact(into buffer: inout [UInt8], count: Int) -> Bool {
        var totalRead = 0
        while totalRead < count {
            let n = buffer.withUnsafeMutableBytes { rawPtr -> Int in
                guard let base = rawPtr.baseAddress else { return -1 }
                return Darwin.read(STDIN_FILENO, base.advanced(by: totalRead), count - totalRead)
            }
            if n <= 0 {
                return false
            }
            totalRead += n
        }
        return true
    }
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
    private let browserBundleIdentifiers: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "org.chromium.Chromium",
        "com.microsoft.edgemac",
        "com.brave.Browser"
    ]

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

    // Locate the parent browser PID when launched via Chrome Native Messaging,
    // falling back to running Chromium-based applications.
    func findBrowserAppElement() -> AXUIElement? {
        if let parentBrowserPid = findBrowserPidInParentChain() {
            return AXUIElementCreateApplication(parentBrowserPid)
        }

        let running = NSWorkspace.shared.runningApplications
        if let front = running.first(where: { app in
            app.isActive && app.bundleIdentifier.map { browserBundleIdentifiers.contains($0) } == true
        }) {
            return AXUIElementCreateApplication(front.processIdentifier)
        }

        if let chrome = running.first(where: { $0.bundleIdentifier == "com.google.Chrome" }) {
            return AXUIElementCreateApplication(chrome.processIdentifier)
        }

        if let anyBrowser = running.first(where: { app in
            app.bundleIdentifier.map { browserBundleIdentifiers.contains($0) } == true
        }) {
            return AXUIElementCreateApplication(anyBrowser.processIdentifier)
        }

        return nil
    }

    private func findBrowserPidInParentChain() -> pid_t? {
        var pid = getppid()
        var steps = 0
        while pid > 1 && steps < 8 {
            if let app = NSRunningApplication(processIdentifier: pid),
               let bundleId = app.bundleIdentifier,
               browserBundleIdentifiers.contains(bundleId) {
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

    // Collect browser Chrome UI nodes while skipping AXWebArea subtrees for speed and precision.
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
        if lower.contains("bookmark") || lower.contains("书签") || lower.contains("書籤") {
            return "bookmarks"
        }
        if lower.contains("reading list") || lower.contains("阅读清单") || lower.contains("閱讀清單") {
            return "reading_list"
        }
        if lower.contains("reading mode") || lower.contains("阅读模式") || lower.contains("閱讀模式") {
            return "reading_mode"
        }
        if lower.contains("history") || lower.contains("历史记录") || lower.contains("歷史記錄") {
            return "history"
        }
        if lower.contains("gemini") {
            return "gemini"
        }
        if lower.contains("google lens") || lower.contains("智能镜头") || lower.contains("智慧鏡頭") {
            return "lens"
        }
        if lower.contains("google search") || lower.contains("google 搜索") || lower.contains("google 搜尋") {
            return "google_search"
        }
        if lower.contains("customize chrome") || lower.contains("自定义 chrome") {
            return "customize_chrome"
        }
        if lower.contains("other devices") || lower.contains("其他设备") {
            return "other_devices"
        }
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

        // If we found an explicit close button or resize handle, walk up to find a reasonable container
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

                // Header title detection: text or combobox near top of side panel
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

        // First look inside explicit AXToolbar nodes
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

        // Fallback: buttons near the top of the window (top 110px)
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

        // 1. Pressed/selected button matching title
        if !normTitle.isEmpty {
            if let exactPressed = buttons.first(where: { btn in
                isButtonPressedOrSelected(btn.element) && buttonMatchesTitle(btn, normTitle: normTitle)
            }) {
                return exactPressed
            }
        }

        // 2. Any button matching panel title
        if !normTitle.isEmpty {
            if let matched = buttons.first(where: { buttonMatchesTitle($0, normTitle: normTitle) }) {
                return matched
            }
        }

        // 3. Any pressed button that looks like a side panel toggle
        if let pressedSidePanel = buttons.first(where: { btn in
            isButtonPressedOrSelected(btn.element) && !isNavigationButton(btn)
        }) {
            return pressedSidePanel
        }

        // 4. Generic "Show side panel" button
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
                // Avoid matching generic navigation/extensions menu buttons by accident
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

        // Fallback: click matched toolbar button to toggle closed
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
        // Wait for macOS fullscreen exit transition so toolbar becomes interactive again
        Thread.sleep(forTimeInterval: 0.32)

        guard let window = findTargetWindow(app: app, hint: hint) else {
            return (false, "window_not_found")
        }

        if inspectSidePanel(in: window).saved.isOpen {
            return (false, "already_open")
        }

        // Retry toolbar lookup while fullscreen exit animation finishes
        for attempt in 0..<6 {
            let currentWindow = findTargetWindow(app: app, hint: hint) ?? window
            if inspectSidePanel(in: currentWindow).saved.isOpen {
                return (false, "already_open")
            }

            let buttons = collectToolbarButtons(in: currentWindow)

            // Strategy 1: Match saved toolbar button name / description / panel title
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

        // Strategy 2: Chrome built-in menu bar items (for unpinned built-in panels)
        if let kind = savedPanel?.builtinKind {
            if reopenViaMenuBar(app: app, builtinKind: kind) {
                if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 1000) {
                    return (true, "reopened_via_menubar")
                }
            }
        }

        // Strategy 3: Unpinned extension via Extensions toolbar menu
        if let title = savedPanel?.title, !title.isEmpty {
            if reopenViaExtensionsMenu(app: app, window: currentWindow, extensionTitle: title) {
                if waitForSidePanelState(in: currentWindow, expectedOpen: true, timeoutMs: 1000) {
                    return (true, "reopened_via_extensions_menu")
                }
            }
        }

        // Strategy 4: Generic "Show side panel" button if present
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
    private var activeSessions: [String: Bool] = [:] // sessionId -> userToggled
    private var timers: [String: DispatchSourceTimer] = [:]

    func start(
        sessionId: String,
        windowHint: WindowHint?,
        controller: ChromeController,
        messenger: NativeMessenger
    ) {
        stop(sessionId: sessionId)

        lock.lock()
        activeSessions[sessionId] = false
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        // 500ms grace period after auto-close, then poll every 250ms
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.isActive(sessionId: sessionId) else {
                self.stop(sessionId: sessionId)
                return
            }

            guard controller.checkAccessibility(),
                  let app = controller.findBrowserAppElement(),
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

// MARK: - JSON Encoding Helper

func encodeToDict<T: Encodable>(_ value: T) -> [String: Any]? {
    guard let data = try? JSONEncoder().encode(value),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
        return nil
    }
    return obj
}

// MARK: - CLI Diagnostic Mode

func runDiagnosticCommand(_ arg: String, controller: ChromeController) -> Int32 {
    let trusted = controller.checkAccessibility()
    if arg == "--check-permission" {
        print("accessibilityGranted=\(trusted)")
        return trusted ? 0 : 2
    }

    guard trusted else {
        fputs("ERROR: Accessibility permission not granted. Enable in System Settings -> Privacy & Security -> Accessibility.\n", stderr)
        return 2
    }

    guard let app = controller.findBrowserAppElement(),
          let window = controller.findTargetWindow(app: app, hint: nil)
    else {
        fputs("ERROR: No running Google Chrome window found.\n", stderr)
        return 1
    }

    let detected = controller.inspectSidePanel(in: window)
    if arg == "--inspect" {
        if let dict = encodeToDict(detected.saved),
           let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]),
           let json = String(data: data, encoding: .utf8) {
            print(json)
        }
        return 0
    }

    if arg == "--close" {
        let closed = controller.closeSidePanel(in: window, detected: detected)
        print("wasOpen=\(detected.saved.isOpen) closed=\(closed)")
        return 0
    }

    return 0
}

// MARK: - Main Entry

let controller = ChromeController()

if CommandLine.arguments.count > 1 {
    let exitCode = runDiagnosticCommand(CommandLine.arguments[1], controller: controller)
    exit(exitCode)
}

let messenger = NativeMessenger()
let monitor = SessionMonitor()
let decoder = JSONDecoder()

while let data = messenger.readMessage() {
    guard let msg = try? decoder.decode(IncomingMessage.self, from: data) else {
        messenger.sendJSON([
            "ok": false,
            "platform": "macos",
            "error": "invalid_json"
        ])
        continue
    }

    let requestId = msg.requestId ?? ""
    let trusted = controller.checkAccessibility()

    switch msg.action {
    case "ping":
        var panelDict: [String: Any] = ["isOpen": false]
        if trusted,
           let app = controller.findBrowserAppElement(),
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
            "version": "1.0.0",
            "accessibilityGranted": trusted,
            "panel": panelDict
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

        guard let app = controller.findBrowserAppElement(),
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

        guard let app = controller.findBrowserAppElement() else {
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
