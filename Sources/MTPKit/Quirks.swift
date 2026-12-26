import Foundation

/// Rules for devices whose storages are not plain file systems. Everything else uses `.standard`.
public enum Quirks {
    case standard
    /// DBI on a Nintendo Switch exposes system partitions and "install" targets as storages.
    case dbi

    init(vendorID: Int) { self = vendorID == 0x057E ? .dbi : .standard }

    /// File types a storage installs instead of storing, or nil for a normal storage.
    func installTypes(_ storage: String) -> [String]? {
        guard self == .dbi, ["sd card install", "nand install"].contains(storage.lowercased()) else { return nil }
        return ["nsp", "nsz", "xci", "xcz"]
    }

    /// Writing to a system partition could damage the console, so only known-safe storages are allowed.
    func allowsWriting(_ storage: String) -> Bool {
        self == .standard || storage.lowercased() == "sd card" || installTypes(storage) != nil
    }
}
