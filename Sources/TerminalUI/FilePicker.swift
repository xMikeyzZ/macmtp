import AppKit

private final class TypeFilter: NSObject, NSOpenSavePanelDelegate {
    let types: [String]?
    init(_ types: [String]?) { self.types = types }
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guard let types else { return true }
        return url.hasDirectoryPath || types.contains(url.pathExtension.lowercased())
    }
}

public enum FilePicker {
    /// No window can be shown to someone connected over SSH.
    public static var isAvailable: Bool { ProcessInfo.processInfo.environment["SSH_CONNECTION"] == nil }

    /// Asks for a folder on this Mac, starting at Downloads; nil if it was cancelled.
    public static func pickFolder() -> URL? {
        run { panel in
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            panel.message = "Choose where to save the files"
            panel.prompt = "Save Here"
        }.first
    }

    /// Shows the standard macOS open panel. Returns an empty list if it was cancelled.
    public static func pick(types: [String]?, destination: String) -> [URL] {
        let filter = TypeFilter(types)
        return withExtendedLifetime(filter) {
            run { panel in
                panel.delegate = filter
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = true
                panel.message = "Choose files to send to \(destination)"
                panel.prompt = "Send"
            }
        }
    }

    private static func run(_ configure: @MainActor (NSOpenPanel) -> Void) -> [URL] {
        MainActor.assumeIsolated {
            let terminal = NSWorkspace.shared.frontmostApplication
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory) // no Dock icon
            let panel = NSOpenPanel()
            configure(panel)
            app.activate(ignoringOtherApps: true)
            let ok = panel.runModal() == .OK
            panel.orderOut(nil)
            // Give the keyboard back to the terminal.
            app.hide(nil)
            terminal?.activate(options: [])
            // The window only disappears while events are handled, and a transfer blocks this thread.
            // Without this it would stay on screen, frozen, until the transfer is done.
            let deadline = Date(timeIntervalSinceNow: 2)
            var quietUntil = Date(timeIntervalSinceNow: 0.3)
            while Date() < deadline, isOnScreen || Date() < quietUntil {
                if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                    quietUntil = max(quietUntil, Date(timeIntervalSinceNow: 0.05))
                }
            }
            return ok ? panel.urls : []
        }
    }

    /// Whether any window of this process is still visible to the user.
    private static var isOnScreen: Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
    }
}
