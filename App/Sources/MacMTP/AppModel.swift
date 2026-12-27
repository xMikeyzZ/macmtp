import AppKit
import MTPKit
import Observation
import UniformTypeIdentifiers

/// A place in the window: a device, one of its storages, and the folders opened from there.
struct Location: Hashable {
    struct Folder: Hashable { let handle: UInt32, name: String }
    var device: UInt64
    var storage: UInt32?
    var folders: [Folder] = []
}

/// A file or folder as the table shows it.
struct Row: Identifiable {
    let item: Item
    let kind: String
    let icon: NSImage
    var id: UInt32 { item.handle }
    var name: String { item.name }
    var modified: Date { item.modified ?? .distantPast }
    var size: Int64 { item.isFolder ? -1 : Int64(item.size) }

    init(_ item: Item) {
        self.item = item
        let ext = (item.name as NSString).pathExtension
        let type = item.isFolder ? UTType.folder : UTType(filenameExtension: ext) ?? .data
        icon = NSWorkspace.shared.icon(for: type)
        kind = item.isFolder ? "Folder" : type.isDynamic || type == .data
            ? (ext.isEmpty ? "Document" : "\(ext.uppercased()) File") : type.localizedDescription ?? "Document"
    }
}

@MainActor @Observable final class AppModel {
    enum Listing { case loading, loaded, failed(String) }

    private(set) var devices: [Device] = []
    let transfers = Transfers()
    private(set) var location: Location?
    private(set) var listing = Listing.loading
    /// Entries of the open folder that the device could not describe.
    private(set) var unreadable = 0
    var selection: Set<UInt32> = []
    var sortOrder = [KeyPathComparator(\Row.name, comparator: .localizedStandard)] { didSet { arrange() } }
    var showsHidden = UserDefaults.standard.bool(forKey: "showsHidden") {
        didSet { UserDefaults.standard.set(showsHidden, forKey: "showsHidden"); arrange() }
    }
    var showsTransfers = false
    private(set) var rows: [Row] = []
    private(set) var hiddenCount = 0

    private var all: [Row] = []
    private var back: [Location] = []
    private var forward: [Location] = []
    private var loading: Task<Void, Never>?
    private let source: DeviceSource

    init(source: DeviceSource) { self.source = source }

    func start() {
        source.watch { [weak self] in self?.updateDevices() }
        updateDevices()
        Task {
            while true {
                try? await Task.sleep(for: .seconds(2))
                for d in devices { await d.check(); settle(d) }
            }
        }
    }

    // MARK: Devices

    private func updateDevices() {
        let found = source.devices()
        let gone = devices.filter { d in !found.contains { $0.id == d.id } }
        devices.removeAll { d in gone.contains { $0.id == d.id } }
        for d in gone { Task { await d.connection.close() } }
        back.removeAll { l in !devices.contains { $0.id == l.device } }
        forward.removeAll { l in !devices.contains { $0.id == l.device } }
        if let l = location, !devices.contains(where: { $0.id == l.device }) {
            location = nil
            show([])
        }
        for f in found where !devices.contains(where: { $0.id == f.id }) {
            let d = Device(f)
            devices.append(d)
            connect(d)
        }
        if location == nil, let first = devices.first { go(to: Location(device: first.id), remember: false); settle(first) }
    }

    func connect(_ d: Device) {
        // Handles are only valid within one session, so folders opened before mean nothing now.
        let storage = location?.device == d.id ? location?.storage : nil
        back.removeAll { $0.device == d.id }
        forward.removeAll { $0.device == d.id }
        if location?.device == d.id { go(to: Location(device: d.id), remember: false) }
        Task { await d.connect(); settle(d, preferring: storage) }
    }

    func disconnect(_ d: Device) {
        Task {
            await d.disconnect()
            if location?.device == d.id { go(to: Location(device: d.id), remember: false) }
        }
    }

    /// Opens a storage as soon as the shown device has one.
    private func settle(_ d: Device, preferring id: UInt32? = nil) {
        guard let l = location, l.device == d.id, d.state == .ready, d.storage(l.storage) == nil,
              let s = d.storage(id) ?? d.storages.first(where: \.isWritable) ?? d.storages.first else { return }
        go(to: Location(device: d.id, storage: s.id), remember: false)
    }

    var device: Device? { devices.first { $0.id == location?.device } }
    var storage: Storage? { device?.storage(location?.storage) }
    var isBusyCopying: Bool { transfers.isActive }

    // MARK: Moving around

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var canGoUp: Bool { !(location?.folders.isEmpty ?? true) }

    /// Name of the open folder, or of the storage at its top level.
    var placeName: String {
        guard storage != nil else { return device?.name ?? "MacMTP" }
        return location?.folders.last?.name ?? storage?.plainName ?? ""
    }

    func go(to new: Location, remember: Bool = true) {
        guard new != location else { return }
        if remember, let location { back.append(location); forward = [] }
        location = new
        show([])
        reload()
    }

    func goBack() {
        guard let l = back.popLast() else { return }
        if let location { forward.append(location) }
        go(to: l, remember: false)
    }

    func goForward() {
        guard let l = forward.popLast() else { return }
        if let location { back.append(location) }
        go(to: l, remember: false)
    }

