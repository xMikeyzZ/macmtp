import Foundation
import MTPKit
import TerminalUI

setvbuf(stdout, nil, _IOLBF, 0)

let help = """
macmtp – transfer files to and from MTP devices

  macmtp                                         interactive menu
  macmtp devices                                 list connected devices
  macmtp storages                                list storages on the device
  macmtp ls <storage> [folder]                   list a folder
  macmtp send <storage> [--to folder] <file>...  copy files to the device
  macmtp get <storage> <path> [folder on Mac]    copy a file or folder to this Mac

<storage> is a number or name shown by "macmtp storages".
With several devices connected, add --device <number or name>.
"""

func pick(_ list: [Storage], _ key: String) throws -> Storage {
    let k = key.lowercased()
    // Most devices don't number their storages, so count them ourselves.
    if list.allSatisfy({ $0.number == nil }), let n = Int(k), list.indices.contains(n - 1) { return list[n - 1] }
    if let s = list.first(where: { $0.number.map(String.init) == k || $0.name.lowercased() == k || $0.plainName.lowercased() == k }) { return s }
    throw MTPError.usage("There is no storage '\(key)'. Available:\n" + list.map { "  " + $0.name }.joined(separator: "\n"))
}

var deviceKey: String?

func connect() throws -> MTPSession {
    let all = USBTransport.devices()
    let list = all.enumerated().map { "  \($0.offset + 1): \($0.element.name)" }.joined(separator: "\n")
    guard !all.isEmpty else { throw MTPError.notFound }
    if let key = deviceKey {
        if let n = Int(key), all.indices.contains(n - 1) { return try MTPSession(try USBTransport(all[n - 1])) }
        let hits = all.filter { $0.name.lowercased() == key.lowercased() }
        guard hits.count == 1 else { throw MTPError.usage("No single device matches '\(key)'. Connected:\n\(list)") }
        return try MTPSession(try USBTransport(hits[0]))
    }
    guard all.count == 1 else { throw MTPError.usage("Several devices are connected. Choose one with --device:\n\(list)") }
    return try MTPSession(try USBTransport(all[0]))
}

func runSend(_ input: [String]) throws -> Int32 {
    var args = input, folderPath = ""
    if let i = args.firstIndex(of: "--to") {
        guard i + 1 < args.count else { throw MTPError.usage(help) }
        folderPath = args[i + 1]
        args.removeSubrange(i...(i + 1))
    }
    guard args.count >= 2 else { throw MTPError.usage(help) }
    let files = try fileURLs(Array(args.dropFirst()))
    let s = try connect()
    defer { s.close() }
    let storage = try pick(try s.storages(), args[0])
    guard folderPath.isEmpty || storage.installTypes == nil else { throw MTPError.usage("--to does not work with install storages.") }
    let parent = try s.folder(storage, path: folderPath)
    return try transfer(files, over: s, to: storage, parent: parent) == 0 ? 0 : 1
}

func runGet(_ args: [String]) throws -> Int32 {
    let s = try connect()
    defer { s.close() }
    let storage = try pick(try s.storages(), args[0])
    var parts = args[1].split(separator: "/").map(String.init)
    guard let name = parts.popLast() else { throw MTPError.usage("Name a file or folder on the device.") }
    let parent = try s.folder(storage, path: parts.joined(separator: "/"))
    let items = try s.list(storage, parent: parent).items
    guard let item = items.first(where: { $0.name == name }) ?? items.first(where: { $0.name.lowercased() == name.lowercased() })
    else { throw MTPError.usage("There is no '\(args[1])' on \(storage.name).") }
    let target = URL(fileURLWithPath: args.count == 3 ? args[2] : FileManager.default.currentDirectoryPath)
    return try download([item], over: s, from: storage, into: target) == 0 ? 0 : 1
}

func main(_ input: [String]) throws -> Int32 {
    var args = input
    if let i = args.firstIndex(of: "--device") {
        guard i + 1 < args.count else { throw MTPError.usage(help) }
        deviceKey = args[i + 1]
        args.removeSubrange(i...(i + 1))
    }
    switch args.first {
    case "devices" where args.count == 1:
        let all = USBTransport.devices()
        guard !all.isEmpty else { throw MTPError.notFound }
        for (n, d) in all.enumerated() { print("  \(n + 1): \(d.name)") }
    case "storages" where args.count == 1:
        let s = try connect()
        defer { s.close() }
        print("Connected to: \(s.deviceName)")
        let all = try s.storages(), numbered = all.contains { $0.number != nil }
        for (n, st) in all.enumerated() {
            let name = numbered ? st.name : "\(n + 1): \(st.name)"
            print("  " + name.padding(toLength: max(24, name.count), withPad: " ", startingAt: 0)
                + "  \(size(st.free)) free of \(size(st.capacity))")
        }
    case "ls" where args.count == 2 || args.count == 3:
        let s = try connect()
        defer { s.close() }
        let st = try pick(try s.storages(), args[1])
        let result = try s.list(st, parent: try s.folder(st, path: args.count == 3 ? args[2] : ""))
        for i in result.items {
            print("  " + label(i))
        }
        if result.unreadable > 0 { print("  (\(result.unreadable) entries not readable)") }
    case "get" where args.count == 3 || args.count == 4: return try runGet(Array(args.dropFirst()))
    case "send": return try runSend(Array(args.dropFirst()))
    case nil where isatty(0) == 1 && isatty(1) == 1 && deviceKey == nil:
        do {
            try Menu { USBTransport.devices().map { d in Menu.Device(name: d.name) { try MTPSession(try USBTransport(d)) } } }.run()
        } catch is Quit {}
    case nil, "help", "-h", "--help": print(help)
    default: throw MTPError.usage(help)
    }
    return 0
}

do { exit(try main(Array(CommandLine.arguments.dropFirst()))) } catch {
    FileHandle.standardError.write(Data("\((error as? MTPError)?.description ?? error.localizedDescription)\n".utf8))
    exit(1)
}
