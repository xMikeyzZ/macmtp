import Foundation
import MTPKit
import Testing
@testable import MacMTP

/// Runs the app's model against simulated devices, without a window.
@MainActor @Suite(.serialized) struct ModelTests {
    final class Source: DeviceSource {
        var found: [FoundDevice]
        var changed: () -> Void = {}
        init(_ d: SimulatedDevice, owner: @escaping () -> String? = { nil }) {
            found = [FoundDevice(id: 7, name: d.name, owner: owner) { try MTPSession(d) }]
        }
        func devices() -> [FoundDevice] { found }
        func watch(_ changed: @escaping () -> Void) { self.changed = changed }
    }

    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func file(_ name: String, _ size: Int) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(count: size).write(to: url)
        return url
    }

    func wait(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), what)
    }

    func open(_ d: SimulatedDevice, _ path: String...) async throws -> AppModel {
        d.speed = 1e9
        d.settling = 0
        let model = AppModel(source: Source(d))
        model.start()
        for name in path {
            try await wait("folder \(name) appears") { model.rows.contains { $0.name == name } }
            model.open([model.rows.first { $0.name == name }!.id])
        }
        try await wait("listing is loaded") { if case .loaded = model.listing { return true } else { return false } }
        return model
    }

    @Test func navigation() async throws {
        let m = try await open(.phone(), "DCIM", "Camera")
        #expect(m.placeName == "Camera" && m.rows.count == 48 && m.hiddenCount == 1)
        m.goUp()
        try await wait("up") { m.placeName == "DCIM" && m.rows.count == 2 }
        #expect(m.rows.first { m.selection.contains($0.id) }?.name == "Camera")
        m.goBack()
        try await wait("back") { m.placeName == "Camera" && m.rows.count == 48 }
        #expect(m.canGoForward)
        m.sortOrder = [KeyPathComparator(\Row.size, order: .reverse)]
        #expect(m.rows[0].size >= m.rows[1].size)
    }

    @Test func sendSkipsAndReports() async throws {
        let m = try await open(.phone(), "Download")
        let sub = folder.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        m.send([sub, try file("new.txt", 2_000_000), try file("boarding pass vienna.PDF", 5)])
        let t = m.transfers.all[0]
        try await wait("finished") { !t.isActive }
        #expect(t.files.map(\.status) == [.failed("Folders can’t be sent yet"), .copied, .skipped])
        // The list shows the files of all transfers. Shared ids made it show the wrong ones.
        m.send([folder.appendingPathComponent("new.txt")])
        try await wait("second transfer finished") { !m.transfers.isActive }
        let ids = m.transfers.all.flatMap(\.files).map(\.id)
        #expect(ids.count == 4 && Set(ids).count == 4)
        try await wait("the new file shows up") { m.rows.contains { $0.name == "new.txt" } }
    }

    @Test func getFoldersAndRefusals() async throws {
        let m = try await open(.phone())
        m.get(m.rows.filter { $0.name == "Download" }.map(\.item).map { $0 }, into: folder)
        let t = m.transfers.all[0]
        try await wait("finished") { !t.isActive }
        #expect(t.copied == 3 && t.files.count == 4 && m.device?.state == .ready)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Download").path).count == 3)
        m.get(m.rows.filter { $0.name == "Download" }.map(\.item), into: folder)
        try await wait("finished again") { !m.transfers.isActive }
        #expect(m.transfers.all[0].skipped == 3)
    }

    @Test func transfersWaitForEachOther() async throws {
        let d = SimulatedDevice.phone()
        let m = try await open(d, "Movies")
        d.speed = 20e6
        let clip = try file("clip.mov", 6_000_000)
        m.send([clip])
        m.send([clip])
        #expect(m.transfers.all.map(\.phase) == [.waiting, .waiting])
        m.goUp() // a folder can be opened while files are being copied
        try await wait("both are done") { !m.transfers.isActive }
        #expect(m.transfers.all[1].copied == 1 && m.transfers.all[0].skipped == 1)
        #expect(m.placeName == "Internal shared storage" && !m.rows.isEmpty)
    }

    @Test func protectedStorages() async throws {
        let m = try await open(.console())
        m.go(to: Location(device: 7, storage: 3))
        #expect(!m.canSend)
        m.send([try file("a.txt", 1)])
        #expect(m.transfers.all.isEmpty)
        m.go(to: Location(device: 7, storage: 5))
        m.send([try file("a.txt", 1), try file("b.NSP", 1)])
        let t = m.transfers.all[0]
        try await wait("finished") { !t.isActive }
        #expect(t.kind == .install && t.copied == 1)
    }

    @Test func stopping() async throws {
        let d = SimulatedDevice.phone()
        let m = try await open(d, "Movies")
        d.speed = 5e6
        m.send([try file("1.mov", 20_000_000), try file("2.mov", 1)])
        let t = m.transfers.all[0]
        try await wait("copying") { t.done > 0 }
        m.transfers.stopNow(t)
        try await wait("stopped") { !t.isActive }
        #expect(t.files.map(\.status) == [.failed("Incomplete. Delete it on the device before you send it again."), .notCopied])
        #expect(m.device?.state == .needsRestart("The transfer was stopped."))
        #expect(m.storage == nil && m.placeName == "Pixel 8")
        m.connect(m.device!)
        try await wait("starts over at the top level") { m.location?.folders == [] && m.rows.contains { $0.name == "Movies" } }
        #expect(m.device?.state == .ready && !m.canGoBack)
    }

    @Test func stoppingAfterTheFile() async throws {
        let d = SimulatedDevice.phone()
        let m = try await open(d, "Movies")
        d.speed = 20e6
        m.send([try file("1.mov", 8_000_000), try file("2.mov", 1)])
        let t = m.transfers.all[0]
        try await wait("copying") { t.done > 0 }
        t.stopAfterFile()
        try await wait("stopped") { !t.isActive }
        #expect(t.files.map(\.status) == [.copied, .notCopied] && m.device?.state == .ready)
    }

    @Test func stoppingDownloadLeavesNoPartialFile() async throws {
        let d = SimulatedDevice.phone()
        let m = try await open(d, "Download")
        d.speed = 20e6
        m.get(m.rows.filter { $0.name.hasSuffix(".zip") }.map(\.item), into: folder)
        let t = m.transfers.all[0]
        try await wait("copying") { t.done > 0 }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        m.transfers.stopNow(t)
        try await wait("stopped") { !t.isActive }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func busyDeviceConnectsLater() async throws {
        var owner: String? = "pid 12, OpenMTP"
        let source = Source(.phone(), owner: { owner })
        let m = AppModel(source: source)
        m.start()
        try await wait("busy") { m.device?.state == .busy("OpenMTP") }
        owner = nil
        try await wait("connects on its own") { m.device?.state == .ready && !m.rows.isEmpty }
        source.found = []
        source.changed()
        #expect(m.devices.isEmpty && m.location == nil && m.rows.isEmpty)
    }
}
