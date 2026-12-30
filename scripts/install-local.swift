// Run by install-local.sh. Request normal termination so the editor can cancel a quit.
import AppKit

let candidate = CommandLine.arguments[1]
let installed = CommandLine.arguments[2]
let installedID = CommandLine.arguments[3]
let newID = CommandLine.arguments[4]
let destination = URL(fileURLWithPath: installed)
let replacing = FileManager.default.fileExists(atPath: installed)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Folio: \(message)\n".utf8))
    exit(1)
}

func matches(_ app: NSRunningApplication, _ url: URL) -> Bool {
    app.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path
}

let running = NSRunningApplication.runningApplications(withBundleIdentifier: installedID)
guard running.allSatisfy({ matches($0, destination) }) else {
    fail("另一份 \(destination.lastPathComponent) 正在运行，请先退出该副本。")
}
// Folio only spawns direct children for terminal sessions. A login shell
// may also exec another program, so its process name is not a reliable guard.
for app in running where !app.isTerminated {
    let shells = Process()
    shells.executableURL = URL(filePath: "/usr/bin/pgrep")
    shells.arguments = ["-P", String(app.processIdentifier)]
    shells.standardOutput = FileHandle.nullDevice
    do { try shells.run() } catch { fail("无法核对终端会话。") }
    shells.waitUntilExit()
    guard shells.terminationStatus == 1 else { fail("请先结束 Folio 的终端会话，再安装应用。") }
}
for app in running where !app.isTerminated {
    guard app.terminate() else { fail("无法正常退出 \(app.localizedName ?? "Folio")。") }
    let deadline = Date().addingTimeInterval(30)
    while !app.isTerminated && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    guard app.isTerminated else { fail("已取消或超时，保留当前安装。") }
}

// Both paths are in ~/Applications. Swap atomically, retaining the old bundle until launch.
func exchange() -> Bool {
    renamex_np(candidate, installed, UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)) == 0
}
guard exchange() else { fail("安装失败，\(String(cString: strerror(errno)))") }

let config = NSWorkspace.OpenConfiguration()
config.activates = false
config.allowsRunningApplicationSubstitution = false
var launched: NSRunningApplication?
var failure: Error?
NSWorkspace.shared.openApplication(at: destination, configuration: config) { app, error in
    DispatchQueue.main.async {
        launched = app
        failure = error
    }
}
let deadline = Date().addingTimeInterval(30)
while launched == nil && failure == nil && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
RunLoop.current.run(until: Date().addingTimeInterval(1))
guard let app = launched, app.bundleIdentifier == newID, matches(app, destination), !app.isTerminated else {
    if replacing && !exchange() {
        fail("启动失败，原应用保留在 \(candidate)。")
    }
    fail("启动失败，\(failure?.localizedDescription ?? "未检测到 Folio 进程。")")
}
print("Folio 已启动（PID \(app.processIdentifier)）。")
