import AppKit
import SwiftUI

struct LoginStartup: Sendable {
    let bundleIdentifier: String
    let appURL: URL

    static var current: Self? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        return Self(bundleIdentifier: identifier, appURL: Bundle.main.bundleURL)
    }

    private var label: String { "\(bundleIdentifier).autostart" }
    private var target: String { "gui/\(getuid())/\(label)" }
    private var plist: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    var isEnabled: Bool { FileManager.default.fileExists(atPath: plist.path) }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            let job: [String: Any] = [
                "Label": label,
                "ProgramArguments": ["/usr/bin/open", "-g", appURL.path],
                "LimitLoadToSessionType": "Aqua",
                "RunAtLoad": true
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            try launchctl("enable")
            try data.write(to: plist, options: .atomic)
        } else if isEnabled {
            try launchctl("disable")
            do {
                try FileManager.default.removeItem(at: plist)
            } catch {
                try? launchctl("enable")
                throw error
            }
        }
    }

    private func launchctl(_ action: String) throws {
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = [action, target]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(decoding: diagnostics, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw LoginStartupError(message: message.isEmpty ? "launchctl (\(process.terminationStatus))" : message)
        }
    }
}

private struct LoginStartupError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct LaunchAtLoginToggle: View {
    @StateObject private var state = LoginStartupState()

    var body: some View {
        Toggle("ログイン時に起動", isOn: Binding(get: { state.enabled }, set: state.update))
            .disabled(state.busy || LoginStartup.current == nil)
            .onAppear { state.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in state.refresh() }
        if let errorMessage = state.errorMessage {
            Text(errorMessage).font(.caption).foregroundStyle(.red)
        }
    }
}

@MainActor
private final class LoginStartupState: ObservableObject {
    @Published private(set) var enabled = LoginStartup.current?.isEnabled ?? false
    @Published private(set) var busy = false
    @Published private(set) var errorMessage: String?

    func refresh() {
        guard !busy else { return }
        enabled = LoginStartup.current?.isEnabled ?? false
    }

    func update(_ enabled: Bool) {
        guard !busy, let startup = LoginStartup.current else { return }
        busy = true
        errorMessage = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try startup.setEnabled(enabled) }.value
            } catch {
                errorMessage = "ログイン時の起動設定を変更できませんでした。\(error.localizedDescription)"
            }
            busy = false
            refresh()
        }
    }
}
