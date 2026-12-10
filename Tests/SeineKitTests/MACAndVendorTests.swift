import Foundation
import Testing
@testable import SeineKit

@Suite("MAC addresses")
struct MACAddressTests {
    @Test("every usual spelling is read and printed the same way", arguments: [
        "a4:83:e7:01:02:03", "A4:83:E7:01:02:03", "A4-83-E7-01-02-03", "a483e7010203", "A483E7010203",
    ])
    func parses(text: String) throws {
        let mac = try #require(MACAddress(text))
        #expect(mac.description == "a4:83:e7:01:02:03")
        #expect(mac.bytes == [0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03])
        #expect(mac.vendorPrefix == 0xA483E7)
    }

    @Test("the short form of arp, without leading zeros, is read")
    func shortForm() throws {
        #expect(try #require(MACAddress("0:1c:b3:9:a:ff")).description == "00:1c:b3:09:0a:ff")
    }

    @Test("bad text is refused", arguments: [
        "", "a4:83:e7:01:02", "a4:83:e7:01:02:03:04", "a4:83:e7:01:02:zz", "a4:83:e7:01:02:", "a483e701020",
        "a483e70102033", "a4:83:e7:01:02:003", "g483e7010203", "a4 83 e7 01 02 03", "+4:83:e7:01:02:03",
    ])
    func refuses(text: String) {
        #expect(MACAddress(text) == nil)
    }

    @Test("bytes round trip, and only six bytes make an address")
    func bytes() throws {
        let mac = try #require(MACAddress(bytes: [0x00, 0x11, 0x22, 0xAA, 0xBB, 0xCC]))
        #expect(mac.description == "00:11:22:aa:bb:cc")
        #expect(mac.rawValue == 0x0011_22AA_BBCC)
        #expect(MACAddress(bytes: [1, 2, 3, 4, 5]) == nil)
        #expect(MACAddress(bytes: [1, 2, 3, 4, 5, 6, 7]) == nil)
    }

    @Test("the second bit of the first byte marks a private address", arguments: [
        ("a4:83:e7:01:02:03", false), ("00:1c:b3:00:00:01", false), ("02:00:00:00:00:01", true),
        ("da:a1:19:12:34:56", true), ("f6:d2:01:aa:bb:cc", true), ("fe:ff:ff:ff:ff:ff", true), ("3c:22:fb:00:00:00", false),
    ])
    func locallyAdministered(text: String, expected: Bool) throws {
        #expect(try #require(MACAddress(text)).isLocallyAdministered == expected)
    }

    @Test("group addresses and the empty address are not a device")
    func unicast() throws {
        #expect(try #require(MACAddress("ff:ff:ff:ff:ff:ff")).isMulticast)
        #expect(try !#require(MACAddress("ff:ff:ff:ff:ff:ff")).isUnicast)
        #expect(try !#require(MACAddress("01:00:5e:00:00:fb")).isUnicast)
        #expect(try !#require(MACAddress("00:00:00:00:00:00")).isUnicast)
        #expect(try #require(MACAddress("a4:83:e7:01:02:03")).isUnicast)
        #expect(try #require(MACAddress("02:00:00:00:00:01")).isUnicast)
    }
}

@Suite("Vendor lookup")
struct VendorTests {
    static let text = """
    # prefix\tname
    A483E7\tApple, Inc.
    00:1C:B3\tApple, Inc.
    b8-27-eb\tRaspberry Pi Foundation

    3C22FB\t  Padded Name  \r
    3C22F\tToo short
    ZZZZZZ\tNot hex
    AABBCC
    AABBCD\t
    001122 no tab
    F0F0F0\tFirst
    F0F0F0\tSecond
    """

    @Test("lines are read whatever the spelling of the prefix, and bad lines are skipped")
    func parsing() {
        let table = VendorTable(text: Self.text)
        #expect(table.count == 5)
        #expect(table.name(forPrefix: 0xA483E7) == "Apple, Inc.")
        #expect(table.name(forPrefix: 0x001CB3) == "Apple, Inc.")
        #expect(table.name(forPrefix: 0xB827EB) == "Raspberry Pi Foundation")
        #expect(table.name(forPrefix: 0x3C22FB) == "Padded Name")
        #expect(table.name(forPrefix: 0xF0F0F0) == "Second")
        #expect(table.name(forPrefix: 0xAABBCC) == nil)
        #expect(table.name(forPrefix: 0xAABBCD) == nil)
        #expect(table.name(forPrefix: 0x001122) == nil)
        #expect(VendorTable(text: "").count == 0)
    }

    @Test("a MAC address is looked up by its first three bytes")
    func lookup() throws {
        let table = VendorTable(text: Self.text)
        #expect(table.vendor(of: try #require(MACAddress("a4:83:e7:99:88:77"))) == .named("Apple, Inc."))
        #expect(table.vendor(of: try #require(MACAddress("b8:27:eb:00:00:01"))) == .named("Raspberry Pi Foundation"))
        #expect(table.vendor(of: try #require(MACAddress("00:50:56:00:00:01"))) == nil)
    }

    @Test("a private address is reported as such, also when its prefix happens to be in the table")
    func privateAddress() throws {
        let table = VendorTable(text: "DAA119\tCoincidence Corp")
        #expect(table.vendor(of: try #require(MACAddress("da:a1:19:12:34:56"))) == .privateAddress)
        #expect(NoVendors().vendor(of: try #require(MACAddress("da:a1:19:12:34:56"))) == .privateAddress)
        #expect(NoVendors().vendor(of: try #require(MACAddress("a4:83:e7:99:88:77"))) == nil)
    }

    @Test("the table is read from a file, and only from a file")
    func fromFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SeineKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "vendors.tsv")
        try Data(Self.text.utf8).write(to: file)

        let table = try await VendorTable(contentsOf: file)
        #expect(table.count == 5)
        #expect(table.name(forPrefix: 0xB827EB) == "Raspberry Pi Foundation")

        let missing = folder.appending(path: "missing.tsv")
        await #expect(throws: VendorTableError.unreadable(missing)) { try await VendorTable(contentsOf: missing) }
        let remote = try #require(URL(string: "https://example.com/vendors.tsv"))
        await #expect(throws: VendorTableError.notAFile(remote)) { try await VendorTable(contentsOf: remote) }
    }
}
