import Foundation
import MTPKit

/// Keyboard-driven menu: device, then storage, then folders and sending.
public struct Menu {
    public struct Device {
        let name: String
        let open: () throws -> MTPSession
        public init(name: String, open: @escaping () throws -> MTPSession) { self.name = name; self.open = open }
    }
    private struct Row { var text: String, detail = "", number: Int?, marked = false }
    private enum Choice { case open(Int), key(Character) }

    let devices: () -> [Device]
    public init(devices: @escaping () -> [Device]) { self.devices = devices }

    private func text(_ e: Error) -> String { (e as? MTPError)?.description ?? e.localizedDescription }

    // MARK: Drawing

    /// Shows a list and waits for a choice. `cursor` survives redraws; `note` is a message such as an error.
    private func select(_ path: [String], _ rows: [Row], _ keys: [(Character, String)], logo: Bool = false,
                        empty: String = "", note: String? = nil, cursor: inout Int) throws -> Choice {
        let numbers = rows.compactMap(\.number).count
        var typed = ""
        while true {
            let (height, width) = Screen.size
            var head: [String] = [""]
            if logo, width >= bannerWidth, height >= banner.count + min(rows.count, 8) + 8 {
                head += paintedBanner
            } else {
                head += ["  " + Style.accent("macmtp")]
            }
            let title = fit(path.joined(separator: " › "), width - 4)
            head += ["", "  " + Style.bold(title), ""]
            var foot = [""]
            if let note {
                foot += note.components(separatedBy: "\n").map { "  " + Style.bad(fit($0, width - 4)) } + [""]
            }
            let hints = (rows.isEmpty || width < 60 ? [] : ["↑↓ move", "⏎ open"]) + keys.map { "\($0.0 == " " ? "space" : String($0.0)) \($0.1)" }
            foot += ["  " + Style.dim(fit(hints.joined(separator: "   "), width - 4))]

            let space = max(3, height - head.count - foot.count - 1)
            cursor = min(max(cursor, 0), max(rows.count - 1, 0))
            // Scrolled lists give up two lines for the "more" markers.
            let shown = rows.count <= space ? rows.count : max(1, space - 2)
            let first = min(max(0, cursor - shown / 2), rows.count - shown)
            var body: [String] = rows.isEmpty ? ["  " + Style.dim(empty)] : []
            if rows.count > space { body.append(Style.dim(first > 0 ? "     ↑ \(first) more" : "")) }
            for i in first..<(first + shown) {
                let r = rows[i]
                let n = r.number.map { String(format: "%3d  ", $0) } ?? "     "
                let detail = width >= 50 ? r.detail : ""
                let line = (r.marked ? "•" : " ") + n + pad(r.text, max(8, width - 9 - detail.count)) + detail + " "
                body.append(i == cursor ? Style.inverse(line) : r.marked ? Style.accent(line) : r.number == nil ? Style.dim(line) : line)
            }
            let below = rows.count - first - shown
            if rows.count > space { body.append(Style.dim(below > 0 ? "     ↓ \(below) more" : "")) }
            Screen.draw(head + body + foot)

            let key = try Keyboard.key()
            if case .char(let c) = key, c.isNumber {
                typed = String((typed + String(c)).suffix(6))
                func row(_ s: String) -> Int? { Int(s).flatMap { n in rows.firstIndex { $0.number == n } } }
                if row(typed) == nil { typed = String(c) }
                guard let i = row(typed) else { typed = ""; continue }
                cursor = i
                if numbers <= 9 { return .open(i) } // otherwise the number only moves the cursor
                continue
            }
            typed = ""
            switch key {
            case .up: cursor -= 1
            case .down: cursor += 1
            case .pageUp: cursor -= shown
            case .pageDown: cursor += shown
            case .enter, .right: if rows.indices.contains(cursor), rows[cursor].number != nil { return .open(cursor) }
            case .escape, .left, .backspace: if keys.contains(where: { $0.0 == "b" }) { return .key("b") }
            case .char(let c):
                let l = Character(c.lowercased())
                guard keys.contains(where: { $0.0 == l }) else { continue }
                if l == "q" { throw Quit() }
                return .key(l)
            case .other: break
            }
        }
    }

