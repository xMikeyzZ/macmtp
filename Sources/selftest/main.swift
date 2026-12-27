import AppKit
import MTPKit
import TerminalUI

// "selftest picker" opens the file window, checks it and cancels it again.
if CommandLine.arguments.dropFirst().first == "picker" {
    var seen = false
    let timer = Timer(timeInterval: 1.5, repeats: false) { _ in
        MainActor.assumeIsolated {
            guard let panel = NSApp.modalWindow as? NSOpenPanel else { return NSApp.abortModal() }
            seen = panel.isVisible && panel.allowsMultipleSelection
            panel.cancel(nil)
        }
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    let picked = FilePicker.pick(types: ["nsz"], destination: "Test")
    check(seen, "file window opens")
    check(picked.isEmpty, "cancelling selects nothing")
    // A transfer blocks the main thread right after this, so the window has to be gone already.
    Thread.sleep(forTimeInterval: 0.5)
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
    check(!windows.isEmpty && mine.isEmpty, "file window is gone before the transfer starts")
    exit(0)
}

// "selftest menu" runs the interactive menu against two pretend devices.
if CommandLine.arguments.dropFirst().first == "menu" {
    quiet = true
    let plain = FakeDevice(), dbi = FakeDevice()
    plain.quirks = .standard
    do {
        try Menu { [Menu.Device(name: "Phone") { try MTPSession(plain) }, Menu.Device(name: "Console") { try MTPSession(dbi) }] }.run()
    } catch is Quit { print("\nreceived: \((plain.received.merging(dbi.received) { a, _ in a }).mapValues(\.count).sorted { $0.key < $1.key })") }
    exit(0)
}

check(splitPaths(#"/a/My\ File\ \[v0\].nsz '/b/it is.txt' "/c/d e" ~/x "#)
    == ["/a/My File [v0].nsz", "/b/it is.txt", "/c/d e", NSHomeDirectory() + "/x"], "dragged paths are split correctly")
let fake = FakeDevice(), s = try MTPSession(fake)
check(s.deviceName == "Switch", "device name")
let st = try s.storages()
check(st.map(\.name) == ["1: SD Card", "3: Nand SYSTEM", "5: SD Card install"], "storage list")
check(st.map(\.isWritable) == [true, false, true] && st.map({ $0.installTypes != nil }) == [false, false, true], "DBI system partition is protected")
let l = try s.list(st[0])
check(l.items.map(\.name) == ["switch", "übung.txt"] && l.unreadable == 1, "listing survives a broken entry")
check(l.items[1].modified == Date(timeIntervalSince1970: 1_798_137_000) && l.items[0].modified == nil, "modification date, unless the device does not know it")
check(try s.folder(st[0], path: "Switch") == 11, "find folder")

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
// Sizes around packet (512) and block (1 MiB) borders, including the 12-byte header.
for n in [0, 1, 499, 500, 501, 1 << 20 - 12, (1 << 20) - 12, 1 << 20, 3 * (1 << 20) - 12, 3_333_333] {
    let f = dir.appendingPathComponent("t\(n).nsp"), d = Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
    try d.write(to: f)
    try s.send(file: f, to: st[2]) { _, _ in }
    check(fake.received["t\(n).nsp"] == d && fake.announced == UInt32(n), "\(n)-byte file arrives unchanged")
}
let f = dir.appendingPathComponent("t1.nsp")
do { try s.send(file: f, to: st[1]) { _, _ in }; check(false, "protected storage refused") } catch MTPError.usage { check(true, "protected storage refused") }
fake.refuse = true
do { try s.send(file: f, to: st[2]) { _, _ in }; check(false, "storage full detected") } catch MTPError.response(_, let c) { check(c == 0x200C, "storage full detected") }
fake.refuse = false
try s.send(file: f, to: st[2]) { _, _ in }
check(true, "connection still works after a refusal")
// Receiving, again around packet and block borders.
let file10 = l.items[1]
for n in [0, 1, 499, 500, 501, 512, (1 << 19) - 12, 1 << 19, (1 << 20) + 7] {
    fake.content = Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ $0 >> 8) })
    var got = Data()
    try s.receive(file10, progress: { _, _ in }) { got.append($0) }
    check(got == fake.content, "\(n)-byte file is received unchanged")
}
fake.content = Data("hello".utf8)
let saved = dir.appendingPathComponent("in")
try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
check(try download([file10], over: s, from: st[0], into: saved) == 0, "download to a folder")
check(try Data(contentsOf: saved.appendingPathComponent("übung.txt")) == fake.content, "downloaded file has the right content")
fake.content = Data("other".utf8)
check(try download([file10], over: s, from: st[0], into: saved) == 1, "existing file is skipped")
check(try Data(contentsOf: saved.appendingPathComponent("übung.txt")) == Data("hello".utf8), "existing file is not overwritten")
check(try download([Item(handle: 99, name: "x", size: 1, isFolder: false)], over: s, from: st[0], into: saved) == 1, "refused file is reported")
check(try FileManager.default.contentsOfDirectory(atPath: saved.path).count == 1, "no partial files left behind")
check(safeName("../../evil") == ".._.._evil" && safeName("..") == "_", "device names can't escape the target folder")

