import MTPKit
import SwiftUI
import UniformTypeIdentifiers

/// The main area: what is on the device, or why nothing can be shown.
struct Detail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let device = model.device {
            if device.state == .ready, let storage = model.storage {
                Browser(storage: storage)
            } else {
                DeviceNotice(device: device)
            }
        } else {
            NoDevice()
        }
    }
}

private struct DeviceNotice: View {
    @Environment(AppModel.self) private var model
    let device: Device

    var body: some View {
        switch device.state {
        case .connecting:
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("Connecting to \(device.name)…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            notice("Unlock \(device.name)", "lock.iphone",
                   "The device does not show any storage yet. Unlock it and allow file transfer. The files appear here on their own.")
        case .busy(let program):
            notice("\(program) Is Using \(device.name)", "app.badge",
                   "Only one program at a time can use the device. Quit \(program), and MacMTP connects on its own.")
        case .failed(let reason):
            notice("Can’t Connect to \(device.name)", "exclamationmark.triangle",
                   "\(reason) Reconnect the cable or restart the device’s MTP mode.", button: "Try Again")
        case .needsRestart(let reason):
            notice("Restart File Transfer on \(device.name)", "arrow.clockwise",
                   "\(reason) Turn the device’s MTP mode off and on again, or reconnect the cable.", button: "Try Again")
        case .disconnected:
            notice("\(device.name) Is Disconnected", "eject", "Other programs can use the device now.", button: "Connect")
        }
    }

    private func notice(_ title: String, _ symbol: String, _ text: String, button: String? = nil) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: { Text(text) } actions: {
            if let button { Button(button) { model.connect(device) } }
        }
    }
}

private struct NoDevice: View {
    var body: some View {
        VStack(spacing: 28) {
            LogoView(reveals: true).frame(maxWidth: 511)
            VStack(spacing: 6) {
                Text("Connect a Device").font(.title2.weight(.semibold))
                Text("Use a USB cable that carries data, unlock the device and turn on file transfer (MTP).")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Browser: View {
    @Environment(AppModel.self) private var model
    let storage: Storage
    @State private var drop: DropTarget.Hint?

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { if let drop { DropFrame(hint: drop) } }
                .onDrop(of: [.fileURL], delegate: DropTarget(model: model, hint: $drop))
            Divider()
            HStack(spacing: 16) {
                PathBar().frame(maxWidth: .infinity)
                Text(summary).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
        }
    }

    @ViewBuilder private var content: some View {
        if let types = storage.installTypes {
            ContentUnavailableView {
                Label("Install on \(model.device?.name ?? "Device")", systemImage: storage.symbol)
            } description: {
                Text("Files sent here are installed on the device. Drag \(types.formatted(.list(type: .or))) files here, or choose them.")
            } actions: { sendButton("Choose Files…") }
        } else {
            // The table stays in place the whole time, so the keyboard focus survives opening a folder.
            FileTable().overlay { message }
        }
    }

    @ViewBuilder private var message: some View {
        Group {
            switch model.listing {
            case .loading: Loading()
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Can’t Open This Folder", systemImage: "exclamationmark.triangle")
                } description: { Text(reason) } actions: { Button("Try Again") { model.reload() } }
            case .loaded where model.rows.isEmpty:
                ContentUnavailableView {
                    Label("Empty Folder", systemImage: "folder")
                } description: {
                    if model.hiddenCount > 0 { Text("Hidden files are not shown.") } else if storage.isWritable { Text("Drag files here to send them to the device.") }
                } actions: {
                    if storage.isWritable { sendButton("Send Files…") }
                }
            case .loaded: EmptyView()
            }
        }
    }

    private func sendButton(_ title: String) -> some View {
        Button(title) { model.chooseFilesToSend() }.buttonStyle(.borderedProminent)
    }

    private var summary: String {
        guard storage.installTypes == nil, case .loaded = model.listing else { return "" }
        var parts: [String] = []
        let count = model.rows.count
        if model.selection.isEmpty {
            parts.append(count == 1 ? "1 item" : "\(count) items")
        } else {
            parts.append("\(model.selection.count) of \(count) selected")
            let picked = model.rows.filter { model.selection.contains($0.id) && !$0.item.isFolder }
            if !picked.isEmpty { parts.append(formatted(picked.reduce(0) { $0 + UInt64($1.item.size) })) }
        }
        if model.unreadable > 0 { parts.append("\(model.unreadable) unreadable") }
        if model.hiddenCount > 0 { parts.append("\(model.hiddenCount) hidden") }
        if !storage.isWritable { parts.append("read-only") }
        return parts.joined(separator: ", ")
    }
}

/// Most folders open at once, so the spinner only appears if one takes longer.
private struct Loading: View {
    @Environment(AppModel.self) private var model
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 12) {
            if isSlow {
                ProgressView().controlSize(.small)
                Text(model.transfers.isActive ? "Opens when the current file is done" : "Reading “\(model.placeName)”…")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { try? await Task.sleep(for: .milliseconds(300)); isSlow = true }
    }
}

private struct FileTable: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool

    var body: some View {
        // A new table starts with the ideal widths even if they don't fit, and then cuts off the last columns.
        GeometryReader { table(isNarrow: $0.size.width < 680) }
    }

    private func table(isNarrow: Bool) -> some View {
        @Bindable var model = model
        return Table(model.rows, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                HStack(spacing: 6) {
                    Image(nsImage: row.icon).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                }
                .help(row.name)
            }
            .width(min: 200, ideal: isNarrow ? 200 : 280)
            TableColumn("Date Modified", value: \.modified) { row in
                // Like the Finder, a narrow column gives up the time before anything is cut off.
                ViewThatFits(in: .horizontal) {
                    Text(row.item.modified?.formatted(date: .abbreviated, time: .shortened) ?? "--")
                    Text(row.item.modified?.formatted(date: .abbreviated, time: .omitted) ?? "--")
                }
                .lineLimit(1).foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: isNarrow ? 90 : 156)
            TableColumn("Size", value: \.size) { row in
                Text(row.item.isFolder ? "--" : row.item.size == .max ? "Over 4 GB" : formatted(UInt64(row.item.size)))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 64, ideal: isNarrow ? 64 : 76)
            .alignment(.trailing)
            TableColumn("Kind", value: \.kind) { row in Text(row.kind).foregroundStyle(.secondary) }
                .width(min: 60, ideal: isNarrow ? 60 : 120)
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(model.rows.isEmpty ? .disabled : .enabled)
        .focused($isFocused)
        .defaultFocus($isFocused, true)
        .accessibilityLabel("Files in \(model.placeName)")
        .contextMenu(forSelectionType: UInt32.self) { ids in
            if ids.isEmpty {
                Button("Send Files…") { model.chooseFilesToSend() }.disabled(!model.canSend)
                Button("Refresh") { model.reload() }
            } else {
                if ids.count == 1, model.rows.first(where: { ids.contains($0.id) })?.item.isFolder == true {
                    Button("Open") { model.open(ids) }
                }
                Button("Get…") { model.get(ids) }
            }
        } primaryAction: { model.open($0) }
    }
}

// MARK: Drag and drop

/// Accepts files from the Finder and says beforehand what will happen to them.
private struct DropTarget: DropDelegate {
    struct Hint: Equatable { let text: String, accepts: Bool }
    let model: AppModel
    @Binding var hint: Hint?

