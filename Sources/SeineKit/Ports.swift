/// A TCP port and the service that usually listens on it.
public struct PortService: Hashable, Sendable, Identifiable {
    public let port: UInt16
    /// A short lower case name such as `ssh`. Empty when the port has no well-known service.
    public let name: String

    public var id: UInt16 { port }

    public init(port: UInt16, name: String) {
        self.port = port
        self.name = name
    }

    /// The port with the name of the service that usually listens on it: the name from the
    /// common list, or else from the table of well-known ports. Without a name when it is in
    /// neither.
    public init(port: UInt16) {
        self.port = port
        name = PortService.names[port] ?? ""
    }

    /// The ports a scan tries by default, in ascending order: what tells a home or office
    /// device apart (a printer, a NAS, a Mac, a TV, a smart home hub) without probing so many
    /// ports that the scan gets slow or looks like an attack.
    public static let common: [PortService] = [
        PortService(port: 21, name: "ftp"),
        PortService(port: 22, name: "ssh"),
        PortService(port: 23, name: "telnet"),
        PortService(port: 25, name: "smtp"),
        PortService(port: 53, name: "dns"),
        PortService(port: 80, name: "http"),
        PortService(port: 110, name: "pop3"),
        PortService(port: 139, name: "netbios"),
        PortService(port: 143, name: "imap"),
        PortService(port: 443, name: "https"),
        PortService(port: 445, name: "smb"),
        PortService(port: 515, name: "printer"),
        PortService(port: 548, name: "afp"),
        PortService(port: 554, name: "rtsp"),
        PortService(port: 631, name: "ipp"),
        PortService(port: 1883, name: "mqtt"),
        PortService(port: 3389, name: "rdp"),
        PortService(port: 5000, name: "airplay"),
        PortService(port: 5900, name: "vnc"),
        PortService(port: 7000, name: "airplay"),
        PortService(port: 8009, name: "cast"),
        PortService(port: 8080, name: "http-alt"),
        PortService(port: 8443, name: "https-alt"),
        PortService(port: 8883, name: "mqtt-tls"),
        PortService(port: 9100, name: "jetdirect"),
        PortService(port: 32400, name: "plex"),
        PortService(port: 62078, name: "iphone-sync"),
    ]
}
