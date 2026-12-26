import Foundation
import MTPKit

public func size(_ n: UInt64) -> String {
    var v = Double(n), i = 0
    while v >= 1000, i < 4 { v /= 1000; i += 1 }
    return String(format: i == 0 ? "%.0f %@" : "%.1f %@", v, ["bytes", "KB", "MB", "GB", "TB"][i])
}

public func fileURLs(_ paths: [String]) throws -> [URL] {
    try paths.map {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: $0, isDirectory: &dir) else { throw MTPError.usage("File not found: \($0)") }
        guard !dir.boolValue else { throw MTPError.usage("Folders are not supported yet: \($0)") }
        return URL(fileURLWithPath: $0)
    }
}

public func label(_ i: Item) -> String {
    i.isFolder ? "\(i.name)/" : "\(i.name)  \(i.size == .max ? "over 4 GB" : size(UInt64(i.size)))"
}

/// Handles files one after another with a progress bar and returns how many did not make it.
/// `work` returns false for a file that already exists. Throws if the connection breaks.
private func queue(_ names: [String], done verb: String, work: (Int, @escaping (UInt64, UInt64?) -> Void) throws -> Bool) throws -> Int {
    let live = isatty(1) == 1
    let width = Screen.size.cols
    var failed: [String] = []
    func show(_ s: String) {
        print((live ? "\r\u{1B}[K" : "") + "       " + s, terminator: "")
        fflush(stdout)
    }
    for (n, name) in names.enumerated() {
        print("  " + Style.dim("\(n + 1)/\(names.count)") + "  " + (live ? fit(name, width - 14) : name))
        let start = Date()
        var last = Date.distantPast, bytes: UInt64 = 0
        do {
            let copied = try work(n) { done, total in
                bytes = done
                guard live, done == total || Date().timeIntervalSince(last) > 0.2 else { return }
                last = Date()
                let rate = Double(done) / max(Date().timeIntervalSince(start), 0.001)
                guard let total else { return show(fit("\(size(done))  \(size(UInt64(rate)))/s", width - 8)) }
                let part = total == 0 ? 1 : Double(done) / Double(total)
                var tail = "waiting for the device …"
                if done < total {
                    let left = rate > 0 ? Int(Double(total - done) / rate) : 0
                    tail = "\(size(done)) of \(size(total))  \(size(UInt64(rate)))/s"
                        + (rate > 0 ? String(format: "  %d:%02d left", left / 60, left % 60) : "")
                }
                let gauge = width >= 84 ? 24 : width >= 72 ? 12 : 0
                let percent = String(format: "%3d%%  ", Int(part * 100))
                show(Style.accent(bar(part, gauge)) + (gauge > 0 ? " " : "") + percent + fit(tail, max(0, width - gauge - 15)))
            }
            if copied {
                show(Style.good("✓") + " \(size(bytes)) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s\n")
            } else {
                show("– skipped, already exists there\n")
                failed.append(name)
            }
        } catch {
            guard case MTPError.response = error else {
                print("\n  Stopped, \(names.count - n - 1) files not attempted.")
                throw error
            }
            show(Style.bad("✗ \(error)") + "\n") // the connection itself is still fine
            failed.append(name)
        }
    }
    print("\n  \(names.count - failed.count) of \(names.count) files \(verb).")
    if names.count > 1, !failed.isEmpty {
        print("  Not \(verb):")
        for name in failed { print("    " + Style.bad(name)) }
    }
    return failed.count
}

/// Copies files to the device.
public func transfer(_ files: [URL], over s: MTPSession, to storage: Storage, parent: UInt32?) throws -> Int {
    guard storage.isWritable else { throw MTPError.usage("'\(storage.name)' is read-only or protected.") }
    var existing: Set<String> = []
    if let types = storage.installTypes {
        if let bad = files.first(where: { !types.contains($0.pathExtension.lowercased()) }) {
            throw MTPError.usage("Cannot be installed: \(bad.lastPathComponent) (only \(types.joined(separator: ", ")))")
        }
    } else {
        existing = Set(try s.list(storage, parent: parent).items.map { $0.name.lowercased() })
        let total = try files.reduce(UInt64(0)) { $0 + UInt64(try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        guard total <= storage.free else { throw MTPError.usage("Not enough space: \(size(total)) needed, \(size(storage.free)) free.") }
    }
    return try queue(files.map(\.lastPathComponent), done: "sent") { n, progress in
        let name = files[n].lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        if existing.contains(name) { return false }
        try s.send(file: files[n], to: storage, parent: parent) { progress($0, $1) }
        return true
    }
}

/// Names come from the device, so they must not be able to point outside the target folder.
public func safeName(_ name: String) -> String {
    let clean = String(name.map { $0 == "/" || $0 == "\0" ? "_" : $0 })
    return ["", ".", ".."].contains(clean) ? "_" : clean
}

/// Copies files and whole folders from the device into `target`. Existing files are never overwritten.
public func download(_ items: [Item], over s: MTPSession, from storage: Storage, into target: URL) throws -> Int {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue else {
        throw MTPError.usage("Not a folder on this Mac: \(target.path)")
    }
    var jobs: [(item: Item, name: String)] = [], unreadable = 0
    func collect(_ items: [Item], _ prefix: String, _ depth: Int) throws {
        guard depth < 32 else { throw MTPError.usage("Folders are nested too deeply.") }
        for i in items {
            let path = prefix + safeName(i.name)
            guard i.isFolder else { jobs.append((i, path)); continue }
            try fm.createDirectory(at: target.appendingPathComponent(path), withIntermediateDirectories: true)
            let list = try s.list(storage, parent: i.handle)
            unreadable += list.unreadable
            try collect(list.items, path + "/", depth + 1)
        }
    }
    if items.contains(where: \.isFolder) { print("  Reading folders …") }
    try collect(items, "", 0)

    let needed = jobs.reduce(UInt64(0)) { $0 + UInt64($1.item.size) }
    if let free = try target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
       free > 0, needed > UInt64(free) {
        throw MTPError.usage("Not enough space on this Mac: \(size(needed)) needed, \(size(UInt64(free))) free.")
    }
    let failed = try queue(jobs.map(\.name), done: "saved") { n, progress in
        let final = target.appendingPathComponent(jobs[n].name)
        guard !fm.fileExists(atPath: final.path) else { return false }
        // Write under a temporary name so that a broken transfer never looks like a finished file.
        let part = final.deletingLastPathComponent().appendingPathComponent(".macmtp-\(UUID().uuidString).part")
        guard fm.createFile(atPath: part.path, contents: nil) else { throw MTPError.usage("Cannot write to \(target.path)") }
        defer { try? fm.removeItem(at: part) }
        let out = try FileHandle(forWritingTo: part)
        defer { try? out.close() }
        try s.receive(jobs[n].item, progress: progress) { try out.write(contentsOf: $0) }
        try fm.moveItem(at: part, to: final)
        return true
    }
    if unreadable > 0 { print("  \(unreadable) entries on the device could not be read.") }
    return failed + unreadable
}
