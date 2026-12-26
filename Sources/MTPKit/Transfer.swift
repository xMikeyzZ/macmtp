import Foundation

public func size(_ n: UInt64) -> String {
    var v = Double(n), i = 0
    while v >= 1000, i < 4 { v /= 1000; i += 1 }
    return String(format: i == 0 ? "%.0f %@" : "%.1f %@", v, ["bytes", "KB", "MB", "GB", "TB"][i])
}

/// A list of files to copy, checked and ready. Files are copied one by one, so whoever runs the job
/// decides what happens between them.
public protocol TransferJob: AnyObject {
    /// Names as shown to the user; for a folder they include the path inside it.
    var files: [(name: String, size: UInt64?)] { get }
    /// Copies one file. Returns false if it already exists at the destination, which is never overwritten.
    func copy(_ index: Int, over s: MTPSession, progress: @escaping (UInt64, UInt64?) -> Void) throws -> Bool
}

/// Copies files to the device.
public final class SendJob: TransferJob {
    public let files: [(name: String, size: UInt64?)]
    private let urls: [URL], storage: Storage, parent: UInt32?
    private var existing: Set<String> = []

    /// Checks file types, names that already exist and free space before anything is sent.
    public init(_ urls: [URL], over s: MTPSession, to storage: Storage, parent: UInt32?) throws {
        guard storage.isWritable else { throw MTPError.usage("'\(storage.name)' is read-only or protected.") }
        self.urls = urls; self.storage = storage; self.parent = parent
        if let types = storage.installTypes {
            if let bad = urls.first(where: { !types.contains($0.pathExtension.lowercased()) }) {
                throw MTPError.usage("Cannot be installed: \(bad.lastPathComponent) (only \(types.joined(separator: ", ")))")
            }
        } else {
            existing = Set(try s.list(storage, parent: parent).items.map { $0.name.lowercased() })
        }
        files = try urls.map { ($0.lastPathComponent, UInt64(try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)) }
        let total = files.reduce(UInt64(0)) { $0 + ($1.size ?? 0) }
        guard storage.installTypes != nil || total <= storage.free else {
            throw MTPError.usage("Not enough space: \(size(total)) needed, \(size(storage.free)) free.")
        }
    }

    public func copy(_ index: Int, over s: MTPSession, progress: @escaping (UInt64, UInt64?) -> Void) throws -> Bool {
        let name = files[index].name.precomposedStringWithCanonicalMapping.lowercased()
        if existing.contains(name) { return false }
        try s.send(file: urls[index], to: storage, parent: parent) { progress($0, $1) }
        // Two files with the same name can come from different folders on the Mac.
        if storage.installTypes == nil { existing.insert(name) }
        return true
    }
}

/// Names come from the device, so they must not be able to point outside the target folder.
public func safeName(_ name: String) -> String {
    let clean = String(name.map { $0 == "/" || $0 == "\0" ? "_" : $0 })
    return ["", ".", ".."].contains(clean) ? "_" : clean
}

/// Copies files and whole folders from the device to the Mac.
public final class GetJob: TransferJob {
    public let files: [(name: String, size: UInt64?)]
    /// Entries inside the folders that the device could not describe.
    public let unreadable: Int
    private let items: [Item], target: URL

    /// Creates the folders and checks the free space. `reading` is called once if folders have to be read first,
    /// `check` before each of them; it can throw to stop.
    public init(_ items: [Item], over s: MTPSession, from storage: Storage, into target: URL,
                check: () throws -> Void = {}, reading: () -> Void = {}) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue else {
            throw MTPError.usage("Not a folder on this Mac: \(target.path)")
        }
        var found: [(item: Item, name: String)] = [], unreadable = 0
        func collect(_ items: [Item], _ prefix: String, _ depth: Int) throws {
            guard depth < 32 else { throw MTPError.usage("Folders are nested too deeply.") }
            for i in items {
                let path = prefix + safeName(i.name)
                guard i.isFolder else { found.append((i, path)); continue }
                try check()
                try fm.createDirectory(at: target.appendingPathComponent(path), withIntermediateDirectories: true)
                let list = try s.list(storage, parent: i.handle)
                unreadable += list.unreadable
                try collect(list.items, path + "/", depth + 1)
            }
        }
        if items.contains(where: \.isFolder) { reading() }
        try collect(items, "", 0)

        let needed = found.reduce(UInt64(0)) { $0 + UInt64($1.item.size) }
        if let free = try target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free > 0, needed > UInt64(free) {
            throw MTPError.usage("Not enough space on this Mac: \(size(needed)) needed, \(size(UInt64(free))) free.")
        }
        self.items = found.map(\.item)
        self.target = target
        self.unreadable = unreadable
        files = found.map { ($0.name, $0.item.size == .max ? nil : UInt64($0.item.size)) }
    }

    public func copy(_ index: Int, over s: MTPSession, progress: @escaping (UInt64, UInt64?) -> Void) throws -> Bool {
        let fm = FileManager.default
        let final = target.appendingPathComponent(files[index].name)
        guard !fm.fileExists(atPath: final.path) else { return false }
        // Write under a temporary name so that a broken transfer never looks like a finished file.
        let part = final.deletingLastPathComponent().appendingPathComponent(".macmtp-\(UUID().uuidString).part")
        guard fm.createFile(atPath: part.path, contents: nil) else { throw MTPError.usage("Cannot write to \(target.path)") }
        defer { try? fm.removeItem(at: part) }
        let out = try FileHandle(forWritingTo: part)
        defer { try? out.close() }
        try s.receive(items[index], progress: progress) { try out.write(contentsOf: $0) }
        try fm.moveItem(at: part, to: final)
        return true
    }
}
