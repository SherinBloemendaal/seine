import Darwin
import Dispatch
import Network
import dnssd

/// One service instance that Bonjour resolved to an address.
struct BonjourSighting: Equatable, Sendable {
    var address: IPv4Address
    var service: BonjourService
    /// The host name the device announces, such as `Living-Room.local`.
    var hostname: String?
}

/// Listens to what devices announce over Bonjour. A protocol so tests need no network.
protocol BonjourBrowsing: Sendable {
    /// Every sighting from now on. Browsing lasts as long as the stream is read: when the
    /// reader stops or is cancelled, all browsers and lookups are closed.
    func sightings() -> AsyncStream<BonjourSighting>
}

/// The real thing. Asks which service types exist on the network, browses each type, and
/// resolves every instance to its IPv4 address.
///
/// Browsing a type is done with `NWBrowser`. The two steps around it are not, because the
/// Network framework has no way to do them: `NWBrowser` refuses the query for the list of
/// types (it fails with `BadParam`), and it does not resolve an instance to an address without
/// connecting to it. Both go through the DNS-SD library, which is what `NWBrowser` itself is
/// built on.
struct SystemBonjour: BonjourBrowsing {
    func sightings() -> AsyncStream<BonjourSighting> {
        let (stream, continuation) = AsyncStream.makeStream(of: BonjourSighting.self, bufferingPolicy: .bufferingNewest(2048))
        let session = BonjourSession(continuation: continuation)
        continuation.onTermination = { _ in session.stop() }
        session.start()
        return stream
    }
}

