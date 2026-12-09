import AppKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

let destination = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let identifier = CommandLine.arguments[2]
let appName = destination.lastPathComponent
let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
    .filter { !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == destination.path }

for app in running where !app.isTerminated {
    guard app.terminate() else { fail("Could not quit \(appName) (PID \(app.processIdentifier)).") }
}

let deadline = Date().addingTimeInterval(10)
while running.contains(where: { !$0.isTerminated }) {
    guard Date() < deadline else { fail("Timed out waiting for \(appName) to quit.") }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}

if !running.isEmpty { print("restart") }
