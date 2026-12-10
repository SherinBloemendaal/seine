/// Why a text is not a list of ports.
public enum PortSelectionError: Error, Hashable, Sendable {
    /// The text holds nothing but spaces.
    case empty
    /// This part is not a port number from 1 to 65535.
    case invalidPort(String)
    /// This part looks like a range but is not one: it has more than one dash, or its first
    /// port lies after its last.
    case invalidRange(String)
}

/// Which ports of a device to scan.
public enum PortSelection: Hashable, Sendable {
    /// The ports a network scan tries by default: `PortService.common`.
    case common
    /// Every port from the first to the last, both included.
    case range(ClosedRange<UInt16>)
    /// These ports, in this order.
    case list([UInt16])

    /// Reads what a person types: one port (`443`), a range (`1-1024`), or several of either
    /// with commas in between (`22,80,443` or `20-25, 80`). Spaces around numbers, dashes and
    /// commas are ignored.
    ///
    /// One range alone gives `.range`. Anything else gives `.list` with every port once, in
    /// ascending order.
    public init(_ text: String) throws(PortSelectionError) {
        let whitespace: Set<Character> = [" ", "\t", "\n", "\r"]
        func trimmed(_ part: Substring) -> Substring {
            var part = part
            while let first = part.first, whitespace.contains(first) { part = part.dropFirst() }
            while let last = part.last, whitespace.contains(last) { part = part.dropLast() }
            return part
        }
        func port(_ digits: Substring, in part: Substring) throws(PortSelectionError) -> UInt16 {
            let digits = trimmed(digits)
            guard (1...5).contains(digits.utf8.count),
                  digits.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  let port = UInt16(digits), port > 0
            else { throw .invalidPort(String(part)) }
            return port
        }

        guard !trimmed(text[...]).isEmpty else { throw .empty }
        var ranges: [ClosedRange<UInt16>] = []
        for part in text.split(separator: ",", omittingEmptySubsequences: false).map(trimmed) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false)
            switch ends.count {
            case 1:
                let single = try port(ends[0], in: part)
                ranges.append(single...single)
            case 2:
                let first = try port(ends[0], in: part)
                let last = try port(ends[1], in: part)
                guard first <= last else { throw .invalidRange(String(part)) }
                ranges.append(first...last)
            default:
                throw .invalidRange(String(part))
            }
        }
        if ranges.count == 1, ranges[0].count > 1 {
            self = .range(ranges[0])
        } else {
            self = .list(Set(ranges.joined()).sorted())
        }
    }

    /// The ports to scan, each once. Port 0 is left out: nothing can listen on it.
    public var ports: [UInt16] {
        switch self {
        case .common:
            return PortService.common.map(\.port)
        case let .range(range):
            return range.filter { $0 != 0 }
        case let .list(list):
            var seen: Set<UInt16> = [0]
            return list.filter { seen.insert($0).inserted }
        }
    }
}
