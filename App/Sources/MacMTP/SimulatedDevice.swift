import Foundation
import MTPKit

/// A pretend device with a small file system, for trying and photographing every state without hardware:
/// `MacMTP --simulate phone`. It speaks the real protocol, so everything above the USB cable is the real code.
final class SimulatedDevice: Transport {
    struct Entry { let handle: UInt32, name: String, size: UInt32, folder: Bool, parent: UInt32, storage: UInt32, date: String, refuses: Bool }
    struct Volume { let id: UInt32, name: String, capacity: UInt64, free: UInt64 }

    let maxPacketSize = 512
    let quirks: Quirks
    let name: String
    var volumes: [Volume]
    var entries: [Entry] = []
    /// Bytes per second.
    var speed = 38e6
    /// How long the device takes to answer after the last byte.
    var settling = 0.3
    var breaksAfter: Int?

    private var replies: [Data] = [], sending: UInt64 = 0, tx: UInt32 = 0
    private var receiving = false, received: UInt64 = 0, incoming = Data()
    private var announced: (name: String, size: UInt32, storage: UInt32, parent: UInt32)?
    private let lock = NSLock()
    private var aborted = false

    init(name: String, quirks: Quirks = .standard, volumes: [Volume]) {
        self.name = name; self.quirks = quirks; self.volumes = volumes
    }

    @discardableResult
    func add(_ name: String, _ size: UInt32? = nil, in parent: UInt32 = 0, on storage: UInt32 = 1, date: String = "", refuses: Bool = false) -> UInt32 {
        let handle = UInt32(entries.count + 1)
        entries.append(Entry(handle: handle, name: name, size: size ?? 0, folder: size == nil, parent: parent, storage: storage, date: date, refuses: refuses))
        return handle
    }

    /// Starts over, like a device whose MTP mode was restarted.
    func close() {
        lock.lock(); aborted = false; lock.unlock()
        replies = []; sending = 0; receiving = false; incoming = Data(); breaksAfter = nil
    }
    func abort() { lock.lock(); aborted = true; lock.unlock() }

    private func wait(_ seconds: Double) throws {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            lock.lock(); let stop = aborted; lock.unlock()
            if stop { throw MTPError.usb("aborted") }
            Thread.sleep(forTimeInterval: min(0.05, max(0, end.timeIntervalSinceNow)))
        } while Date() < end
    }

    private func reply(_ type: UInt16, _ code: UInt16, _ body: Data = Data()) {
        var w = Writer(); w.u32(UInt32(12 + body.count)); w.u16(type); w.u16(code); w.u32(tx)
        replies.append(w.data + body)
    }

    func read(max: Int, timeout: TimeInterval) throws -> Data {
        if sending > 0, replies.isEmpty {
            let n = min(UInt64(max), sending)
            try wait(Double(n) / speed)
            sending -= n
            if sending == 0 { reply(3, 0x2001) }
            return Data(count: Int(n))
        }
        guard !replies.isEmpty else { throw MTPError.usb("nothing to read") }
        return replies.removeFirst()
    }

    func write(_ d: Data, timeout: TimeInterval) throws {
        if receiving {
            try wait(Double(d.count) / speed)
            received += UInt64(d.count)
            if let limit = breaksAfter, received > UInt64(limit) { throw MTPError.usb("the device was unplugged") }
            guard d.count % maxPacketSize != 0 || d.isEmpty else { return }
            receiving = false
            try wait(settling)
            if let a = announced, a.storage < 5 || quirks == .standard { add(a.name, a.size, in: a.parent, on: a.storage) }
            return reply(3, 0x2001)
        }
        incoming.append(d)
        guard d.isEmpty || d.count % maxPacketSize != 0 else { return }
        let message = incoming
        incoming = Data()
        try handle(message)
    }

    private func handle(_ m: Data) throws {
        var r = Reader(m)
        _ = try r.u32(); let type = try r.u16(), op = try r.u16(); tx = try r.u32()
        var p: [UInt32] = []
        if type == 1 { while let v = try? r.u32() { p.append(v) } }
        var w = Writer()
        switch op {
        case 0x1001:
            w.u16(100); w.u32(6); w.u16(100); w.string(""); w.u16(0)
            for _ in 0..<5 { w.u32(0) }
            w.string("Simulated"); w.string(name)
        case 0x1004: w.u32(UInt32(volumes.count)); volumes.forEach { w.u32($0.id) }
        case 0x1005:
            guard let v = volumes.first(where: { $0.id == p.first }) else { return reply(3, 0x2008) }
            w.u16(3); w.u16(2); w.u16(0); w.u64(v.capacity); w.u64(v.free); w.u32(0); w.string(v.name); w.string("")
        case 0x1007:
            let parent = p[2] == .max ? 0 : p[2]
            let found = entries.filter { $0.storage == p[0] && $0.parent == parent }
            w.u32(UInt32(found.count)); found.forEach { w.u32($0.handle) }
        case 0x1008:
            guard let e = entries.first(where: { $0.handle == p.first }) else { return reply(3, 0x2009) }
            w.u32(e.storage); w.u16(e.folder ? 0x3001 : 0x3000); w.u16(0); w.u32(e.size); w.u16(0)
            for _ in 0..<7 { w.u32(0) }
            w.u16(0); w.u32(0); w.u32(0); w.string(e.name); w.string(""); w.string(e.date)
        case 0x1009:
            guard let e = entries.first(where: { $0.handle == p.first }), !e.refuses else { return reply(3, 0x200F) }
            var h = Writer(); h.u32(e.size + 12); h.u16(2); h.u16(op); h.u32(tx)
            replies.append(h.data)
            sending = UInt64(e.size)
            if e.size == 0 { reply(3, 0x2001) }
            return
        case 0x100C where type == 1: announced = ("", 0, p[0], p[1] == .max ? 0 : p[1]); return
        case 0x100C:
            _ = try r.u32(); _ = try r.u16(); _ = try r.u16()
            let size = try r.u32()
            _ = try r.u16()
            for _ in 0..<7 { _ = try r.u32() }
            _ = try r.u16(); _ = try r.u32(); _ = try r.u32()
            announced?.name = try r.string(); announced?.size = size
            return reply(3, 0x2001)
        case 0x100D: receiving = true; received = 0; return
        default: return reply(3, 0x2001)
        }
        reply(2, op, w.data); reply(3, 0x2001)
    }
}

