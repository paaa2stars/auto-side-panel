import Cocoa
import Foundation

final class InstallerWindowController: NSWindowController {
    private let hostName = "com.autosidepanel.host"
    private let agentLabel = "com.autosidepanel.helper"
    private let defaultExtId = "gmmdjjeopefcaehplgjldldlbobpljie"

    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let primaryButton = NSButton(title: "", target: nil, action: nil)
    private let secondaryButton = NSButton(title: "", target: nil, action: nil)
    private let uninstallButton = NSButton(title: "卸载", target: nil, action: nil)

    private var installDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AutoSidePanel", isDirectory: true)
    }

    private var installedHelperAppURL: URL {
        installDir.appendingPathComponent("Auto Side Panel Helper.app", isDirectory: true)
    }

    private var installedBinaryURL: URL {
        installedHelperAppURL.appendingPathComponent("Contents/MacOS/auto-side-panel-host")
    }

    private var launchAgentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    }

    private var chromeManifestURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/\(hostName).json")
    }

    private var bundledHelperAppURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Auto Side Panel Helper.app", isDirectory: true)
    }

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 255),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Auto Side Panel 本地助手"
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        setupUI()
        refreshUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 22),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -20)
        ])

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 14

        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 48),
            iconView.heightAnchor.constraint(equalToConstant: 48)
        ])

        let titleCol = NSStackView()
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 4

        let titleField = NSTextField(labelWithString: "Auto Side Panel 本地助手")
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

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(titleCol)

        detailLabel.font = NSFont.systemFont(ofSize: 13)
        detailLabel.textColor = .labelColor
        detailLabel.maximumNumberOfLines = 4
        detailLabel.preferredMaxLayoutWidth = 382

        let actionRow = NSStackView()
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 10
        actionRow.translatesAutoresizingMaskIntoConstraints = false

        primaryButton.bezelStyle = .rounded
        primaryButton.keyEquivalent = "\r"
        primaryButton.target = self
        primaryButton.action = #selector(onPrimaryClick)

        secondaryButton.bezelStyle = .rounded
        secondaryButton.target = self
        secondaryButton.action = #selector(onSecondaryClick)

        uninstallButton.bezelStyle = .rounded
        uninstallButton.target = self
        uninstallButton.action = #selector(onUninstallClick)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        actionRow.addArrangedSubview(uninstallButton)
        actionRow.addArrangedSubview(spacer)
        actionRow.addArrangedSubview(secondaryButton)
        actionRow.addArrangedSubview(primaryButton)

        rootStack.addArrangedSubview(headerRow)
        rootStack.addArrangedSubview(detailLabel)
        rootStack.addArrangedSubview(actionRow)

        NSLayoutConstraint.activate([
            actionRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])
    }

    private func isInstalled() -> Bool {
        FileManager.default.isExecutableFile(atPath: installedBinaryURL.path)
            && FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
            && FileManager.default.fileExists(atPath: chromeManifestURL.path)
    }

    private func refreshUI(customMessage: String? = nil) {
        if isInstalled() {
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "已安装"
            detailLabel.stringValue = customMessage ?? "独立后台服务已就绪。请在系统「辅助功能」列表中开启 Auto Side Panel Helper（无需授权 Chrome），然后回到插件点击「重新检测」。"
            primaryButton.title = "请求辅助功能权限"
            secondaryButton.title = "重新安装"
            secondaryButton.isHidden = false
            uninstallButton.isHidden = false
        } else {
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = "未安装"
            detailLabel.stringValue = customMessage ?? "安装独立本地助手后，Chrome 在视频全屏时会自动收起任意侧边栏，退出全屏后自动恢复（无需授予 Chrome 系统权限）。"
            primaryButton.title = "安装本地助手"
            secondaryButton.isHidden = true
            uninstallButton.isHidden = true
        }
    }

    @objc private func onPrimaryClick() {
        if isInstalled() {
            requestHelperPermission()
        } else {
            performInstall()
        }
    }

    @objc private func onSecondaryClick() {
        performInstall()
    }

    @objc private func onUninstallClick() {
        performUninstall()
    }

    @discardableResult
    private func runProcess(_ executable: String, _ arguments: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    private func requestHelperPermission() {
        let code = runProcess(installedBinaryURL.path, ["--request-permission"])
        if code == 0 {
            refreshUI(customMessage: "辅助功能权限已开启！现在可以回到 Chrome 插件点击「重新检测」。")
        } else {
            refreshUI(customMessage: "已触发系统授权弹窗，请在「辅助功能」列表中开启 Auto Side Panel Helper，然后回到 Chrome 插件点击「重新检测」。")
        }
    }

    private func performInstall() {
        guard let sourceHelperApp = bundledHelperAppURL,
              FileManager.default.fileExists(atPath: sourceHelperApp.path)
        else {
            showAlert(title: "安装包不完整", message: "未找到内置 Auto Side Panel Helper.app，请重新构建安装包。")
            return
        }

        let fm = FileManager.default
        let uid = getuid()
        do {
            _ = runProcess("/bin/launchctl", ["bootout", "gui/\(uid)/\(agentLabel)"])

            try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: installedHelperAppURL.path) {
                try fm.removeItem(at: installedHelperAppURL)
            }
            try fm.copyItem(at: sourceHelperApp, to: installedHelperAppURL)

            try writeLaunchAgentPlist()
            _ = runProcess("/bin/launchctl", ["bootstrap", "gui/\(uid)", launchAgentPlistURL.path])
            _ = runProcess("/bin/launchctl", ["kickstart", "-k", "gui/\(uid)/\(agentLabel)"])

            try writeManifests()

            Thread.sleep(forTimeInterval: 0.35)
            requestHelperPermission()
        } catch {
            showAlert(title: "安装失败", message: error.localizedDescription)
        }
    }

    private func writeLaunchAgentPlist() throws {
        let fm = FileManager.default
        let agentsDir = launchAgentPlistURL.deletingLastPathComponent()
        try fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)

        let plistDict: [String: Any] = [
            "Label": agentLabel,
            "ProgramArguments": [installedBinaryURL.path, "--daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Interactive"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        try data.write(to: launchAgentPlistURL, options: .atomic)
    }

    private func writeManifests() throws {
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
            let browserRoot = appSupport.appendingPathComponent(rel, isDirectory: true)
            if fm.fileExists(atPath: browserRoot.path) {
                targetDirs.append(browserRoot.appendingPathComponent("NativeMessagingHosts", isDirectory: true))
            }
        }

        let manifestObj: [String: Any] = [
            "name": hostName,
            "description": "Auto Side Panel macOS native messaging bridge",
            "path": installedBinaryURL.path,
            "type": "stdio",
            "allowed_origins": [
                "chrome-extension://\(defaultExtId)/"
            ]
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted])

        for dir in targetDirs {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = dir.appendingPathComponent("\(hostName).json")
            try manifestData.write(to: fileURL, options: .atomic)
        }
    }

    private func performUninstall() {
        let fm = FileManager.default
        let uid = getuid()
        _ = runProcess("/bin/launchctl", ["bootout", "gui/\(uid)/\(agentLabel)"])
        try? fm.removeItem(at: launchAgentPlistURL)

        let appSupport = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        let browserDirs = [
            "Google/Chrome/NativeMessagingHosts",
            "Google/Chrome Canary/NativeMessagingHosts",
            "Chromium/NativeMessagingHosts",
            "Microsoft Edge/NativeMessagingHosts",
            "BraveSoftware/Brave-Browser/NativeMessagingHosts"
        ]

        for rel in browserDirs {
            let fileURL = appSupport.appendingPathComponent("\(rel)/\(hostName).json")
            try? fm.removeItem(at: fileURL)
        }
        try? fm.removeItem(at: installDir)

        refreshUI(customMessage: "已卸载本地助手并清理后台服务。")
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        if let win = window {
            alert.beginSheetModal(for: win)
        } else {
            alert.runModal()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: InstallerWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let ctrl = InstallerWindowController()
        controller = ctrl
        ctrl.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
