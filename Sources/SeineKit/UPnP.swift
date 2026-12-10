import Darwin
import Dispatch
import Foundation
import Synchronization

/// What a device says about itself over UPnP: televisions, speakers, routers, consoles and
/// media servers do.
public struct UPnPDescription: Hashable, Sendable {
    /// The name its owner sees, such as `Living Room TV`.
    public var friendlyName: String?
    public var manufacturer: String?
    public var modelName: String?
    /// What it calls itself, such as `urn:schemas-upnp-org:device:MediaRenderer:1`.
    public var deviceType: String?

    public init(friendlyName: String? = nil, manufacturer: String? = nil, modelName: String? = nil, deviceType: String? = nil) {
        self.friendlyName = friendlyName
        self.manufacturer = manufacturer
        self.modelName = modelName
        self.deviceType = deviceType
    }

    public var isEmpty: Bool {
        friendlyName == nil && manufacturer == nil && modelName == nil && deviceType == nil
    }
}

/// A device that answered the search, with what its description says.
struct UPnPSighting: Equatable, Sendable {
    var address: IPv4Address
    var description: UPnPDescription
}

/// Finds the devices that speak UPnP. A protocol so tests need no network.
protocol UPnPSearching: Sendable {
    /// Every device that answers within `listenTime`. The stream ends by itself after that;
    /// when the reader stops earlier, the search stops too.
    /// - Parameter local: This Mac's address on the network to search, so the question leaves
    ///   through the right interface. Nil leaves that to the system.
    func devices(from local: IPv4Address?, listenTime: Duration) -> AsyncStream<UPnPSighting>
}

/// The search question, and the readers of the answer and of a device description. Pure.
enum SSDP {
    static let group = IPv4Address(239, 255, 255, 250)
    static let port: UInt16 = 1900
    /// The most bytes of a description that are read.
    static let maximumDescription = 512 * 1024

    /// "Every root device, say where your description is." Devices wait up to `MX` seconds
    /// before they answer, so that not all answer at once.
    static let search = Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: upnp:rootdevice\r\n\r\n".utf8)

    /// Where the description of the device is, from its answer to the search. Nil for anything
    /// that is not such an answer, and for a description that is not on the device itself: an
    /// answer must not be able to make this Mac fetch something from elsewhere.
    static func location(in answer: [UInt8], from source: IPv4Address) -> URL? {
        let text = String(decoding: answer.prefix(4096), as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline)
        guard let status = lines.first, status.hasPrefix("HTTP/1."), status.split(separator: " ").dropFirst().first == "200" else { return nil }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "location" else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: value), url.scheme?.lowercased() == "http", url.host() == source.description else { return nil }
            return url
        }
        return nil
    }

    /// Reads the first device of a description document. A plain search for the four elements:
    /// the documents are small and flat, and a device that sends broken XML still gets read.
    static func description(in xml: String) -> UPnPDescription {
        UPnPDescription(
            friendlyName: value(of: "friendlyName", in: xml),
            manufacturer: value(of: "manufacturer", in: xml),
            modelName: value(of: "modelName", in: xml),
            deviceType: value(of: "deviceType", in: xml)
        )
    }

    /// The text of the first element with this name: without surrounding space, with the five
    /// XML entities resolved, cut to a length that fits a list. Nil when there is none.
    static func value(of element: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(element)>"),
              let close = xml.range(of: "</\(element)>", range: open.upperBound..<xml.endIndex)
        else { return nil }
        var text = String(xml[open.upperBound..<close.lowerBound])
        if text.hasPrefix("<![CDATA["), text.hasSuffix("]]>") { text = String(text.dropFirst(9).dropLast(3)) }
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return text.isEmpty ? nil : String(text.prefix(120))
    }
}

/// The real thing: one multicast question, then one small download per device that answers.
struct SystemUPnP: UPnPSearching {
    private static let queue = DispatchQueue(label: "SeineKit.upnp")
    /// The most devices whose description is fetched in one search.
    private static let maximumDevices = 64

    /// Fetches a description. Only a test fetches another way.
    var fetch: @Sendable (URL) async -> [UInt8]? = SystemUPnP.download

    func devices(from local: IPv4Address?, listenTime: Duration) -> AsyncStream<UPnPSighting> {
        let (stream, sightings) = AsyncStream.makeStream(of: UPnPSighting.self)
        let fetch = fetch
        // Tied to the stream, not to the caller: ending the stream cancels the search.
        let task = Task {
            await withTaskGroup(of: Void.self) { downloads in
                var asked: Set<IPv4Address> = []
                for await (source, url) in Self.answers(from: local, listenTime: listenTime) {
                    guard asked.count < Self.maximumDevices, asked.insert(source).inserted else { continue }
                    downloads.addTask {
                        guard let bytes = await fetch(url) else { return }
                        let description = SSDP.description(in: String(decoding: bytes, as: UTF8.self))
                        if !description.isEmpty { sightings.yield(UPnPSighting(address: source, description: description)) }
                    }
                }
            }
            sightings.finish()
        }
        sightings.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Sends the question and gives every answer that says where a description is, until the
    /// listen time is over or the reader stops.
    private static func answers(from local: IPv4Address?, listenTime: Duration) -> AsyncStream<(IPv4Address, URL)> {
        let (stream, answers) = AsyncStream.makeStream(of: (IPv4Address, URL).self)
        guard case let .success(descriptor) = Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) else {
            answers.finish()
            return stream
        }
        if let local {
            var interface = in_addr(s_addr: local.rawValue.bigEndian)
            setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_IF, &interface, socklen_t(MemoryLayout<in_addr>.size))
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                var sender = sockaddr_in()
                var senderLength = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = buffer.withUnsafeMutableBytes { bytes in
                    withUnsafeMutablePointer(to: &sender) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(descriptor, bytes.baseAddress, bytes.count, 0, $0, &senderLength)
                        }
                    }
                }
                guard count > 0 else { return }
                let address = IPv4Address(rawValue: UInt32(bigEndian: sender.sin_addr.s_addr))
                if let url = SSDP.location(in: Array(buffer.prefix(count)), from: address) { answers.yield((address, url)) }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        let send: @Sendable () -> Void = {
            guard !source.isCancelled else { return }
            _ = Sockets.withAddress(SSDP.group, port: SSDP.port) { destination, length in
                sendto(descriptor, SSDP.search, SSDP.search.count, 0, destination, length)
            }
        }
        // Twice: a multicast packet is easily lost on Wi-Fi.
        queue.async(execute: send)
        queue.asyncAfter(deadline: .now() + .milliseconds(400), execute: send)
        queue.asyncAfter(deadline: .now() + listenTime.dispatchInterval) { answers.finish() }
        answers.onTermination = { _ in queue.async { source.cancel() } }
        return stream
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static func download(_ url: URL) async -> [UInt8]? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= SSDP.maximumDescription
        else { return nil }
        return Array(data)
    }
}