    // MARK: Screens

    /// Intro screen; any key skips it.
    private func splash() {
        let (height, width) = Screen.size
        guard width >= bannerWidth, height >= banner.count + 4 else { return }
        let top = Array(repeating: "", count: max(1, (height - banner.count - 3) / 2))
        let left = String(repeating: " ", count: (width - bannerWidth) / 2)
        let line = "transfer files to and from MTP devices"
        let center = String(repeating: " ", count: (width - line.count) / 2)
        Screen.draw(top + paintedBanner.map { left + $0 } + ["", center + Style.dim(line)])
        Keyboard.waitBriefly(milliseconds: 1200)
    }

    public func run() throws {
        Screen.enter()
        defer { Screen.leave() }
        splash()
        var autoSelect = true // with a single device, skip the first question once
        var note: String?, cursor = 0, splashing = true
        while true {
            let found = devices()
            var index = 0
            if !(found.count == 1 && autoSelect) {
                let rows = found.enumerated().map { Row(text: $1.name, number: $0 + 1) }
                guard case .open(let i) = try select(["Choose a device"], rows, [("r", "refresh"), ("q", "quit")], logo: true,
                                                     empty: "\(MTPError.notFound)", note: note, cursor: &cursor)
                else { note = nil; continue }
                index = i
            }
            autoSelect = false
            note = nil
            do {
                if !splashing { Screen.draw(["", "  Connecting to \(found[index].name) …"]) }
                splashing = false
                let s = try found[index].open()
                defer { s.close() }
                try chooseStorage(s, s.deviceName.isEmpty ? found[index].name : s.deviceName)
            } catch let q as Quit { throw q } catch { note = text(error) }
        }
    }

    private func chooseStorage(_ s: MTPSession, _ name: String) throws {
        var cursor = 0
        while true {
            let all = try s.storages()
            let rows = all.enumerated().map { n, st -> Row in
                var detail = st.isWritable ? "" : "read-only   "
                if st.capacity > 0 {
                    let used = 1 - Double(min(st.free, st.capacity)) / Double(st.capacity)
                    let free = size(st.free)
                    detail += bar(used, 12) + String(repeating: " ", count: max(1, 11 - free.count)) + free + " free"
                }
                return Row(text: st.plainName, detail: detail, number: n + 1)
            }
            guard case .open(let i) = try select([name], rows, [("b", "back"), ("q", "quit")], logo: true,
                                                 empty: "This device has no storage. Is it unlocked?", cursor: &cursor) else { return }
            try browse(s, name, all[i])
        }
    }

