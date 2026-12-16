// Invoked by build-app.sh after signing and verifying the staged app.
import AppKit
import Darwin

let staged = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let bundleID = "com.windowswitch.app"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Install failed: \(message)\n".utf8))
    exit(1)
}

guard Bundle(url: staged)?.bundleIdentifier == bundleID else {
    fail("Unexpected staged bundle identifier")
}
let replacing = FileManager.default.fileExists(atPath: destination.path)
if replacing {
    guard (try destination.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false,
          Bundle(url: destination)?.bundleIdentifier == bundleID else {
        fail("Refusing to replace an unrelated item at \(destination.path)")
    }
}

let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
for app in running where !app.isTerminated {
    guard app.terminate() || app.isTerminated else { fail("Could not quit Window Switch") }
}
let deadline = Date().addingTimeInterval(5)
while running.contains(where: { !$0.isTerminated }) {
    guard Date() < deadline else { fail("Window Switch did not quit in time") }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}

// On updates, the previous bundle stays in the staging directory until launch succeeds.
let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
guard renamex_np(staged.path, destination.path, flags) == 0 else {
    fail(String(cString: strerror(errno)))
}

NSWorkspace.shared.openApplication(at: destination, configuration: .init()) { app, error in
    guard app?.bundleURL?.path == destination.path else {
        if replacing && renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0 {
            NSWorkspace.shared.open(destination)
        }
        fail(error?.localizedDescription ?? "Unexpected launch path")
    }
    exit(0)
}
RunLoop.main.run()
