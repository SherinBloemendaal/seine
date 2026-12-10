import Foundation

/// The orders a device list can be shown in.
public enum DeviceOrder: Sendable, CaseIterable {
    /// By address as a number, so `192.168.1.9` comes before `192.168.1.10`.
    case address
    /// By name the way Finder sorts names. Devices without a name come last.
    case name
    /// By manufacturer. Private addresses come after the named ones, unknown ones last.
    case vendor
}

public extension Sequence where Element == Device {
    /// The devices in the given order. Ties are broken by address, so the order is stable from
    /// one update to the next and rows do not jump around.
    func sorted(by order: DeviceOrder) -> [Device] {
        switch order {
        case .address:
            sorted { $0.address < $1.address }
        case .name:
            sorted { DeviceOrder.precedes($0, $1, key: \.name) }
        case .vendor:
            sorted { left, right in
                let ranks = (DeviceOrder.vendorRank(left), DeviceOrder.vendorRank(right))
                if ranks.0 != ranks.1 { return ranks.0 < ranks.1 }
                return DeviceOrder.precedes(left, right, key: \.vendorName)
            }
        }
    }
}

extension DeviceOrder {
    /// Compares two devices on an optional text: with text before without, then the text as
    /// Finder would sort it, then the address.
    static func precedes(_ left: Device, _ right: Device, key: (Device) -> String?) -> Bool {
        switch (key(left), key(right)) {
        case let (first?, second?):
            let order = first.localizedStandardCompare(second)
            return order == .orderedSame ? left.address < right.address : order == .orderedAscending
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.none, .none):
            return left.address < right.address
        }
    }

    static func vendorRank(_ device: Device) -> Int {
        switch device.vendor {
        case .named: 0
        case .privateAddress: 1
        case .none: 2
        }
    }
}

private extension Device {
    var vendorName: String? {
        if case let .named(name) = vendor { return name }
        return nil
    }
}
