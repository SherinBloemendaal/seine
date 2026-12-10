/// The hardware address of a network card: six bytes.
public struct MACAddress: Hashable, Sendable, CustomStringConvertible {
    /// The six bytes in the low 48 bits, first byte most significant.
    public let rawValue: UInt64

    /// Nil unless exactly six bytes are given.
    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 6 else { return nil }
        rawValue = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    /// Reads the usual spellings: `a4:83:e7:01:02:03`, `A4-83-E7-01-02-03`, `a483e7010203`, and
    /// the short form `arp -a` prints, where a leading zero of a byte is dropped (`0:1c:b3:...`).
    public init?(_ text: String) {
        let groups: [Substring]
        if text.contains(":") {
            groups = text.split(separator: ":", omittingEmptySubsequences: false)
        } else if text.contains("-") {
            groups = text.split(separator: "-", omittingEmptySubsequences: false)
        } else {
            guard text.utf8.count == 12 else { return nil }
            var rest = text[...]
            var pairs: [Substring] = []
            while !rest.isEmpty {
                pairs.append(rest.prefix(2))
                rest = rest.dropFirst(2)
            }
            groups = pairs
        }
        guard groups.count == 6 else { return nil }
        var bytes: [UInt8] = []
        for group in groups {
            guard (1...2).contains(group.utf8.count), group.utf8.allSatisfy(\.isHexDigit),
                  let byte = UInt8(group, radix: 16)
            else { return nil }
            bytes.append(byte)
        }
        self.init(bytes: bytes)
    }

    /// The six bytes, in the order they are written.
    public var bytes: [UInt8] {
        (0..<6).map { UInt8(truncatingIfNeeded: rawValue >> UInt64(40 - 8 * $0)) }
    }

    /// Lower case, two digits per byte, colons in between.
    public var description: String {
        bytes.map { byte in
            let digits = String(byte, radix: 16)
            return digits.count == 1 ? "0" + digits : digits
        }.joined(separator: ":")
    }

    /// The first 24 bits, which the IEEE hands out to manufacturers.
    public var vendorPrefix: UInt32 {
        UInt32(truncatingIfNeeded: rawValue >> 24)
    }

    /// The address was not assigned by a manufacturer but made up by software. Phones, tablets
    /// and laptops do this per network for privacy, so the prefix says nothing about who built
    /// the device.
    public var isLocallyAdministered: Bool {
        rawValue >> 40 & 0x02 != 0
    }

    /// The address names a group of receivers, not one device. Broadcast is such a group.
    public var isMulticast: Bool {
        rawValue >> 40 & 0x01 != 0
    }

    /// Belongs to one real network card: not a group address and not all zeros, which is what
    /// an unresolved entry can show.
    public var isUnicast: Bool {
        !isMulticast && rawValue != 0
    }
}

private extension UInt8 {
    var isHexDigit: Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self)
            || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(self)
            || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(self)
    }
}