    private func browse(_ s: MTPSession, _ device: String, _ storage: Storage) throws {
        var path: [(item: Item, cursor: Int)] = [], cursor = 0, showHidden = false, note: String?, marked: Set<UInt32> = []
        var cached: (items: [Item], unreadable: Int)?
        while true {
            let title = [device, storage.plainName] + path.map(\.item.name)
            if cached == nil {
                cached = ([], 0)
                marked = []
                if storage.installTypes == nil {
                    Screen.draw(["", "  Loading \(title.last!) …"])
                    do { cached = try s.list(storage, parent: path.last?.item.handle) } catch let e as MTPError {
                        guard case .response = e else { throw e }
                        note = text(e)
                    }
                }
            }
            let list = cached!
            let visible = list.items.filter { showHidden || !$0.name.hasPrefix(".") }
            let hidden = list.items.count - visible.count
            var n = 0
            let rows = visible.map { i -> Row in
                if i.isFolder { n += 1 }
                let detail = i.isFolder ? "" : i.size == .max ? "over 4 GB" : size(UInt64(i.size))
                return Row(text: i.isFolder ? i.name + "/" : i.name, detail: detail, number: i.isFolder ? n : nil, marked: marked.contains(i.handle))
            }
            var keys: [(Character, String)] = []
            if storage.isWritable {
                if FilePicker.isAvailable { keys.append(("s", "send files")) }
                keys.append(("d", "drag files in"))
            }
            if !visible.isEmpty { keys += [("g", marked.isEmpty ? "get" : "get \(marked.count) marked"), (" ", "mark")] }
            if hidden > 0 || showHidden { keys.append(("h", showHidden ? "hide dotfiles" : "show \(hidden) hidden")) }
            keys += [("b", "back"), ("q", "quit")]
            let empty = storage.installTypes == nil ? "This folder is empty." : "Files sent here are installed on the device."
            let warning = list.unreadable > 0 ? "\(list.unreadable) \(list.unreadable == 1 ? "entry" : "entries") could not be read." : nil

            let choice = try select(title, rows, keys, empty: empty, note: note ?? warning, cursor: &cursor)
            note = nil
            switch choice {
            case .open(let i):
                path.append((visible[i], cursor))
                cursor = 0
                cached = nil
            case .key("h"): showHidden.toggle()
            case .key(" "):
                let h = visible[cursor].handle
                if marked.remove(h) == nil { marked.insert(h) }
                cursor += 1
            case .key("g"):
                let items = marked.isEmpty ? [visible[cursor]] : list.items.filter { marked.contains($0.handle) }
                do {
                    if try get(s, storage, items, title) { marked = [] }
                } catch MTPError.usage(let m) { note = m }
            case .key("s"), .key("d"):
                let useWindow: Bool
                if case .key("s") = choice { useWindow = true } else { useWindow = false }
                do {
                    try send(s, storage, path.last?.item.handle, title, useWindow)
                } catch MTPError.usage(let m) { note = m }
                cached = nil
            default:
                guard let last = path.popLast() else { return }
                cursor = last.cursor
                cached = nil
            }
        }
    }

    private func send(_ s: MTPSession, _ storage: Storage, _ parent: UInt32?, _ title: [String], _ useWindow: Bool) throws {
        let place = title.joined(separator: " › ")
        let head = ["", "  " + Style.bold("Send to \(place)"), ""]
        let files: [URL]
        if useWindow {
            Screen.draw(head + ["  Choose files in the window that just opened."])
            files = FilePicker.pick(types: storage.installTypes, destination: place)
        } else {
            Screen.draw(head + ["  Drag files into this window, then press Enter (Esc = cancel).", "", ""])
            files = try fileURLs(splitPaths(try Keyboard.line() ?? ""))
        }
        guard !files.isEmpty else { return }
        // Ask again for the free space: it changes with every transfer.
        guard let now = try s.storages().first(where: { $0.id == storage.id }) else { throw MTPError.usage("The storage is gone.") }
        try showTransfer(head) { _ = try transfer(files, over: s, to: now, parent: parent) }
    }

    private func get(_ s: MTPSession, _ storage: Storage, _ items: [Item], _ title: [String]) throws -> Bool {
        let what = items.count == 1 ? items[0].name : "\(items.count) items"
        let head = ["", "  " + Style.bold("Get \(what) from \(title.joined(separator: " › "))"), ""]
        var target = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if FilePicker.isAvailable {
            Screen.draw(head + ["  Choose a folder in the window that just opened."])
            target = FilePicker.pickFolder()
        }
        guard let target else { return false }
        try showTransfer(head + ["  Saving to \(target.path)"]) { _ = try download(items, over: s, from: storage, into: target) }
        return true
    }

    private func showTransfer(_ head: [String], _ work: () throws -> Void) throws {
        Screen.draw(head + ["  " + Style.dim("Keep the device connected. Ctrl-C stops the transfer."), "", ""])
        Screen.setKeys(signals: true)
        defer { Screen.setKeys(signals: false) }
        try work()
        Screen.setKeys(signals: false)
        Keyboard.discardInput()
        print("\n  " + Style.dim("Press any key to continue."))
        _ = try Keyboard.key()
    }
}