    /// The dragged files are already readable while they hover.
    @MainActor private var files: [URL] {
        NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    @MainActor private var verdict: Hint {
        guard let storage = model.storage, model.canSend else {
            return Hint(text: "\(model.storage?.plainName ?? "This storage") is read-only", accepts: false)
        }
        let files = files
        let refusals = files.compactMap { Transfers.refusal($0, for: storage) }
        if let first = refusals.first, refusals.count == files.count { return Hint(text: first, accepts: false) }
        let count = files.count - refusals.count
        let what = count == 1 ? "1 file" : "\(count) files"
        return Hint(text: storage.installTypes == nil ? "Send \(what) to “\(model.placeName)”" : "Install \(what) on the device", accepts: true)
    }

    func dropEntered(info: DropInfo) { hint = verdict }
    func dropExited(info: DropInfo) { hint = nil }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: hint?.accepts == true ? .copy : .forbidden) }
    func performDrop(info: DropInfo) -> Bool {
        defer { hint = nil }
        guard verdict.accepts else { return false }
        model.send(files)
        return true
    }
}

private struct DropFrame: View {
    let hint: DropTarget.Hint

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(hint.accepts ? Color.accentColor : Color.secondary, lineWidth: 3)
            .padding(4)
            .overlay(alignment: .bottom) {
                Label(hint.text, systemImage: hint.accepts ? "arrow.up" : "nosign")
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 24)
            }
            .allowsHitTesting(false)
    }
}

// MARK: Path

/// The system's own path control, as in the Finder. Every part of the path can be clicked.
private struct PathBar: NSViewRepresentable {
    @Environment(AppModel.self) private var model

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPathControl {
        let c = NSPathControl()
        c.pathStyle = .standard
        c.controlSize = .small
        c.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        c.focusRingType = .none
        c.target = context.coordinator
        c.action = #selector(Coordinator.clicked)
        c.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        c.setAccessibilityLabel("Path")
        return c
    }

    func updateNSView(_ c: NSPathControl, context: Context) {
        guard let place = model.location, let storage = model.storage else { return }
        var steps = [(storage.plainName, Location(device: place.device, storage: place.storage))]
        for n in place.folders.indices {
            steps.append((place.folders[n].name, Location(device: place.device, storage: place.storage, folders: Array(place.folders[...n]))))
        }
        context.coordinator.model = model
        guard context.coordinator.steps != steps.map(\.1) else { return }
        context.coordinator.steps = steps.map(\.1)
        c.pathItems = steps.enumerated().map { n, step in
            let item = NSPathControlItem()
            item.title = step.0
            item.image = n == 0
                ? Self.square(storage.symbol)
                : NSWorkspace.shared.icon(for: .folder)
            return item
        }
    }

    /// The path control stretches images to a square, so the symbol needs to be one.
    private static func square(_ symbol: String) -> NSImage? {
        guard let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) else { return nil }
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            s.draw(in: NSRect(x: (r.width - s.size.width) / 2, y: (r.height - s.size.height) / 2, width: s.size.width, height: s.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    @MainActor final class Coordinator: NSObject {
        var model: AppModel?
        var steps: [Location] = []

        @objc func clicked(_ c: NSPathControl) {
            guard let item = c.clickedPathItem, let n = c.pathItems.firstIndex(of: item), steps.indices.contains(n) else { return }
            model?.go(to: steps[n])
        }
    }
}