/// One browsing run. All of its state lives on one serial dispatch queue, the same queue the
/// Network framework and the DNS-SD library deliver their callbacks on. The actor uses that
/// queue as its executor, so a callback is already inside the actor and can say so with
/// `assumeIsolated`, without a hop and without locks.
private actor BonjourSession {
    /// The type that lists all other types.
    private static let typeOfTypes = "_services._dns-sd._udp"
    /// Bounds on what one network can make this session open. Far above any home or office.
    private static let maximumTypes = 128
    private static let maximumInstances = 1024

    private struct Instance: Hashable {
        var name: String
        var type: String
        var domain: String
    }

    /// What a C callback gets to find its lookup back: the session and the lookup's number.
    /// Immutable, so it can cross from the callback into the actor.
    private final class Token: Sendable {
        let id: Int
        let session: BonjourSession

        init(id: Int, session: BonjourSession) {
            self.id = id
            self.session = session
        }
    }

    /// One instance on its way to an address: first its host name, then that name's address.
    private struct Lookup {
        let instance: Instance
        let token: Token
        /// The running DNS-SD query, nil once it is done and released.
        var query: DNSServiceRef?
        var hostname: String?
    }

    private let queue = DispatchSerialQueue(label: "SeineKit.bonjour")
    private let continuation: AsyncStream<BonjourSighting>.Continuation
    /// The running query for the list of service types, and what its callback finds the
    /// session back with.
    private var typeQuery: DNSServiceRef?
    private var typeToken: Token?
    private var browsers: [String: NWBrowser] = [:]
    private var lookups: [Int: Lookup] = [:]
    /// The instances a lookup was started for, so none is resolved twice.
    private var resolving: Set<Instance> = []
    private var isStopped = false

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(continuation: AsyncStream<BonjourSighting>.Continuation) {
        self.continuation = continuation
    }

    nonisolated func start() {
        queue.async { self.assumeIsolated { $0.listTypes() } }
    }

    nonisolated func stop() {
        queue.async { self.assumeIsolated { $0.shutDown() } }
    }

    /// Asks which service types are announced on the network. Every answer starts a browser
    /// for that type.
    private func listTypes() {
        guard !isStopped, typeQuery == nil else { return }
        let token = Token(id: 0, session: self)
        let status = DNSServiceBrowse(
            &typeQuery, 0, 0, Self.typeOfTypes, "local.",
            { _, flags, _, error, name, type, _, context in
                guard let context, error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0, let name, let type else { return }
                // A type is announced as the instance `_airplay` of the "type" `_tcp.local.`.
                let transport = String(cString: type).split(separator: ".").first.map(String.init) ?? "_tcp"
                let found = "\(String(cString: name)).\(transport)"
                let token = Unmanaged<Token>.fromOpaque(context).takeUnretainedValue()
                token.session.assumeIsolated { $0.browse(found) }
            },
            Unmanaged.passUnretained(token).toOpaque()
        )
        guard status == kDNSServiceErr_NoError, let typeQuery else { return }
        typeToken = token
        DNSServiceSetDispatchQueue(typeQuery, queue)
    }

    /// Starts a browser for the instances of one service type.
    private func browse(_ type: String) {
        guard !isStopped, browsers[type] == nil, browsers.count < Self.maximumTypes else { return }
        let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: NWParameters())
        browser.browseResultsChangedHandler = { results, _ in
            self.assumeIsolated { $0.found(results, ofType: type) }
        }
        browser.stateUpdateHandler = { state in
            // A browser that failed is done for; a new one is not started, the scan goes on
            // with what the others find.
            if case .failed = state { self.assumeIsolated { $0.browsers[type]?.cancel() } }
        }
        browsers[type] = browser
        browser.start(queue: queue)
    }

    private func found(_ results: Set<NWBrowser.Result>, ofType type: String) {
        for result in results {
            guard case let .service(name, _, domain, _) = result.endpoint else { continue }
            resolve(Instance(name: name, type: type, domain: domain))
        }
    }

    /// Asks which host an instance lives on.
    private func resolve(_ instance: Instance) {
        guard !isStopped, resolving.count < Self.maximumInstances, resolving.insert(instance).inserted else { return }
        let token = Token(id: resolving.count, session: self)
        var lookup = Lookup(instance: instance, token: token)
        // The pointer does not keep the token alive; the `lookups` table does, for as long as a
        // query that could call back exists.
        let status = DNSServiceResolve(
            &lookup.query, 0, 0, instance.name, instance.type, instance.domain,
            { _, _, _, error, _, host, _, _, _, context in
                guard let context else { return }
                let token = Unmanaged<Token>.fromOpaque(context).takeUnretainedValue()
                let hostname = error == kDNSServiceErr_NoError ? host.map { String(cString: $0) } : nil
                token.session.assumeIsolated { $0.resolved(token.id, hostname: hostname) }
            },
            Unmanaged.passUnretained(token).toOpaque()
        )
        guard status == kDNSServiceErr_NoError, let query = lookup.query else { return }
        lookups[token.id] = lookup
        DNSServiceSetDispatchQueue(query, queue)
    }

    /// The host is known. Next question: its IPv4 address.
    private func resolved(_ id: Int, hostname: String?) {
        guard var lookup = lookups[id] else { return }
        release(&lookup)
        lookups[id] = nil
        guard !isStopped, let hostname else { return }
        lookup.hostname = hostname
        let status = DNSServiceGetAddrInfo(
            &lookup.query, 0, 0, DNSServiceProtocol(kDNSServiceProtocol_IPv4), hostname,
            { _, flags, _, error, _, address, _, context in
                guard let context, error == kDNSServiceErr_NoError, flags & kDNSServiceFlagsAdd != 0,
                      let address, Int32(address.pointee.sa_family) == AF_INET,
                      let found = IPv4Address(networkBytes: Sockets.bytes(of: address).dropFirst(4))
                else { return }
                let token = Unmanaged<Token>.fromOpaque(context).takeUnretainedValue()
                token.session.assumeIsolated { $0.located(token.id, at: found) }
            },
            Unmanaged.passUnretained(lookup.token).toOpaque()
        )
        guard status == kDNSServiceErr_NoError, let query = lookup.query else { return }
        lookups[id] = lookup
        DNSServiceSetDispatchQueue(query, queue)
    }

    private func located(_ id: Int, at address: IPv4Address) {
        guard var lookup = lookups[id] else { return }
        release(&lookup)
        lookups[id] = nil
        guard !isStopped else { return }
        continuation.yield(BonjourSighting(
            address: address,
            service: BonjourService(type: lookup.instance.type, name: lookup.instance.name),
            hostname: lookup.hostname.flatMap(Hostname.cleaned)
        ))
    }

    /// Ends the running query of a lookup and closes its connection to the system's Bonjour
    /// service.
    private func release(_ lookup: inout Lookup) {
        if let query = lookup.query { DNSServiceRefDeallocate(query) }
        lookup.query = nil
    }

    /// Closes every browser and every query. After this no callback arrives any more: both
    /// libraries deliver on this queue, and this runs on it.
    private func shutDown() {
        guard !isStopped else { return }
        isStopped = true
        if let typeQuery { DNSServiceRefDeallocate(typeQuery) }
        typeQuery = nil
        typeToken = nil
        for browser in browsers.values { browser.cancel() }
        browsers.removeAll()
        for var lookup in lookups.values { release(&lookup) }
        lookups.removeAll()
        continuation.finish()
    }
}
