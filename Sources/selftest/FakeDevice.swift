import Foundation
import MTPKit

var quiet = false

func check(_ ok: Bool, _ what: String) {
    if !quiet || !ok { print((ok ? "ok    " : "FAIL  ") + what) }
    if !ok { exit(1) }
}

/// A pretend device: reassembles USB transfers by the short-packet rule and answers like an MTP device.
final class FakeDevice: Transport {
    let maxPacketSize = 512
    var quirks = Quirks.dbi
    var replies: [Data] = [], inbox = Data(), current: (op: UInt16, tx: UInt32, p: [UInt32])?
    var received: [String: Data] = [:], name = "", announced: UInt32 = 0
    var refuse = false, content = Data("0123456789 0123456789 0123456789 012345678".utf8)

    func read(max: Int, timeout: TimeInterval) throws -> Data {
        guard !replies.isEmpty else { throw MTPError.usb("test: nothing to read") }
        return replies.removeFirst()
    }
    func close() {}
    func write(_ d: Data, timeout: TimeInterval) throws {
        inbox.append(d)
        if d.isEmpty || d.count % maxPacketSize != 0 { let m = inbox; inbox = Data(); try handle(m) }
    }
    func reply(_ type: UInt16, _ code: UInt16, _ body: Data = Data()) {
        var w = Writer(); w.u32(UInt32(12 + body.count)); w.u16(type); w.u16(code); w.u32(current!.tx)
        let all = w.data + body
        // Header and body as separate transfers, then a zero-length packet: both are legal.
        if type == 2 { replies += [all.prefix(12), Data(all.dropFirst(12)), Data()] } else { replies.append(all) }
    }
    func handle(_ m: Data) throws {
        var r = Reader(m)
        let len = try r.u32(), type = try r.u16(), op = try r.u16(), tx = try r.u32()
        check(Int(len) == m.count, String(format: "packet length (0x%04X, type %d)", op, type))
        if type == 1 {
            var p: [UInt32] = []
            for _ in 0..<(m.count - 12) / 4 { p.append(try r.u32()) }
            current = (op, tx, p)
            if op == 0x100C || op == 0x100D { return } // data phase follows
        }
        var w = Writer()
        switch op {
        case 0x1001:
            w.u16(100); w.u32(6); w.u16(100); w.string(""); w.u16(0)
            w.u32(1); w.u16(0x1001)
            for _ in 0..<4 { w.u32(0) }
            w.string("Nintendo"); w.string("Switch")
        case 0x1004: w.u32(3); w.u32(1); w.u32(3); w.u32(5)
        case 0x1005:
            w.u16(3); w.u16(2); w.u16(0); w.u64(1000); w.u64(500); w.u32(0)
            w.string([1: "1: SD Card", 3: "3: Nand SYSTEM", 5: "5: SD Card install"][current!.p[0]]!); w.string("")
        case 0x1009:
            if current!.p[0] != 10 { return reply(3, 0x200F) }
            w.data = content
        case 0x9803: w.u64(UInt64(content.count))
        case 0x1007: w.u32(3); w.u32(10); w.u32(11); w.u32(12)
        case 0x1008:
            let h = current!.p[0]
            if h == 12 { return reply(3, 0x2002) } // one broken entry
            w.u32(1); w.u16(h == 10 ? 0x3000 : 0x3001); w.u16(0); w.u32(42); w.u16(0)
            for _ in 0..<7 { w.u32(0) }
            w.u16(0); w.u32(0); w.u32(0); w.string(h == 10 ? "übung.txt" : "switch")
            w.string(""); w.string(h == 10 ? "20261224T183000Z" : "19700101T000000")
        case 0x100C:
            if refuse { return reply(3, 0x200C) }
            _ = try r.u32(); _ = try r.u16(); _ = try r.u16(); announced = try r.u32(); _ = try r.u16()
            for _ in 0..<7 { _ = try r.u32() }
            _ = try r.u16(); _ = try r.u32(); _ = try r.u32(); name = try r.string()
            return reply(3, 0x2001)
        case 0x100D: received[name] = Data(m.dropFirst(12)); return reply(3, 0x2001)
        default: return reply(3, 0x2001)
        }
        reply(2, op, w.data); reply(3, 0x2001)
    }
}


/// Carries files over 4 GB without storing them, to check sizes that don't fit into 32 bits.
final class HugeDevice: Transport {
    let maxPacketSize = 512, quirks = Quirks.standard, modern: Bool, fileSize: UInt64
    var replies: [Data] = [], streaming = false, left: UInt64 = 0, endMarker = false
    var got: UInt64 = 0, header = Data(), announced: UInt64 = 0, tx: UInt32 = 0
    static let zeros = Data(count: 1 << 19)
    init(modern: Bool, fileSize: UInt64) { self.modern = modern; self.fileSize = fileSize }
    func close() {}
    func reply(_ type: UInt16, _ code: UInt16, _ body: Data = Data()) {
        var w = Writer(); w.u32(UInt32(12 + body.count)); w.u16(type); w.u16(code); w.u32(tx)
        replies.append(w.data + body)
    }
    func read(max: Int, timeout: TimeInterval) throws -> Data {
        if !replies.isEmpty { return replies.removeFirst() }
        if left > 0 {
            let n = min(UInt64(max), left); left -= n
            if left == 0 {
                endMarker = n % 512 == 0 && n == UInt64(max)
                if !endMarker { reply(3, 0x2001) }
            }
            return n == UInt64(Self.zeros.count) ? Self.zeros : Data(count: Int(n))
        }
        guard endMarker else { throw MTPError.usb("test: nothing to read") }
        endMarker = false; reply(3, 0x2001)
        return Data()
    }
    func write(_ d: Data, timeout: TimeInterval) throws {
        if streaming {
            if got == 0 { header = Data(d.prefix(12)) }
            got += UInt64(d.count)
            if d.count % 512 != 0 || d.isEmpty { streaming = false; reply(3, 0x2001) }
            return
        }
        var r = Reader(d)
        _ = try r.u32(); let type = try r.u16(), op = try r.u16(); tx = try r.u32()
        if type == 2 { return reply(3, 0x2001) }
        var w = Writer()
        switch op {
        case 0x1001:
            w.u16(100); w.u32(6); w.u16(100); w.string(""); w.u16(0)
            w.u32(modern ? 2 : 0)
            if modern { w.u16(0x9808); w.u16(0x9803) }
            for _ in 0..<4 { w.u32(0) }
            w.string("Test"); w.string("Huge")
            reply(2, op, w.data); reply(3, 0x2001)
        case 0x9808: for _ in 0..<3 { _ = try r.u32() }; announced = UInt64(try r.u32()) << 32 | UInt64(try r.u32())
        case 0x9803: w.u64(fileSize); reply(2, op, w.data); reply(3, 0x2001)
        case 0x1009: w.u32(.max); w.u16(2); w.u16(op); w.u32(tx); replies.append(w.data); left = fileSize
        case 0x100D: streaming = true; got = 0
        case 0x100C: break
        default: reply(3, 0x2001)
        }
    }
}