extension SimulatedDevice {
    static func phone() -> SimulatedDevice {
        let d = SimulatedDevice(name: "Pixel 8", volumes: [
            Volume(id: 1, name: "Internal shared storage", capacity: 128_000_000_000, free: 41_300_000_000),
            Volume(id: 2, name: "SD card", capacity: 64_000_000_000, free: 12_800_000_000),
        ])
        for n in ["Alarms", "Android", "Audiobooks", "Documents", "Movies", "Pictures", "Podcasts", "Ringtones"] { d.add(n, date: "20260311T091500") }
        let dcim = d.add("DCIM", date: "20261224T183000"), music = d.add("Music", date: "20261102T200400"), down = d.add("Download", date: "20261219T114200")
        let camera = d.add("Camera", in: dcim, date: "20261224T183000")
        d.add("Screenshots", in: dcim, date: "20261220T080100")
        for n in 0..<48 {
            let video = n % 9 == 4
            let day = String(format: "202612%02d", 1 + n / 2), time = String(format: "%02d%02d%02d", 8 + n % 12, n * 7 % 60, n * 13 % 60)
            d.add("PXL_\(day)_\(time)" + (video ? ".mp4" : ".jpg"), video ? 84_000_000 + UInt32(n) * 3_100_000 : 2_900_000 + UInt32(n * 7919 % 2300) * 1000,
                  in: camera, date: "\(day)T\(time)")
        }
        d.add(".thumbnails", in: camera, date: "20261224T183000")
        d.add("Boarding pass Vienna.pdf", 214_000, in: down, date: "20261219T114200")
        d.add("Recipe Vanillekipferl.pdf", 1_830_000, in: down, date: "20261212T193300")
        d.add("Offline map Austria.zip", 640_000_000, in: down, date: "20261130T160000")
        d.add("Locked report.pdf", 90_000, in: down, date: "20261130T160000", refuses: true)
        for n in ["Harbour Lights", "Slow Trains", "Winter Garden"] { d.add(n, in: music, date: "20261102T200400") }
        d.add(".trashed-1735.jpg", 3_000_000, date: "20261001T100000")
        return d
    }

