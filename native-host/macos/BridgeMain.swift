import Cocoa
import Darwin
import Foundation

// Lightweight Chrome Native Messaging <-> Unix Domain Socket bridge.
// Never calls any Accessibility / TCC APIs so permissions stay isolated to Auto Side Panel.app.

let kSocketPath: String = {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AutoSidePanel/helper.sock")
        .path
}()

let kBrowserBundleIdentifiers: Set<String> = [
    "com.google.Chrome",
    "com.google.Chrome.canary",
    "com.google.Chrome.beta",
    "com.google.Chrome.dev",
    "org.chromium.Chromium",
    "com.microsoft.edgemac",
    "com.brave.Browser"
]

final class FramedFD {
    private let readFD: Int32
    private let writeFD: Int32
    private let writeLock = NSLock()

    init(readFD: Int32, writeFD: Int32) {
        self.readFD = readFD
        self.writeFD = writeFD
    }

    func readFrame() -> Data? {
        var lenBytes = [UInt8](repeating: 0, count: 4)
        guard Self.readExact(fd: readFD, into: &lenBytes, count: 4) else { return nil }
        let len = UInt32(lenBytes[0])
            | (UInt32(lenBytes[1]) << 8)
            | (UInt32(lenBytes[2]) << 16)
            | (UInt32(lenBytes[3]) << 24)
        if len == 0 || len > 10 * 1024 * 1024 { return nil }
        var payload = [UInt8](repeating: 0, count: Int(len))
        guard Self.readExact(fd: readFD, into: &payload, count: Int(len)) else { return nil }
        return Data(payload)
    }

    @discardableResult
    func sendFrame(_ data: Data) -> Bool {
        var len = UInt32(data.count).littleEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(data)
        writeLock.lock()
        defer { writeLock.unlock() }
        return Self.writeExact(fd: writeFD, data: frame)
    }

    @discardableResult
    func sendJSON(_ dict: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return false }
        return sendFrame(data)
    }

    private static func readExact(fd: Int32, into buf: inout [UInt8], count: Int) -> Bool {
        var total = 0
        while total < count {
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: total), count - total)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            total += n
        }
        return true
    }

    private static func writeExact(fd: Int32, data: Data) -> Bool {
        var total = 0
        return data.withUnsafeBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            while total < data.count {
                let n = Darwin.write(fd, base.advanced(by: total), data.count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                total += n
            }
            return true
        }
    }
}

func findParentBrowserPid() -> pid_t? {
    var pid = getppid()
    for _ in 0..<8 where pid > 1 {
        if let app = NSRunningApplication(processIdentifier: pid),
           let bid = app.bundleIdentifier,
           kBrowserBundleIdentifiers.contains(bid) {
            return pid
        }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        if sysctl(&mib, 4, &info, &size, nil, 0) != 0 { break }
        let next = info.kp_eproc.e_ppid
        if next == pid { break }
        pid = next
    }
    return nil
}

func launchContainingAppIfPossible() {
    // .../Auto Side Panel.app/Contents/MacOS/native-bridge -> .../Auto Side Panel.app
    let exeURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let appURL = exeURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard appURL.pathExtension == "app" else { return }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    proc.arguments = ["-g", appURL.path, "--args", "--background"]
    proc.standardOutput = Pipe()
    proc.standardError = Pipe()
    try? proc.run()
    proc.waitUntilExit()
}

func connectSocket(path: String, autoLaunch: Bool) -> Int32? {
    let maxAttempts = autoLaunch ? 20 : 3
    for attempt in 0..<maxAttempts {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return nil }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        if bytes.count >= maxLen {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }

        let res = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res == 0 {
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            return fd
        }

        Darwin.close(fd)

        if attempt == 0 && autoLaunch {
            launchContainingAppIfPossible()
        }
        if attempt + 1 < maxAttempts {
            Thread.sleep(forTimeInterval: 0.12)
        }
    }
    return nil
}

// MARK: - Entry

signal(SIGPIPE, SIG_IGN)

var socketPath = kSocketPath
var autoLaunch = true
let args = Array(CommandLine.arguments.dropFirst())
if let idx = args.firstIndex(of: "--socket"), idx + 1 < args.count {
    socketPath = args[idx + 1]
    autoLaunch = false
}

// CLI diagnostic helpers when run manually in terminal
if let first = args.first,
   first == "--inspect" || first == "--check-permission" || first == "--request-permission" || first == "--dump-ax" {
    guard let fd = connectSocket(path: socketPath, autoLaunch: true) else {
        fputs("ERROR: Auto Side Panel.app is not running.\n", stderr)
        exit(1)
    }
    defer { Darwin.close(fd) }
    let peer = FramedFD(readFD: fd, writeFD: fd)
    let action: String
    switch first {
    case "--request-permission": action = "request_permission"
    case "--dump-ax": action = "dump_ax"
    default: action = "ping"
    }
    guard peer.sendJSON(["requestId": "cli", "action": action]),
          let reply = peer.readFrame()
    else {
        fputs("ERROR: No response from Auto Side Panel.app.\n", stderr)
        exit(1)
    }
    if (first == "--inspect" || first == "--dump-ax"), let str = String(data: reply, encoding: .utf8) {
        print(str)
        exit(0)
    }
    let obj = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any]) ?? [:]
    let granted = (obj["accessibilityGranted"] as? Bool) ?? false
    print("accessibilityGranted=\(granted)")
    exit(granted ? 0 : 2)
}

guard let sockFD = connectSocket(path: socketPath, autoLaunch: autoLaunch) else {
    let stdio = FramedFD(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO)
    if let data = stdio.readFrame(),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        stdio.sendJSON([
            "requestId": (obj["requestId"] as? String) ?? "",
            "ok": false,
            "platform": "macos",
            "accessibilityGranted": false,
            "error": "daemon_not_running"
        ])
    }
    exit(1)
}
defer { Darwin.close(sockFD) }

let stdio = FramedFD(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO)
let daemon = FramedFD(readFD: sockFD, writeFD: sockFD)

if let parentPid = findParentBrowserPid() {
    daemon.sendJSON([
        "action": "_register_bridge",
        "browserPid": Int(parentPid)
    ])
}

let group = DispatchGroup()
group.enter()
DispatchQueue.global(qos: .userInitiated).async {
    defer { group.leave() }
    while let frame = daemon.readFrame() {
        if !stdio.sendFrame(frame) { break }
    }
}

while let frame = stdio.readFrame() {
    if !daemon.sendFrame(frame) { break }
}

Darwin.shutdown(sockFD, SHUT_WR)
_ = group.wait(timeout: .now() + .seconds(2))
exit(0)
