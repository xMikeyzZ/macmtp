import Foundation
import IOKit
import IOUSBHost

public protocol Transport: AnyObject {
    var maxPacketSize: Int { get }
    var quirks: Quirks { get }
    func write(_ data: Data, timeout: TimeInterval) throws
    func read(max: Int, timeout: TimeInterval) throws -> Data
    func close()
    /// Makes a blocked read or write fail at once. Called from another thread.
    func abort()
}

public extension Transport {
    func abort() {}
}

/// A connected MTP device that has not been opened yet.
public final class USBDevice {
    public let name: String
    public let vendorID: Int
    /// Stays the same as long as the device is connected, and is never reused before the Mac restarts.
    public let id: UInt64
    let service: io_service_t
    init(name: String, vendorID: Int, service: io_service_t) {
        self.name = name; self.vendorID = vendorID; self.service = service
        var entry: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(service, &entry)
        id = entry
    }
    deinit { IOObjectRelease(service) }

    /// The program that is using the device right now.
    public var owner: String? { USBTransport.property(service, "UsbExclusiveOwner") as? String }
}

public final class USBTransport: Transport {
    static let apple = 0x05AC

    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    public let maxPacketSize: Int
    public let quirks: Quirks

    /// Opens the MTP interface of a connected device.
    public init(_ device: USBDevice) throws {
        let service = device.service
        quirks = Quirks(vendorID: device.vendorID)
        if let owner = device.owner { throw MTPError.busy(owner) }
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        } catch {
            throw MTPError.usb("could not open the connection (\(error.localizedDescription))")
        }
        // Walk the configuration descriptor for this interface's bulk endpoints.
        let config = interface.configurationDescriptor
        let wanted = interface.interfaceDescriptor.pointee.bInterfaceNumber
        let raw = UnsafeRawPointer(config)
        let total = Int(UInt16(littleEndian: config.pointee.wTotalLength))
        var offset = 0, active = false
        var inAddr: Int?, outAddr: Int?, packet = 512
        while offset + 2 <= total {
            let len = Int(raw.load(fromByteOffset: offset, as: UInt8.self))
            let type = raw.load(fromByteOffset: offset + 1, as: UInt8.self)
            guard len >= 2, offset + len <= total else { break }
            func byte(_ i: Int) -> UInt8 { raw.load(fromByteOffset: offset + i, as: UInt8.self) }
            if type == 4, len >= 9 { active = byte(2) == wanted && byte(3) == 0 }
            if type == 5, len >= 7, active, byte(3) & 3 == 2 {
                if byte(2) & 0x80 != 0 { inAddr = Int(byte(2)) } else {
                    outAddr = Int(byte(2))
                    packet = (Int(byte(4)) | Int(byte(5)) << 8) & 0x7FF
                }
            }
            offset += len
        }
        guard let i = inAddr, let o = outAddr, packet > 0 else {
            interface.destroy()
            throw MTPError.usb("MTP endpoints not found")
        }
        do {
            input = try interface.copyPipe(withAddress: i)
            output = try interface.copyPipe(withAddress: o)
        } catch {
            interface.destroy()
            throw MTPError.usb(error.localizedDescription)
        }
        maxPacketSize = packet
    }

    fileprivate static func property(_ s: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// Lists connected MTP devices without opening them.
    public static func devices() -> [USBDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [USBDevice] = []
        while case let s = IOIteratorNext(iterator), s != 0 {
            func int(_ k: String) -> Int? { (property(s, k) as? NSNumber)?.intValue }
            let vendor = int("idVendor") ?? 0, cls = int("bInterfaceClass")
            let standard = cls == 6 && int("bInterfaceSubClass") == 1 && int("bInterfaceProtocol") == 1
            // Many Android phones use a vendor-specific class and only say "MTP" in the name.
            let named = cls == 255 && (property(s, "kUSBString") as? String)?.uppercased().contains("MTP") == true
            // iPhones look like cameras here but don't speak MTP.
            guard vendor != apple, standard || named else { IOObjectRelease(s); continue }
            let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let name = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "USB Product Name" as CFString, kCFAllocatorDefault, options) as? String
            found.append(USBDevice(name: name ?? "Unknown device", vendorID: vendor, service: s))
        }
        return found
    }

    public func write(_ data: Data, timeout: TimeInterval) throws {
        let buffer = NSMutableData(data: data)
        var sent = 0
        do {
            try output.__sendIORequest(with: buffer, bytesTransferred: &sent, completionTimeout: timeout)
        } catch { throw MTPError.usb("sending failed (\(error.localizedDescription))") }
        guard sent == data.count else { throw MTPError.usb("only \(sent) of \(data.count) bytes sent") }
    }

    public func read(max: Int, timeout: TimeInterval) throws -> Data {
        guard let buffer = NSMutableData(length: max) else { throw MTPError.usb("out of memory") }
        var got = 0
        do {
            try input.__sendIORequest(with: buffer, bytesTransferred: &got, completionTimeout: timeout)
        } catch { throw MTPError.usb("no reply (\(error.localizedDescription))") }
        return Data(bytes: buffer.bytes, count: got)
    }

    public func close() { interface.destroy() }

    public func abort() {
        try? input.__abort(with: .synchronous)
        try? output.__abort(with: .synchronous)
    }
}

/// Reports when USB devices are plugged in or removed.
public final class USBWatcher {
    private let port = IONotificationPortCreate(kIOMainPortDefault)
    private var iterators: [io_iterator_t] = []
    private let changed: () -> Void

    /// Calls `changed` on the main queue after every change, until the watcher is released.
    public init(changed: @escaping () -> Void) {
        self.changed = changed
        IONotificationPortSetDispatchQueue(port, .main)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for kind in [kIOMatchedNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostInterface"), { me, iterator in
                USBWatcher.drain(iterator)
                Unmanaged<USBWatcher>.fromOpaque(me!).takeUnretainedValue().changed()
            }, me, &iterator)
            guard result == KERN_SUCCESS else { continue }
            Self.drain(iterator) // notifications only start once the iterator is empty
            iterators.append(iterator)
        }
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        IONotificationPortDestroy(port)
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }
    }
}
