import Foundation
import MTPKit
import Observation

/// A connected device, before it is opened. Lets simulated devices take the place of real ones.
struct FoundDevice {
    let id: UInt64
    let name: String
    /// The program that is using it right now.
    let owner: () -> String?
    let open: () throws -> MTPSession
}

@MainActor protocol DeviceSource: AnyObject {
    func devices() -> [FoundDevice]
    /// Calls `changed` whenever a device is plugged in or removed.
    func watch(_ changed: @escaping () -> Void)
}

final class USBSource: DeviceSource {
    private var watcher: USBWatcher?

    func devices() -> [FoundDevice] {
        USBTransport.devices().map { d in
            FoundDevice(id: d.id, name: d.name, owner: { d.owner }) { try MTPSession(try USBTransport(d)) }
        }
    }
    func watch(_ changed: @escaping () -> Void) { watcher = USBWatcher(changed: changed) }
}

@MainActor @Observable final class Device: Identifiable {
    enum State: Equatable {
        case connecting, ready, disconnected
        /// Another program is using the device.
        case busy(String)
        case failed(String)
        /// A transfer broke off, so the device has to start over.
        case needsRestart(String)
    }

    let id: UInt64
    private(set) var name: String
    private(set) var state = State.connecting
    private(set) var storages: [Storage] = []
    @ObservationIgnored let connection = Connection()
    @ObservationIgnored private let found: FoundDevice
    /// Transfers for one device run one after another; this is the last one in line.
    @ObservationIgnored var lastTransfer: Task<Void, Never>?

    init(_ found: FoundDevice) {
        self.found = found
        id = found.id
        name = found.name
    }

    func storage(_ id: UInt32?) -> Storage? { storages.first { $0.id == id } }

    func connect() async {
        state = .connecting
        if let owner = found.owner() { state = .busy(Self.program(owner)); return }
        do {
            let reported = try await connection.open(found.open)
            if !reported.isEmpty { name = reported }
            storages = try await connection.run { try $0.storages() }
            state = .ready
        } catch {
            await connection.close()
            let cause = (error as? ConnectionLost)?.reason ?? error
            if case MTPError.busy(let owner) = cause { state = .busy(Self.program(owner)) } else { state = .failed(Self.text(cause)) }
        }
    }

    func disconnect() async {
        await connection.close()
        storages = []
        state = .disconnected
    }

    /// Notices without being asked when another program lets go of the device, or when a phone is unlocked.
    func check() async {
        switch state {
        case .busy where found.owner() == nil: await connect()
        case .ready where storages.isEmpty: await refreshStorages()
        default: break
        }
    }

    func refreshStorages() async {
        do { storages = try await connection.run { try $0.storages() } } catch { report(error) }
    }

    /// Changes the state if the connection is gone. Other errors don't affect the device.
    func report(_ error: Error) {
        guard let lost = error as? ConnectionLost, state == .ready else { return }
        storages = []
        state = .needsRestart(Self.text(lost.reason))
    }

    /// The system describes the owner as "pid 1234, OpenMTP".
    static func program(_ owner: String) -> String {
        owner.replacingOccurrences(of: #"^pid \d+,\s*"#, with: "", options: .regularExpression)
    }

    static func text(_ error: Error) -> String {
        switch (error as? ConnectionLost)?.reason ?? error {
        case MTPError.interrupted: return "The transfer was stopped."
        case MTPError.usb(let detail): return "The connection broke off: \(detail)."
        case let e as MTPError: // the numbers in brackets only help in a terminal
            return e.description.replacingOccurrences(of: #" \(operation 0x.*\)$"#, with: "", options: .regularExpression)
        case let e: return e.localizedDescription
        }
    }
}
