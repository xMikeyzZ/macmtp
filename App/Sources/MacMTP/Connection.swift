import Foundation
import MTPKit

/// The device and the Mac lost track of each other, so the session is closed.
struct ConnectionLost: Error { let reason: Error }

/// Owns the session with one device. `MTPSession` is synchronous and not thread-safe, so everything that talks
/// to the device goes through one serial queue. Work is done in small pieces, one file or one folder at a time,
/// so that a folder can be opened between two files of a long transfer.
final class Connection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacMTP.device", qos: .userInitiated)
    private let lock = NSLock()
    private var session: MTPSession? // changed on the queue, read under the lock
    private var interrupted = false // only used on the queue

    private var current: MTPSession? {
        get { lock.lock(); defer { lock.unlock() }; return session }
        set { lock.lock(); session = newValue; lock.unlock() }
    }

    func open(_ open: @escaping () throws -> MTPSession) async throws -> String {
        try await onQueue {
            let s = try open()
            self.current = s
            self.interrupted = false
            return s.deviceName
        }
    }

    func run<T>(_ work: @escaping (MTPSession) throws -> T) async throws -> T {
        try await onQueue {
            guard let s = self.current else { throw ConnectionLost(reason: self.interrupted ? MTPError.interrupted : MTPError.notFound) }
            do { return try work(s) } catch {
                guard !s.isInSync else { throw error }
                self.closeNow()
                throw ConnectionLost(reason: error)
            }
        }
    }

    func close() async { try? await onQueue { self.closeNow() } }

    /// Breaks off a running operation. Asks again until it is really over, because the device
    /// could have been between two USB requests the first time.
    func interrupt() async {
        while let s = current {
            await Task.detached { s.interrupt() }.value
            queue.async { self.interrupted = true; self.closeNow() }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func closeNow() {
        current?.close()
        current = nil
    }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result(catching: work)) }
        }
    }
}
