import MTPKit
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
        } detail: {
            Detail()
                .frame(minWidth: 380, minHeight: 320)
                .navigationTitle(model.placeName)
                .navigationSubtitle(model.storage == nil ? "" : model.device?.name ?? "")
                .toolbar { toolbar }
        }
        .inspector(isPresented: $model.showsTransfers) {
            TransferList().inspectorColumnWidth(min: 260, ideal: 290, max: 420)
        }
        .frame(minHeight: 420)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.backward") { model.goBack() }
                .disabled(!model.canGoBack).help("Go back")
            Button("Forward", systemImage: "chevron.forward") { model.goForward() }
                .disabled(!model.canGoForward).help("Go forward")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Send", systemImage: "arrow.up") { model.chooseFilesToSend() }
                .labelStyle(.titleAndIcon) // the two things the app is for, and the symbols alone look alike
                .disabled(!model.canSend)
                .help("Send files from this Mac to the open folder")
        }
        gap
        ToolbarItem(placement: .primaryAction) {
            Button("Get", systemImage: "arrow.down") { model.get(model.selection) }
                .labelStyle(.titleAndIcon)
                .disabled(!model.canGet)
                .help("Save the selected files and folders on this Mac")
        }
        gap
        ToolbarItem(placement: .primaryAction) {
            Button("Transfers", systemImage: "arrow.up.arrow.down") { model.showsTransfers.toggle() }
                .help(model.showsTransfers ? "Hide transfers" : "Show transfers")
        }
    }

    /// Since macOS 26, neighbouring buttons share one background, and their labels run together.
    @ToolbarContentBuilder private var gap: some ToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = Binding<Location?> {
            model.location.map { Location(device: $0.device, storage: model.storage?.id) }
        } set: { if let l = $0 { model.go(to: l) } }
        List(selection: selected) {
            ForEach(model.devices) { device in
                Section {
                    if device.storages.isEmpty {
                        Label(device.status.text, systemImage: device.status.symbol)
                            .foregroundStyle(.secondary)
                            .tag(Location(device: device.id))
                    }
                    ForEach(device.storages, id: \.id) { storage in
                        StorageRow(storage: storage).tag(Location(device: device.id, storage: storage.id))
                    }
                } header: {
                    HStack {
                        Text(device.name)
                        Spacer()
                        if device.state == .ready {
                            Button("Disconnect \(device.name)", systemImage: "eject.fill") { model.disconnect(device) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .disabled(model.transfers.isActive)
                                .padding(.trailing, 6)
                                .help("Disconnect, so that other programs can use the device")
                        }
                    }
                }
            }
        }
        .overlay {
            if model.devices.isEmpty { Text("No Devices").foregroundStyle(.secondary) }
        }
    }
}

private struct StorageRow: View {
    let storage: Storage

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(storage.plainName).lineLimit(1).truncationMode(.middle)
                    if !storage.isWritable {
                        Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary)
                            .accessibilityLabel("Read-only")
                    }
                }
                if storage.capacity > 0 {
                    Text("\(formatted(storage.free)) free").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        } icon: { Image(systemName: storage.symbol) }
        .padding(.vertical, 2)
        .help(storage.isWritable ? storage.plainName : "\(storage.plainName) is read-only")
        .accessibilityElement(children: .combine)
    }
}

extension Storage {
    var symbol: String {
        if installTypes != nil { return "square.and.arrow.down" }
        return plainName.lowercased().contains("sd card") ? "sdcard" : "internaldrive"
    }
}

extension Device {
    /// The one-line version for the sidebar.
    var status: (text: String, symbol: String) {
        switch state {
        case .connecting: return ("Connecting…", "cable.connector")
        case .ready: return ("No Storage", "lock.iphone")
        case .busy: return ("In Use", "app.badge")
        case .failed: return ("Not Available", "exclamationmark.triangle")
        case .needsRestart: return ("Needs Restart", "arrow.clockwise")
        case .disconnected: return ("Disconnected", "eject")
        }
    }
}

func formatted(_ bytes: UInt64) -> String { Int64(clamping: bytes).formatted(.byteCount(style: .file)) }
