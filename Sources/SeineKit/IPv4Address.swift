/// One IPv4 address, kept as its 32-bit number so that ordering, ranges and masks are plain
/// arithmetic. `192.168.1.10` is `0xC0A8010A`.
///
/// Apple's Network framework has a type of the same name. In a file that imports both modules,
/// write `SeineKit.IPv4Address`.
public struct IPv4Address: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// The address as a number, most significant octet first.
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public init(_ first: UInt8, _ second: UInt8, _ third: UInt8, _ fourth: UInt8) {
        rawValue = UInt32(first) << 24 | UInt32(second) << 16 | UInt32(third) << 8 | UInt32(fourth)
    }

    /// Reads the dotted form `a.b.c.d`. Strict: exactly four decimal parts of 0 to 255, no
    /// signs, no spaces, and no leading zeros (`010` is octal to some tools and decimal to
    /// others, so it is refused instead of guessed).
    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard (1...3).contains(part.utf8.count),
                  part.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  part.utf8.count == 1 || part.utf8.first != UInt8(ascii: "0"),
                  let octet = UInt8(part)
            else { return nil }
            value = value << 8 | UInt32(octet)
        }
        rawValue = value
    }

    /// The four octets, most significant first.
    public var octets: [UInt8] {
        [UInt8(truncatingIfNeeded: rawValue >> 24), UInt8(truncatingIfNeeded: rawValue >> 16),
         UInt8(truncatingIfNeeded: rawValue >> 8), UInt8(truncatingIfNeeded: rawValue)]
    }

    public var description: String {
        octets.map(String.init).joined(separator: ".")
    }

    public static func < (left: IPv4Address, right: IPv4Address) -> Bool {
        left.rawValue < right.rawValue
    }

    /// The address from four bytes in network order, as the kernel stores it in a socket
    /// address. Nil when fewer than four bytes are given.
    init?(networkBytes bytes: some Collection<UInt8>) {
        guard bytes.count >= 4 else { return nil }
        rawValue = bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}
