import Foundation
import MTPKit
import Observation

/// One request to copy files, in either direction.
@MainActor @Observable final class Transfer: Identifiable {
    enum Kind { case send, install, get }
    enum Phase { case waiting, preparing, copying, finished }
    enum Status: Equatable {
        case waiting, copying, copied, skipped, notCopied
        case failed(String)
    }
    struct File: Identifiable {
        /// Unique across transfers: the list shows them all, and mixes up rows with the same id.
        let id = UUID()
        let name: String
        let size: UInt64?
        var status = Status.waiting
    }

    let kind: Kind
    /// Where the files go: a folder on the device or on this Mac.
    let destination: String
    /// Set when the files are saved on this Mac.
    let folder: URL?
    fileprivate(set) var phase = Phase.waiting
    fileprivate(set) var files: [File] = []
    /// Why nothing more was copied, if the whole transfer ended early.
    fileprivate(set) var problem: String?
    /// Entries in folders that the device could not describe.
    fileprivate(set) var unreadable = 0
    fileprivate(set) var stopsAfterFile = false
    private(set) var stopsNow = false

    // The file being copied
    private(set) var current: Int?
    private(set) var done: UInt64 = 0
    private(set) var total: UInt64?
    /// Bytes per second over the last few seconds.
    private(set) var speed: Double?
    @ObservationIgnored private var samples: [(time: Date, bytes: UInt64)] = []

    init(kind: Kind, destination: String, folder: URL? = nil) {
        self.kind = kind; self.destination = destination; self.folder = folder
    }

    var isActive: Bool { phase != .finished }
    /// Everything has been sent, but the device has not answered yet. Installing can take minutes.
    var isWaitingForDevice: Bool { current != nil && kind != .get && done == total }
    var copied: Int { files.lazy.filter { $0.status == .copied }.count }
    var skipped: Int { files.lazy.filter { $0.status == .skipped }.count }
    var failed: Int { files.lazy.filter { if case .failed = $0.status { true } else { false } }.count }
    var position: Int { (current ?? 0) + 1 }

    /// Nil if the device did not say how large some files are.
    var bytes: (done: UInt64, total: UInt64)? {
        var all: UInt64 = 0, finished: UInt64 = 0
        for (n, f) in files.enumerated() where [.copied, .waiting, .copying].contains(f.status) {
            guard let size = n == current ? total ?? f.size : f.size else { return nil }
            switch f.status {
            case .copied: all += size; finished += size
            case .waiting: all += size
            case .copying: all += size; finished += min(done, size)
            default: break
            }
        }
        return (finished, all)
    }

    var secondsLeft: Double? {
        guard let speed, speed > 0, let bytes else { return nil }
        return Double(bytes.total - bytes.done) / speed
    }

    fileprivate func begin(_ index: Int) {
        current = index
        done = 0
        total = files[index].size
        files[index].status = .copying
        samples = []
    }

    fileprivate func update(_ index: Int, _ bytes: UInt64, _ size: UInt64?) {
        guard current == index else { return }
        done = bytes
        total = size
        let now = Date()
        samples.append((now, bytes))
        samples.removeAll { now.timeIntervalSince($0.time) > 4 }
        if let first = samples.first, now.timeIntervalSince(first.time) > 0.5 {
            speed = Double(bytes - first.bytes) / now.timeIntervalSince(first.time)
        }
    }

    fileprivate func end(_ index: Int, _ status: Status) {
        files[index].status = status
        current = nil
    }

    fileprivate func finish(problem: String? = nil) {
        self.problem = problem
        current = nil
        speed = nil
        for i in files.indices where [.waiting, .copying].contains(files[i].status) { files[i].status = .notCopied }
        phase = .finished
    }

    /// Some devices show an incomplete file with its full size, so sending it again would skip it.
    fileprivate var incomplete: String {
        kind == .send ? "Incomplete. Delete it on the device before you send it again." : "Incomplete"
    }

    func stopAfterFile() { stopsAfterFile = true }
    fileprivate func markStopped() { stopsNow = true }
}

/// Runs transfers and remembers them until they are cleared.
@MainActor @Observable final class Transfers {
    private(set) var all: [Transfer] = []
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var devices: [ObjectIdentifier: Device] = [:]

    var isActive: Bool { all.contains(where: \.isActive) }
    var hasFinished: Bool { all.contains { !$0.isActive } }

    func clearFinished() { all.removeAll { !$0.isActive } }

