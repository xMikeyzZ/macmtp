import Foundation

public struct Storage {
    public let id: UInt32
    public let name: String
    public let capacity: UInt64
    public let free: UInt64
    let quirks: Quirks
    let readOnly: Bool

    /// Some devices number their storages, like "5: Album"; this is the part after the number.
    public var plainName: String {
        guard let r = name.range(of: #"^\d+:\s*"#, options: .regularExpression) else { return name }
        return String(name[r.upperBound...])
    }
    public var number: Int? { plainName == name ? nil : name.split(separator: ":").first.flatMap { Int($0) } }
    public var installTypes: [String]? { quirks.installTypes(plainName) }
    public var isWritable: Bool { !readOnly && quirks.allowsWriting(plainName) }
}

public struct Item {
    public let handle: UInt32
    public let name: String
    public let size: UInt32
    public let isFolder: Bool
    /// Not every device reports it.
    public let modified: Date?
    public init(handle: UInt32, name: String, size: UInt32, isFolder: Bool, modified: Date? = nil) {
        self.handle = handle; self.name = name; self.size = size; self.isFolder = isFolder; self.modified = modified
    }

    /// Parses "20261224T183000", optionally followed by tenths, "Z" or an offset like "+0100".
    static func date(_ s: String) -> Date? {
        // Some devices, such as DBI, send the start of 1970 when they don't know the date.
        guard s.count >= 15, !s.hasPrefix("19700101T") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        var rest = s.dropFirst(15)
        if rest.first == "." { rest = rest.dropFirst().drop { $0.isNumber } }
        if rest == "Z" { f.timeZone = TimeZone(secondsFromGMT: 0) }
        if rest.count == 5, let n = Int(rest) { f.timeZone = TimeZone(secondsFromGMT: (n / 100 * 60 + n % 100) * 60) }
        return f.date(from: String(s.prefix(15)))
    }
}

public final class MTPSession {
    enum Op {
        static let deviceInfo: UInt16 = 0x1001, open: UInt16 = 0x1002, close: UInt16 = 0x1003
        static let storageIDs: UInt16 = 0x1004, storageInfo: UInt16 = 0x1005
        static let handles: UInt16 = 0x1007, objectInfo: UInt16 = 0x1008
        static let sendInfo: UInt16 = 0x100C, sendObject: UInt16 = 0x100D
        static let getObject: UInt16 = 0x1009
        static let sendPropList: UInt16 = 0x9808, propValue: UInt16 = 0x9803
    }
    static let ok: UInt16 = 0x2001
    static let root: UInt32 = 0xFFFF_FFFF
    static let chunk = 1 << 20

    private let t: Transport
    private var transaction: UInt32 = 0
    private var pending = Data()
    private var operations: Set<UInt16> = []
    public private(set) var deviceName = ""
    /// False while an operation is unfinished. If it is still false after an error, the device and the Mac no longer
    /// agree on where they are: only `close()` makes sense then, and the device's MTP mode has to be restarted.
    public private(set) var isInSync = true
    private let lock = NSLock()
    private var stopped = false

    public init(_ transport: Transport) throws {
        t = transport
        do {
            _ = try run(Op.open, [1], accept: [Self.ok, 0x201E]) // 0x201E: session already open
            transaction = 0
            var r = Reader(try run(Op.deviceInfo).data)
            _ = try r.u16(); _ = try r.u32(); _ = try r.u16(); _ = try r.string(); _ = try r.u16()
            operations = Set(try r.array16())
            for _ in 0..<4 { _ = try r.array16() } // events, properties, capture and playback formats
            _ = try r.string()
            deviceName = try r.string()
        } catch {
            t.close()
            throw error
        }
    }

    public func close() {
        if isInSync { _ = try? run(Op.close) }
        t.close()
    }

    /// Breaks off whatever is running; it then throws `MTPError.interrupted`. This is the only method that may be
    /// called from another thread. The session can't be used afterwards.
    public func interrupt() {
        lock.lock(); stopped = true; lock.unlock()
        t.abort()
    }

