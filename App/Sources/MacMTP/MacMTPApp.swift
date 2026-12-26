import SwiftUI

@main struct MacMTPApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("MacMTP", id: "main") {
            MainWindow().environment(delegate.model)
                .onAppear { delegate.showWindow = { openWindow(id: "main") } }
        }
        .defaultSize(width: 1120, height: 680)
        .commands { Commands(model: delegate.model, about: { openWindow(id: "about") }, showWindow: { openWindow(id: "main") }) }

        Window("About MacMTP", id: "about") { AboutView() }
            .windowResizability(.contentSize)
            .defaultPosition(.center)
            .commandsRemoved()
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let simulation: SimulatedSource?
    let model: AppModel
    /// Brings the window back after it was closed.
    var showWindow: () -> Void = {}

    override init() {
        // "--simulate phone" shows a pretend device, "--appearance dark" overrides the system setting.
        simulation = Self.argument("--simulate").map(SimulatedSource.init)
        model = AppModel(source: simulation ?? USBSource())
        super.init()
    }

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        if let look = Self.argument("--appearance") {
            NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        }
        model.start()
        if let simulation { Task { await simulation.play(in: model) } }
    }

    /// A running transfer goes on without the window; the Dock icon brings it back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !model.transfers.isActive }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.transfers.isActive {
            let alert = NSAlert()
            alert.messageText = "Quit while files are being copied?"
            alert.informativeText = "The current file will be incomplete, and the device’s MTP mode has to be restarted."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        // Say goodbye to the device, but never wait long for one that no longer answers.
        var replied = false
        func reply() {
            if !replied { replied = true; sender.reply(toApplicationShouldTerminate: true) }
        }
        Task { await model.closeAll(); reply() }
        Task { try? await Task.sleep(for: .seconds(3)); reply() }
        return .terminateLater
    }
}

private struct Commands: SwiftUI.Commands {
    @Bindable var model: AppModel
    let about: () -> Void
    let showWindow: () -> Void

    var body: some SwiftUI.Commands {
        CommandGroup(replacing: .appInfo) { Button("About MacMTP", action: about) }
        CommandGroup(replacing: .newItem) {
            Button("Open") { model.open(model.selection) }
                .keyboardShortcut("o").disabled(model.selection.count != 1)
            Divider()
            Button("Send Files…", systemImage: "arrow.up") { model.chooseFilesToSend() }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!model.canSend)
            Button("Get Selected Items…", systemImage: "arrow.down") { model.get(model.selection) }
                .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!model.canGet)
            Button("Stop Transfer…") { if let t = model.activeTransfer { model.stop(t) } }
                .keyboardShortcut(".").disabled(!model.transfers.isActive)
            Divider()
            if let device = model.device, device.state == .disconnected {
                Button("Connect Device") { model.connect(device) }.keyboardShortcut("e")
            } else {
                Button("Disconnect Device", systemImage: "eject") { if let d = model.device { model.disconnect(d) } }
                    .keyboardShortcut("e").disabled(model.device?.state != .ready || model.transfers.isActive)
            }
        }
        SidebarCommands()
        CommandGroup(before: .toolbar) {
            Button("Refresh", systemImage: "arrow.clockwise") { model.reload() }
                .keyboardShortcut("r").disabled(model.storage == nil)
            Button(model.showsHidden ? "Hide Hidden Files" : "Show Hidden Files") { model.showsHidden.toggle() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button(model.showsTransfers ? "Hide Transfers" : "Show Transfers") { model.showsTransfers.toggle() }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
        }
        CommandMenu("Go") {
            Button("Back", systemImage: "chevron.backward") { model.goBack() }.keyboardShortcut("[").disabled(!model.canGoBack)
            Button("Forward", systemImage: "chevron.forward") { model.goForward() }.keyboardShortcut("]").disabled(!model.canGoForward)
            Button("Enclosing Folder") { model.goUp() }.keyboardShortcut(.upArrow).disabled(!model.canGoUp)
            if let device = model.device, !device.storages.isEmpty {
                Divider()
                ForEach(Array(device.storages.enumerated()), id: \.element.id) { n, storage in
                    let button = Button(storage.plainName) { model.go(to: Location(device: device.id, storage: storage.id)) }
                    if n < 9 { button.keyboardShortcut(KeyEquivalent(Character("\(n + 1)"))) } else { button }
                }
            }
        }
        CommandGroup(before: .windowList) {
            Button("MacMTP", action: showWindow).keyboardShortcut("0")
        }
        CommandGroup(replacing: .help) {
            Link("MacMTP on GitHub", destination: URL(string: "https://github.com/xMikeyzZ/macmtp")!)
        }
    }
}