    func goUp() {
        guard var l = location, let left = l.folders.popLast() else { return }
        go(to: l)
        pendingSelection = left.handle // like the Finder: the folder you came from is selected
    }
    private var pendingSelection: UInt32?

    /// Opens a folder; a file is offered for saving instead, because it can't be opened on the device.
    func open(_ ids: Set<UInt32>) {
        guard var l = location, ids.count == 1, let row = rows.first(where: { ids.contains($0.id) }) else { return }
        guard row.item.isFolder else { return get(ids) }
        l.folders.append(.init(handle: row.id, name: row.name))
        go(to: l)
    }

    func reload() {
        loading?.cancel()
        guard let l = location, let device, let storage else { return }
        guard storage.installTypes == nil else { listing = .loaded; return } // these never list anything
        if all.isEmpty { listing = .loading }
        loading = Task {
            do {
                let result = try await device.connection.run { try $0.list(storage, parent: l.folders.last?.handle) }
                guard !Task.isCancelled, location == l else { return }
                unreadable = result.unreadable
                show(result.items.map(Row.init))
                listing = .loaded
            } catch {
                guard !Task.isCancelled, location == l else { return }
                show([])
                listing = .failed(Device.text(error))
                device.report(error)
            }
        }
    }

    private func show(_ new: [Row]) {
        all = new
        if new.isEmpty { unreadable = 0 }
        arrange()
        selection.formIntersection(rows.map(\.id))
        if let p = pendingSelection, !new.isEmpty {
            if rows.contains(where: { $0.id == p }) { selection = [p] }
            pendingSelection = nil
        }
    }

    private func arrange() {
        let visible = all.filter { showsHidden || !$0.name.hasPrefix(".") }.sorted(using: sortOrder)
        hiddenCount = showsHidden ? 0 : all.count - visible.count
        rows = visible.filter(\.item.isFolder) + visible.filter { !$0.item.isFolder }
        selection.formIntersection(rows.map(\.id))
    }

    // MARK: Copying

    var canSend: Bool { device?.state == .ready && storage?.isWritable == true }
    var canGet: Bool { !selection.isEmpty }

    func chooseFilesToSend() {
        guard canSend, let storage else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = storage.installTypes?.compactMap { UTType(filenameExtension: $0) } ?? []
        panel.message = storage.installTypes == nil ? "Choose files to send to “\(placeName)”" : "Choose files to install on the device"
        panel.prompt = storage.installTypes == nil ? "Send" : "Install"
        present(panel) { self.send(panel.urls) }
    }

    func send(_ urls: [URL]) {
        guard canSend, let device, let storage, let l = location, !urls.isEmpty else { return }
        showsTransfers = true
        transfers.send(urls, to: storage, parent: l.folders.last?.handle, named: storage.installTypes == nil ? placeName : device.name, on: device) { [weak self] in
            if self?.location == l { self?.reload() }
        }
    }

    func get(_ ids: Set<UInt32>) {
        let items = rows.filter { ids.contains($0.id) }.map(\.item)
        guard let first = items.first else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = lastFolder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Choose where to save \(items.count == 1 ? "“\(first.name)”" : "\(items.count) items")"
        panel.prompt = "Save Here"
        present(panel) {
            guard let url = panel.url else { return }
            self.lastFolder = url
            self.get(items, into: url)
        }
    }
    private var lastFolder: URL?

    func get(_ items: [Item], into folder: URL) {
        guard let device, let storage else { return }
        showsTransfers = true
        transfers.get(items, from: storage, into: folder, on: device)
    }

    /// Shows the panel as a sheet, so nothing blocks the main thread.
    private func present(_ panel: NSOpenPanel, then: @escaping () -> Void) {
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        panel.beginSheetModal(for: window) { if $0 == .OK { then() } }
    }

    /// Asks first if stopping would leave an incomplete file behind.
    func stop(_ t: Transfer) {
        guard t.phase == .copying else { return transfers.stopNow(t) }
        let alert = NSAlert()
        alert.messageText = "Stop copying?"
        let restart = "The device’s MTP mode then has to be restarted."
        switch t.kind {
        case .send: alert.informativeText = "Stopping now leaves an incomplete file on the device. Delete it there before you send it again. \(restart)"
        case .install: alert.informativeText = "Stopping now leaves the installation incomplete. \(restart)"
        case .get: alert.informativeText = "Stopping now discards the current file. \(restart)"
        }
        alert.addButton(withTitle: t.files.count - t.position > 0 ? "Stop After This File" : "Finish This File")
        alert.addButton(withTitle: "Stop Now").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1B}"
        guard let window = NSApp.mainWindow else { return }
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertFirstButtonReturn { t.stopAfterFile() }
            if answer == .alertSecondButtonReturn { self.transfers.stopNow(t) }
        }
    }

    var activeTransfer: Transfer? { transfers.all.last { $0.isActive } }

    func closeAll() async {
        for d in devices { await d.connection.interruptIfNeeded(transfers.isActive); await d.connection.close() }
    }
}

private extension Connection {
    func interruptIfNeeded(_ needed: Bool) async { if needed { await interrupt() } }
}