    private func io<T>(_ work: () throws -> T) throws -> T {
        func check() throws {
            lock.lock(); defer { lock.unlock() }
            if stopped { throw MTPError.interrupted }
        }
        try check()
        do { return try work() } catch { try check(); throw error }
    }
    private func write(_ d: Data, timeout: TimeInterval) throws { try io { try t.write(d, timeout: timeout) } }
    private func read(max: Int, timeout: TimeInterval) throws -> Data { try io { try t.read(max: max, timeout: timeout) } }

    // MARK: Containers

    private func send(type: UInt16, _ op: UInt16, _ tx: UInt32, _ payload: Data) throws {
        var w = Writer()
        w.u32(UInt32(12 + payload.count)); w.u16(type); w.u16(op); w.u32(tx)
        w.data.append(payload)
        try write(w.data, timeout: 30)
        if w.data.count % t.maxPacketSize == 0 { try write(Data(), timeout: 30) }
    }

    private func readContainer(timeout: TimeInterval) throws -> (type: UInt16, code: UInt16, tx: UInt32, body: Data) {
        var empty = 0
        func more() throws {
            let d = try read(max: 1 << 19, timeout: timeout)
            empty = d.isEmpty ? empty + 1 : 0
            guard empty < 4 else { throw MTPError.proto("only empty packets") }
            pending.append(d)
        }
        while pending.count < 12 { try more() }
        var r = Reader(pending.prefix(12))
        let length = Int(try r.u32()), type = try r.u16(), code = try r.u16(), tx = try r.u32()
        guard length >= 12, length <= 64 << 20 else { throw MTPError.proto("invalid packet length \(length)") }
        while pending.count < length { try more() }
        let body = Data(pending.prefix(length).dropFirst(12))
        pending = Data(pending.dropFirst(length))
        return (type, code, tx, body)
    }

    private func finish(_ op: UInt16, _ tx: UInt32, accept: Set<UInt16> = [ok], timeout: TimeInterval = 30) throws -> (data: Data, params: [UInt32]) {
        var data = Data()
        while true {
            let c = try readContainer(timeout: timeout)
            guard c.tx == tx else { continue } // leftover from an interrupted transfer
            if c.type == 2 { data = c.body; continue }
            guard c.type == 3 else { throw MTPError.proto("packet type \(c.type)") }
            isInSync = true
            guard accept.contains(c.code) else { throw MTPError.response(op: op, code: c.code) }
            var r = Reader(c.body)
            return (data, try (0..<c.body.count / 4).map { _ in try r.u32() })
        }
    }

    private func command(_ op: UInt16, _ params: [UInt32]) throws -> UInt32 {
        isInSync = false
        let tx = transaction
        transaction += 1
        var w = Writer()
        params.forEach { w.u32($0) }
        try send(type: 1, op, tx, w.data)
        return tx
    }

    private func run(_ op: UInt16, _ params: [UInt32] = [], out: Data? = nil, accept: Set<UInt16> = [ok]) throws -> (data: Data, params: [UInt32]) {
        let tx = try command(op, params)
        if let out { try send(type: 2, op, tx, out) }
        return try finish(op, tx, accept: accept)
    }

    // MARK: Reading

    public func storages() throws -> [Storage] {
        var ids = Reader(try run(Op.storageIDs).data)
        return try ids.array32().map { id in
            var r = Reader(try run(Op.storageInfo, [id]).data)
            _ = try r.u16(); _ = try r.u16()
            let access = try r.u16()
            let capacity = try r.u64(), free = try r.u64()
            _ = try r.u32()
            let name = try r.string(), label = try r.string()
            return Storage(id: id, name: name.isEmpty ? label : name, capacity: capacity, free: free,
                           quirks: t.quirks, readOnly: access != 0)
        }
    }