// Over 4 GB: a sparse file, so nothing is really written to the disk.
let four = UInt64(1) << 32
for (n, modern) in [(four + 100, true), (four + 500, false), (four - 12, true)] {
    let big = dir.appendingPathComponent("big"), device = HugeDevice(modern: modern, fileSize: n)
    FileManager.default.createFile(atPath: big.path, contents: nil)
    let h = try FileHandle(forWritingTo: big); try h.truncate(atOffset: n); try h.close()
    let session = try MTPSession(device)
    // fake.quirks is DBI, so use its plain "SD Card" storage as the target
    try session.send(file: big, to: st[0]) { _, _ in }
    check(device.got == n + 12 && device.header.prefix(4) == Data([255, 255, 255, 255]), "send \(n) bytes, modern: \(modern)")
    if modern, n >= four { check(device.announced == n, "real 64-bit size is announced") }
    var received: UInt64 = 0
    try session.receive(Item(handle: 1, name: "big", size: .max, isFolder: false), progress: { _, _ in }) { received += UInt64($0.count) }
    check(received == n, "receive \(n) bytes, modern: \(modern)")
}

// Two files with the same name from different folders: the second one must not replace the first.
let twin = dir.appendingPathComponent("twin")
try FileManager.default.createDirectory(at: twin, withIntermediateDirectories: true)
try Data("1".utf8).write(to: dir.appendingPathComponent("same.txt"))
try Data("22".utf8).write(to: twin.appendingPathComponent("SAME.txt"))
let pair = [dir.appendingPathComponent("same.txt"), twin.appendingPathComponent("SAME.txt")]
check(try transfer(pair, over: s, to: st[0], parent: nil) == 1, "second file with the same name is skipped")
check(fake.received["same.txt"]?.count == 1 && fake.received["SAME.txt"] == nil, "only the first one is sent")
check(s.isInSync, "session is usable after refusals and skipped files")

// Stopping in the middle of a file.
fake.content = Data(count: 3 << 19)
do {
    try s.receive(file10, progress: { done, _ in if done > 0 { s.interrupt() } }) { _ in }
    check(false, "receiving can be stopped")
} catch MTPError.interrupted { check(!s.isInSync, "receiving can be stopped") }
do { _ = try s.storages(); check(false, "stopped session refuses to go on") }
catch MTPError.interrupted { check(true, "stopped session refuses to go on") }

let standard = FakeDevice()
standard.quirks = .standard
let s2 = try MTPSession(standard)
let other = try s2.storages()
check(other.allSatisfy { $0.isWritable && $0.installTypes == nil }, "standard devices have no special rules")
print("All passed.")
