import Dispatch
import Foundation

/// Who built a device, as far as its MAC address tells.
public enum Vendor: Hashable, Sendable {
    /// The manufacturer the address prefix is registered to.
    case named(String)
    /// The device uses a private (randomised) address, so the prefix belongs to nobody.
    case privateAddress
}

/// Looks up the manufacturer a MAC address prefix is registered to. SeineKit ships no vendor
/// data; the app supplies an implementation.
public protocol VendorLookup: Sendable {
    /// The name for the first 24 bits of a MAC address, or nil when the prefix is unknown.
    func name(forPrefix prefix: UInt32) -> String?
}

public extension VendorLookup {
    /// The vendor of an address. A locally administered address is reported as private without
    /// consulting the table: a match there would be a coincidence.
    func vendor(of address: MACAddress) -> Vendor? {
        if address.isLocallyAdministered { return .privateAddress }
        return name(forPrefix: address.vendorPrefix).map(Vendor.named)
    }
}

/// A lookup that knows nobody. The default until the app loads a table.
public struct NoVendors: VendorLookup {
    public init() {}

    public func name(forPrefix prefix: UInt32) -> String? {
        nil
    }
}

/// Why a vendor table could not be loaded.
public enum VendorTableError: Error, Equatable, Sendable {
    /// Only files on this Mac are read. Nothing is ever downloaded.
    case notAFile(URL)
    case unreadable(URL)
}

/// Vendor names from a plain text table with one `PREFIX<TAB>Name` per line.
///
/// The prefix is six hexadecimal digits, with or without `:` or `-` in between. Empty lines,
/// lines starting with `#` and lines that do not parse are skipped. When a prefix occurs more
/// than once, the last line wins.
public struct VendorTable: VendorLookup {
    private let names: [UInt32: String]

    public init(text: String) {
        var names: [UInt32: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard !line.hasPrefix("#"), let tab = line.firstIndex(of: "\t") else { continue }
            let digits = line[..<tab].filter { $0 != ":" && $0 != "-" && $0 != " " }
            let name = line[line.index(after: tab)...].trimmingCharacters(in: .whitespaces)
            guard digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit), !name.isEmpty,
                  let prefix = UInt32(digits, radix: 16)
            else { continue }
            names[prefix] = name
        }
        self.names = names
    }

    /// Reads the table from a file. The read happens off the caller's thread, since a table of
    /// all registered prefixes is a few megabytes.
    public init(contentsOf url: URL) async throws {
        guard url.isFileURL else { throw VendorTableError.notAFile(url) }
        let read = await runBlocking(on: BlockingWork.queue) {
            (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
        }
        // No answer at all means the task was cancelled while the file was being read.
        guard let contents = read else { throw CancellationError() }
        guard let text = contents else { throw VendorTableError.unreadable(url) }
        self.init(text: text)
    }

    /// The number of prefixes in the table.
    public var count: Int {
        names.count
    }

    public func name(forPrefix prefix: UInt32) -> String? {
        names[prefix & 0x00FF_FFFF]
    }
}
