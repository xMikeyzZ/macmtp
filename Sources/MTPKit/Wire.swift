import Foundation

public enum MTPError: Error, CustomStringConvertible {
    case notFound
    case busy(String)
    case usb(String)
    case proto(String)
    case response(op: UInt16, code: UInt16)
    case usage(String)
    case interrupted

    public var description: String {
        switch self {
        case .notFound:
            return "No MTP device found. Check the cable, unlock the device and turn on its file transfer (MTP) mode."
        case .busy(let owner):
            return "The device is in use by another program (\(owner)). Quit it and try again."
        case .usb(let m):
            return "USB error: \(m)\nReconnect the device or restart its MTP mode before trying again."
        case .proto(let m): return "Unexpected reply from the device: \(m)"
        case .response(let op, let code):
            let names: [UInt16: String] = [
                0x2002: "general error", 0x2005: "not supported", 0x2009: "object not found",
                0x200C: "storage full", 0x200E: "storage is read-only", 0x200F: "access denied",
                0x2013: "storage not available", 0x2019: "device busy", 0x201F: "transfer cancelled",
                0xA809: "file too large",
            ]
            return "The device reported: \(names[code] ?? "unknown error") "
                + String(format: "(operation 0x%04X, code 0x%04X)", op, code)
        case .usage(let m): return m
        case .interrupted: return "The transfer was stopped. Restart the device's MTP mode before trying again."
        }
    }
}

/// Appends little-endian values, as MTP expects.
public struct Writer {
    public var data = Data()
    public init() {}
    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func u16(_ v: UInt16) { for i in 0..<2 { data.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
    public mutating func u32(_ v: UInt32) { for i in 0..<4 { data.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
    public mutating func u64(_ v: UInt64) { for i in 0..<8 { data.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
    /// MTP string: length in UTF-16 units including the terminator, then UTF-16LE.
    public mutating func string(_ s: String) {
        let units = Array(s.utf16)
        guard !units.isEmpty else { return u8(0) }
        precondition(units.count < 255)
        u8(UInt8(units.count + 1))
        units.forEach { u16($0) }
        u16(0)
    }
}

/// Bounds-checked little-endian reader; device data is never trusted to be well-formed.
public struct Reader {
    let bytes: [UInt8]
    var pos = 0
    public init(_ d: Data) { bytes = [UInt8](d) }

    mutating func take(_ n: Int) throws -> UInt64 {
        guard bytes.count - pos >= n else { throw MTPError.proto("data too short") }
        var v: UInt64 = 0
        for i in 0..<n { v |= UInt64(bytes[pos + i]) << (8 * i) }
        pos += n
        return v
    }
    public mutating func u8() throws -> UInt8 { UInt8(try take(1)) }
    public mutating func u16() throws -> UInt16 { UInt16(try take(2)) }
    public mutating func u32() throws -> UInt32 { UInt32(try take(4)) }
    public mutating func u64() throws -> UInt64 { try take(8) }
    public mutating func string() throws -> String {
        let n = Int(try u8())
        var units: [UInt16] = []
        for _ in 0..<n { units.append(try u16()) }
        if units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }
    public mutating func array16() throws -> [UInt16] {
        let n = Int(try u32())
        guard n <= (bytes.count - pos) / 2 else { throw MTPError.proto("list too long") }
        return try (0..<n).map { _ in try u16() }
    }
    public mutating func array32() throws -> [UInt32] {
        let n = Int(try u32())
        guard n <= (bytes.count - pos) / 4 else { throw MTPError.proto("list too long") }
        return try (0..<n).map { _ in try u32() }
    }
}