    static func console() -> SimulatedDevice {
        let d = SimulatedDevice(name: "Switch", quirks: .dbi, volumes: [
            Volume(id: 1, name: "1: SD Card", capacity: 255_800_000_000, free: 96_400_000_000),
            Volume(id: 2, name: "2: Nand USER", capacity: 27_900_000_000, free: 8_100_000_000),
            Volume(id: 3, name: "3: Nand SYSTEM", capacity: 2_680_000_000, free: 1_900_000_000),
            Volume(id: 5, name: "5: SD Card install", capacity: 255_800_000_000, free: 96_400_000_000),
            Volume(id: 6, name: "6: NAND install", capacity: 27_900_000_000, free: 8_100_000_000),
            Volume(id: 7, name: "7: Saves", capacity: 0, free: 0),
        ])
        d.settling = 4
        for n in ["atmosphere", "bootloader", "config", "switch"] { d.add(n) }
        d.add("hbmenu.nro", 1_420_000)
        d.add("Contents", on: 3)
        return d
    }
}

/// Stands in for the USB port. The scenario decides what is connected.
@MainActor final class SimulatedSource: DeviceSource {
    static let scenarios = ["none", "connecting", "busy", "failed", "locked", "phone", "folder", "empty", "console", "install", "readonly",
                            "sending", "installing", "finished", "stopped", "unplug"]
    let scenario: String
    private var changed: () -> Void = {}
    private var isPlugged = true

    init(_ scenario: String) { self.scenario = scenario }

    func devices() -> [FoundDevice] {
        guard isPlugged, scenario != "none" else { return [] }
        let isConsole = ["console", "install", "readonly", "installing"].contains(scenario)
        let device: SimulatedDevice = isConsole ? .console() : .phone()
        if scenario == "locked" { device.volumes = [] }
        if scenario == "stopped" { device.breaksAfter = 20_000_000 }
        let scenario = scenario
        return [FoundDevice(id: 1, name: device.name, owner: { scenario == "busy" ? "pid 1234, OpenMTP" : nil }) {
            if scenario == "connecting" { Thread.sleep(forTimeInterval: 600) }
            Thread.sleep(forTimeInterval: 0.2)
            if scenario == "failed" { throw MTPError.usb("no reply (the operation timed out)") }
            return try MTPSession(device)
        }]
    }

    func watch(_ changed: @escaping () -> Void) { self.changed = changed }

    /// Brings the app into the state the scenario is about.
    func play(in model: AppModel) async {
        if scenario == "unplug" {
            try? await Task.sleep(for: .seconds(4))
            isPlugged = false
            return changed()
        }
        while model.device?.state != .ready || model.storage == nil {
            guard !["none", "connecting", "busy", "failed", "locked"].contains(scenario) else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        func open(_ names: String...) async {
            for name in names {
                while !model.rows.contains(where: { $0.name == name }) { try? await Task.sleep(for: .milliseconds(20)) }
                model.open(Set(model.rows.filter { $0.name == name }.map(\.id)))
            }
        }
        switch scenario {
        case "folder", "sending": await open("DCIM", "Camera")
        case "empty": await open("Movies")
        case "finished": await open("Download")
        case "stopped": await open("Music")
        case "install", "installing": model.go(to: Location(device: 1, storage: 5))
        case "readonly": model.go(to: Location(device: 1, storage: 3))
        default: return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacMTP simulation")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String, _ size: UInt64) -> URL {
            let url = folder.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let h = try? FileHandle(forWritingTo: url)
            try? h?.truncate(atOffset: size) // sparse, takes no space
            try? h?.close()
            return url
        }
        while model.rows.isEmpty, ["sending", "finished"].contains(scenario) { try? await Task.sleep(for: .milliseconds(20)) }
        switch scenario {
        case "sending":
            model.send([file("Ski trip 2026.mov", 24_000_000), file("Ski trip 2026 (long version).mov", 2_900_000_000),
                        file("Lift tickets.pdf", 380_000), file("Hut booking.pdf", 120_000)])
        case "installing": model.send([file("Homebrew Tool 1.2.nsp", 12_000_000), file("Notes.txt", 10)])
        case "stopped": model.send([file("Harbour.flac", 12_000_000), file("Slow Trains.flac", 38_000_000), file("Garden.flac", 30_000_000)])
        case "finished":
            _ = file("Boarding pass Vienna.pdf", 5)
            model.selection = Set(model.rows.filter { !$0.name.hasSuffix(".zip") }.map(\.id))
            model.get(model.rows.filter { !$0.name.hasSuffix(".zip") }.map(\.item), into: folder)
        default: break
        }
    }
}