    /// Lists a folder. Entries the device can't describe are counted instead of failing the whole list.
    public func list(_ storage: Storage, parent: UInt32? = nil) throws -> (items: [Item], unreadable: Int) {
        var r = Reader(try run(Op.handles, [storage.id, 0, parent ?? Self.root]).data)
        var items: [Item] = [], unreadable = 0
        for h in try r.array32() {
            do {
                var i = Reader(try run(Op.objectInfo, [h]).data)
                _ = try i.u32()
                let format = try i.u16()
                _ = try i.u16()
                let size = try i.u32()
                _ = try i.u16()
                for _ in 0..<7 { _ = try i.u32() } // thumbnail and image fields, parent
                _ = try i.u16(); _ = try i.u32(); _ = try i.u32()
                let name = try i.string()
                _ = try? i.string() // capture date
                items.append(Item(handle: h, name: name, size: size, isFolder: format == 0x3001,
                                  modified: (try? i.string()).flatMap(Item.date)))
            } catch MTPError.response { unreadable += 1 } catch MTPError.proto { unreadable += 1 }
        }
        items.sort { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
        return (items, unreadable)
    }

    /// Resolves "a/b" to a folder handle; nil means the top level.
    public func folder(_ storage: Storage, path: String) throws -> UInt32? {
        var parent: UInt32?
        for part in path.split(separator: "/") {
            guard let f = try list(storage, parent: parent).items.first(where: { $0.isFolder && $0.name.lowercased() == part.lowercased() })
            else { throw MTPError.usage("There is no folder '\(part)' on \(storage.name).") }
            parent = f.handle
        }
        return parent
    }

    // MARK: Receiving

    /// Streams a file from the device into `write`, never holding more than one block in memory.
    public func receive(_ item: Item, progress: (UInt64, UInt64?) -> Void, write: (Data) throws -> Void) throws {
        var size: UInt64? = UInt64(item.size)
        if item.size == .max { // 4 GB or more: the 32-bit field can't hold the real size
            size = nil
            if operations.contains(Op.propValue), let d = try? run(Op.propValue, [item.handle, 0xDC04]).data {
                var r = Reader(d)
                size = try? r.u64()
            }
        }
        let tx = try command(Op.getObject, [item.handle])
        let block = 1 << 19
        while pending.count < 12 { pending.append(try read(max: block, timeout: 60)) }
        var r = Reader(pending.prefix(12))
        let length = try r.u32(), type = try r.u16(), code = try r.u16(), id = try r.u32()
        guard id == tx else { throw MTPError.proto("transaction \(id) instead of \(tx)") }
        guard type == 2 else {
            if type == 3, code != Self.ok { pending = Data(); isInSync = true; throw MTPError.response(op: Op.getObject, code: code) }
            throw MTPError.proto("packet type \(type)")
        }
        guard length >= 12 else { throw MTPError.proto("invalid packet length \(length)") }
        // The container length is authoritative unless it overflowed.
        let total: UInt64? = length == .max ? size : UInt64(length) - 12
        var done: UInt64 = 0
        // Some devices send the header as a transfer of its own.
        var ended = total == nil && pending.count > 12 && pending.count < block
        pending = Data(pending.dropFirst(12))
        while true {
            if let total, UInt64(pending.count) >= total - done {
                let rest = Int(total - done)
                try write(Data(pending.prefix(rest)))
                pending = Data(pending.dropFirst(rest))
                progress(total, total)
                break
            }
            try write(pending)
            done += UInt64(pending.count)
            pending = Data()
            progress(done, total)
            if ended {
                if total == nil { break } // without a size, a short packet marks the end
                throw MTPError.usb("transfer ended after \(done) bytes")
            }
            pending = try autoreleasepool { try read(max: block, timeout: 60) }
            ended = pending.count < block && (total == nil || pending.isEmpty)
        }
        _ = try finish(Op.getObject, tx)
    }

    // MARK: Sending

    /// Creates a folder and returns its handle.
    private func createFolder(_ name: String, on storage: Storage, parent: UInt32?) throws -> UInt32 {
        guard storage.isWritable, storage.installTypes == nil else { throw MTPError.usage("'\(storage.name)' is read-only or protected.") }
        var w = Writer()
        w.u32(storage.id); w.u16(0x3001); w.u16(0)
        w.u32(0)
        w.u16(0)
        for _ in 0..<6 { w.u32(0) }
        w.u32(parent ?? 0)
        w.u16(1); w.u32(0); w.u32(0) // association type 1: a plain folder
        w.string(name); w.string(""); w.string(""); w.string("")
        _ = try run(Op.sendInfo, [storage.id, parent ?? Self.root], out: w.data)
        // Ask the device instead of trusting the handle in its reply.
        guard let made = try list(storage, parent: parent).items.first(where: { $0.isFolder && $0.name.lowercased() == name.lowercased() })
        else { throw MTPError.usage("The device did not create the folder '\(name)'.") }
        return made.handle
    }

    /// Like `folder`, but creates what is missing. Returns nil for the top level.
    public func makeFolder(_ storage: Storage, path: String) throws -> UInt32? {
        var parent: UInt32?
        for part in path.split(separator: "/").map(String.init) {
            let hit = try list(storage, parent: parent).items.first { $0.name.lowercased() == part.lowercased() }
            if let hit, !hit.isFolder { throw MTPError.usage("'\(part)' on \(storage.name) is a file, not a folder.") }
            parent = try hit?.handle ?? createFolder(part, on: storage, parent: parent)
        }
        return parent
    }

    public func send(file: URL, as newName: String? = nil, to storage: Storage, parent: UInt32? = nil, progress: (UInt64, UInt64) -> Void) throws {
        let name = (newName ?? file.lastPathComponent).precomposedStringWithCanonicalMapping
        guard storage.isWritable else { throw MTPError.usage("'\(storage.name)' is read-only or protected.") }
        guard name.utf16.count < 255 else { throw MTPError.usage("File name too long: \(name)") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let target = parent ?? Self.root

        if size >= 0xFFFF_FFFF, operations.contains(Op.sendPropList) {
            // The only way to announce a real 64-bit size.
            var w = Writer()
            w.u32(1); w.u32(0); w.u16(0xDC07); w.u16(0xFFFF); w.string(name)
            _ = try run(Op.sendPropList, [storage.id, target, 0x3000, UInt32(size >> 32), UInt32(truncatingIfNeeded: size)], out: w.data)
        } else {
            var w = Writer()
            w.u32(storage.id); w.u16(0x3000); w.u16(0)
            w.u32(UInt32(min(size, 0xFFFF_FFFF)))
            w.u16(0)
            for _ in 0..<6 { w.u32(0) }
            w.u32(parent ?? 0)
            w.u16(0); w.u32(0); w.u32(0)
            w.string(name); w.string(""); w.string(""); w.string("")
            _ = try run(Op.sendInfo, [storage.id, target], out: w.data)
        }

        let tx = try command(Op.sendObject, [])
        let total = size + 12
        var header = Writer()
        header.u32(UInt32(min(total, 0xFFFF_FFFF))); header.u16(2); header.u16(Op.sendObject); header.u32(tx)
        var block = header.data, sent: UInt64 = 0
        progress(0, size)
        // Every block except the last is a full megabyte, so no early short packet ends the transfer.
        while true {
            try autoreleasepool {
                while block.count < Self.chunk, sent < size {
                    let want = Int(min(UInt64(Self.chunk - block.count), size - sent))
                    guard let d = try handle.read(upToCount: want), !d.isEmpty else {
                        throw MTPError.usb("\(name) got shorter during the transfer")
                    }
                    block.append(d)
                    sent += UInt64(d.count)
                }
                try write(block, timeout: 300)
            }
            progress(sent, size)
            block = Data()
            if sent == size { break }
        }
        if total % UInt64(t.maxPacketSize) == 0 { try write(Data(), timeout: 60) }
        // Installing can keep going after the last byte arrived.
        _ = try finish(Op.sendObject, tx, timeout: 900)
    }
}
