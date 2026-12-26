import SwiftUI

struct TransferList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let transfers = model.transfers
        List {
            ForEach(transfers.all) { t in
                Section {
                    Overview(transfer: t)
                    ForEach(t.files) { FileRow(file: $0, transfer: t) }
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if transfers.all.isEmpty {
                ContentUnavailableView("No Transfers", systemImage: "arrow.up.arrow.down", description: Text("Files you send or get are listed here."))
            }
        }
        .toolbar {
            if transfers.hasFinished {
                ToolbarItem {
                    Button("Clear") { transfers.clearFinished() }
                        .help("Remove finished transfers from the list")
                }
            }
        }
    }
}

/// What a transfer is about, how far it is, and what came of it.
private struct Overview: View {
    @Environment(AppModel.self) private var model
    let transfer: Transfer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline).lineLimit(2)
                Spacer(minLength: 8)
                if transfer.isActive {
                    Button("Stop", systemImage: "xmark.circle.fill") { model.stop(transfer) }
                        .labelStyle(SmallIcon()).buttonStyle(.borderless)
                        .disabled(transfer.stopsAfterFile)
                        .accessibilityLabel("Stop")
                        .help("Stop this transfer")
                } else if let folder = transfer.folder, transfer.copied > 0 {
                    Button("Show in Finder", systemImage: "magnifyingglass.circle.fill") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
                    }
                    .labelStyle(SmallIcon()).buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
                }
            }
            if transfer.isActive {
                Group {
                    if let bytes = transfer.bytes, transfer.phase == .copying, !transfer.isWaitingForDevice, bytes.total > 0 {
                        ProgressView(value: Double(bytes.done), total: Double(bytes.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                .accessibilityLabel(title)
            }
            Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }

    private var title: String {
        let place = transfer.destination
        let nothing = transfer.copied == 0
        switch (transfer.kind, transfer.isActive) {
        case (.send, true): return "Sending to “\(place)”"
        case (.send, false): return "\(nothing ? "Nothing sent" : "Sent") to “\(place)”"
        case (.install, true): return "Installing on \(place)"
        case (.install, false): return "\(nothing ? "Nothing installed" : "Installed") on \(place)"
        case (.get, true): return "Saving to “\(place)”"
        case (.get, false): return "\(nothing ? "Nothing saved" : "Saved") to “\(place)”"
        }
    }

    private var detail: String {
        switch transfer.phase {
        case .waiting: return "Waiting for the transfer before it"
        case .preparing: return "Preparing…"
        case .copying:
            if transfer.stopsAfterFile { return "Stopping after this file" }
            var parts = ["\(transfer.position) of \(transfer.files.count)"]
            if let speed = transfer.speed, !transfer.isWaitingForDevice { parts.append("\(formatted(UInt64(speed)))/s") }
            if let left = transfer.secondsLeft, !transfer.isWaitingForDevice { parts.append(remaining(left)) }
            return parts.joined(separator: ", ")
        case .finished: return result
        }
    }

    private var result: String {
        let verb = transfer.kind == .send ? "sent" : transfer.kind == .install ? "installed" : "saved"
        let all = transfer.files.count
        var lines: [String] = []
        if let problem = transfer.problem { lines.append(problem) }
        if all > 0 {
            lines.append(transfer.copied == all ? (all == 1 ? "1 file \(verb)." : "All \(all) files \(verb).") : "\(transfer.copied) of \(all) files \(verb).")
        } else if transfer.problem == nil { lines.append("There were no files to copy.") }
        if transfer.skipped > 0 { lines.append(transfer.skipped == 1 ? "1 was already there." : "\(transfer.skipped) were already there.") }
        if transfer.failed > 0 { lines.append("\(transfer.failed) failed.") }
        if transfer.unreadable > 0 { lines.append("\(transfer.unreadable) entries on the device could not be read.") }
        return lines.joined(separator: " ")
    }

    private func remaining(_ seconds: Double) -> String {
        if seconds < 60 { return "\(max(1, Int(seconds.rounded(.up)))) s left" }
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes < 60 ? "\(minutes) min left" : "\(minutes / 60) h \(minutes % 60) min left"
    }
}

/// An icon-only button that is still easy to hit.
private struct SmallIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.imageScale(.large).frame(width: 24, height: 24).contentShape(.rect)
    }
}

private struct FileRow: View {
    let file: Transfer.File
    let transfer: Transfer

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol.name)
                .foregroundStyle(symbol.color)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                if file.status == .copying, let total = transfer.total, total > 0, !transfer.isWaitingForDevice {
                    ProgressView(value: Double(min(transfer.done, total)), total: Double(total)).controlSize(.small)
                }
                if let note { Text(note).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The symbol says the same as the text, so nothing depends on color alone.
    private var symbol: (name: String, color: Color) {
        switch file.status {
        case .waiting: return ("clock", .secondary)
        case .copying: return (transfer.kind == .get ? "arrow.down" : "arrow.up", .accentColor)
        case .copied: return ("checkmark", .green)
        case .skipped: return ("equal", .secondary)
        case .notCopied: return ("minus", .secondary)
        case .failed: return ("xmark", .red)
        }
    }

    private var note: String? {
        switch file.status {
        case .waiting: return file.size.map(formatted)
        case .copying where transfer.isWaitingForDevice:
            return transfer.kind == .install ? "Installing on the device…" : "Waiting for the device…"
        case .copying: return transfer.total.map { "\(formatted(transfer.done)) of \(formatted($0))" } ?? formatted(transfer.done)
        case .copied: return file.size.map(formatted)
        case .skipped: return "Already there"
        case .notCopied: return "Not copied"
        case .failed(let reason): return reason
        }
    }
}
