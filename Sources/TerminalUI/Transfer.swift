import Foundation
import MTPKit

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
private func queue(_ names: [String], done verb: String, leavesPartial: Bool = false, work: (Int, @escaping (UInt64, UInt64?) -> Void) throws -> Bool) throws -> Int {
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
                if leavesPartial { print("  \(name) may be incomplete. Delete it on the device before you send it again.") }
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
    let job = try SendJob(files, over: s, to: storage, parent: parent)
    return try queue(job.files.map(\.name), done: "sent", leavesPartial: storage.installTypes == nil) { try job.copy($0, over: s, progress: $1) }
}

/// Copies files and whole folders from the device into `target`. Existing files are never overwritten.
public func download(_ items: [Item], over s: MTPSession, from storage: Storage, into target: URL) throws -> Int {
    let job = try GetJob(items, over: s, from: storage, into: target, reading: { print("  Reading folders …") })
    let failed = try queue(job.files.map(\.name), done: "saved") { try job.copy($0, over: s, progress: $1) }
    if job.unreadable > 0 { print("  \(job.unreadable) entries on the device could not be read.") }
    return failed + job.unreadable
}
