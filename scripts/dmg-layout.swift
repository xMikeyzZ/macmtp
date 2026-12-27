// Writes the .DS_Store that arranges the window of the mounted disk image. Scripting the Finder would need a
// permission, and recent versions do not save the icon size and the background set that way.
// Usage: swift scripts/dmg-layout.swift /Volumes/MacMTP
import Foundation

let volume = URL(fileURLWithPath: CommandLine.arguments[1])

extension Data {
    mutating func add(_ n: Int) { Swift.withUnsafeBytes(of: UInt32(n).bigEndian) { append(contentsOf: $0) } }
    mutating func add(_ s: String) { append(s.data(using: .ascii)!) }
    func padded(to size: Int) -> Data {
        precondition(count <= size, "The layout does not fit.")
        return self + Data(count: size - count)
    }
}
func plist(_ d: [String: Any]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) }
func blob(_ d: Data) -> Data { var r = Data("blob".utf8); r.add(d.count); return r + d }
func position(_ x: Int, _ y: Int) -> Data {
    var d = Data(); d.add(x); d.add(y); d.add(0xFFFF_FFFF); d.add(0xFFFF_0000)
    return blob(d)
}

let picture = try volume.appendingPathComponent(".background/background.tiff").bookmarkData()
let window: [String: Any] = [
    "ShowStatusBar": false, "ShowToolbar": false, "ShowTabView": false, "ShowSidebar": false, "ShowPathbar": false,
    "ContainerShowSidebar": false, "WindowBounds": "{{200, 240}, {640, 432}}", // the picture and the title bar
]
let icons: [String: Any] = [
    "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": 112.0, "textSize": 13.0, "labelOnBottom": true, "showItemInfo": false,
    "showIconPreview": true, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    "backgroundType": 2, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
]
// Sorted by file name, then by key.
let records: [(file: String, key: String, value: Data)] = [
    (".", "bwsp", blob(try plist(window))),
    (".", "icvl", Data("typeicnv".utf8)),
    (".", "icvp", blob(try plist(icons))),
    (".", "pBBk", blob(picture)),
    (".", "vSrn", Data("long".utf8) + Data([0, 0, 0, 1])),
    ("Applications", "Iloc", position(490, 180)),
    ("MacMTP.app", "Iloc", position(150, 180)),
]

// One leaf of a B-tree holds everything. The file is a heap of blocks whose sizes are powers of two:
// 0 header, 32 tree, 2048 table of blocks, 4096 leaf. What lies between is free.
var leaf = Data()
leaf.add(0); leaf.add(records.count)
for r in records {
    leaf.add(r.file.utf16.count)
    leaf.append(r.file.data(using: .utf16BigEndian)!)
    leaf.add(r.key)
    leaf.append(r.value)
}
var tree = Data()
for n in [2, 0, records.count, 1, 4096] { tree.add(n) }

var table = Data()
let blocks = [2048 | 11, 32 | 5, 4096 | 12]
table.add(blocks.count); table.add(0)
for n in 0..<256 { table.add(n < blocks.count ? blocks[n] : 0) }
table.add(1); table.append(4); table.add("DSDB"); table.add(1)
for n in 0..<32 {
    let isFree = (6...10).contains(n) || (13...30).contains(n)
    table.add(isFree ? 1 : 0)
    if isFree { table.add(1 << n) }
}

var header = Data()
header.add("Bud1"); header.add(2048); header.add(2048); header.add(2048)
var file = Data()
file.add(1)
file += (header.padded(to: 32) + tree).padded(to: 2048) + table.padded(to: 2048) + leaf.padded(to: 4096)
try file.write(to: volume.appendingPathComponent(".DS_Store"))