    /// Sends files to a folder. Folders and files that a storage can't install are reported in the same list.
    func send(_ urls: [URL], to storage: Storage, parent: UInt32?, named destination: String, on device: Device,
              finished: @escaping () -> Void) {
        let t = Transfer(kind: storage.installTypes == nil ? .send : .install, destination: destination)
        var good: [URL] = [], bad: [Transfer.File] = []
        for url in urls {
            if let reason = Self.refusal(url, for: storage) {
                bad.append(.init(name: url.lastPathComponent, size: nil, status: .failed(reason)))
            } else { good.append(url) }
        }
        start(t, on: device, refused: bad, finished: finished) { s in
            // Ask again for the free space: it changes with every transfer.
            guard let now = try s.storages().first(where: { $0.id == storage.id }) else { throw MTPError.usage("The storage is gone.") }
            return try SendJob(good, over: s, to: now, parent: parent)
        }
    }

    func get(_ items: [Item], from storage: Storage, into folder: URL, on device: Device) {
        let name = FileManager.default.displayName(atPath: folder.path)
        let t = Transfer(kind: .get, destination: name, folder: folder)
        start(t, on: device, refused: [], finished: {}) { s in
            try GetJob(items, over: s, from: storage, into: folder)
        }
    }

    /// Why a file can't be sent to a storage, or nil if it can.
    static func refusal(_ url: URL, for storage: Storage) -> String? {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return "Folders can’t be sent yet" }
        if let types = storage.installTypes, !types.contains(url.pathExtension.lowercased()) {
            return "Can’t be installed, only \(types.formatted(.list(type: .and))) files"
        }
        return nil
    }

    /// Ends a transfer at once. The connection does not survive this.
    func stopNow(_ t: Transfer) {
        guard t.isActive else { return }
        t.stopAfterFile()
        guard t.phase == .copying || t.phase == .preparing, let device = devices[ObjectIdentifier(t)] else { return }
        t.markStopped()
        Task { await device.connection.interrupt() }
    }

    private func start(_ t: Transfer, on device: Device, refused: [Transfer.File], finished: @escaping () -> Void,
                       prepare: @escaping (MTPSession) throws -> TransferJob) {
        all.insert(t, at: 0)
        devices[ObjectIdentifier(t)] = device
        t.files = refused
        if activity == nil {
            // Keeps the Mac awake and the app from being ended in the background.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files")
        }
        let previous = device.lastTransfer
        device.lastTransfer = Task {
            await previous?.value
            await run(t, on: device, refused: refused, prepare: prepare)
            devices[ObjectIdentifier(t)] = nil
            if !isActive, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
            await device.refreshAfterTransfer()
            finished()
        }
    }

    private func run(_ t: Transfer, on device: Device, refused: [Transfer.File],
                     prepare: @escaping (MTPSession) throws -> TransferJob) async {
        guard !t.stopsAfterFile else { return t.finish(problem: "The transfer was stopped.") }
        guard device.state == .ready else { return t.finish(problem: "The device is no longer connected.") }
        t.phase = .preparing
        let job: TransferJob
        do {
            job = try await device.connection.run(prepare)
        } catch {
            t.finish(problem: Device.text(error))
            return device.report(error)
        }
        t.files = refused + job.files.map { .init(name: $0.name, size: $0.size) }
        t.unreadable = (job as? GetJob)?.unreadable ?? 0
        t.phase = .copying
        let count = job.files.count
        for n in 0..<count {
            if t.stopsAfterFile { return t.finish(problem: "The transfer was stopped.") }
            let index = refused.count + n
            t.begin(index)
            do {
                let copied = try await device.connection.run { s in
                    var last = Date.distantPast
                    return try job.copy(n, over: s) { done, total in
                        // Often enough to look smooth, rarely enough to cost nothing.
                        guard done == total || Date().timeIntervalSince(last) > 0.1 else { return }
                        last = Date()
                        DispatchQueue.main.async { MainActor.assumeIsolated { t.update(index, done, total) } }
                    }
                }
                t.end(index, copied ? .copied : .skipped)
            } catch let error as ConnectionLost {
                t.end(index, .failed(t.incomplete))
                t.finish(problem: Device.text(error))
                return device.report(error)
            } catch {
                t.end(index, .failed(Device.text(error))) // the connection itself is still fine
            }
        }
        t.finish()
    }
}

private extension Device {
    func refreshAfterTransfer() async { if state == .ready { await refreshStorages() } }
}
