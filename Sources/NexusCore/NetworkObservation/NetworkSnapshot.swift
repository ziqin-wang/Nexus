import Foundation

// MARK: - Sources

/// The local interface a reading came from. None of them sends a packet.
public enum ObservationSource: String, Sendable, CaseIterable, Hashable {
    case pathMonitor
    case systemConfiguration
    case interfaceList
    case wireless
    case neighborTable
    case interfaceCounters
    case power

    public var title: String {
        switch self {
        case .pathMonitor: L("Network path")
        case .systemConfiguration: L("System network state")
        case .interfaceList: L("Interface list")
        case .wireless: L("Wi-Fi")
        case .neighborTable: L("Neighbour table")
        case .interfaceCounters: L("Interface counters")
        case .power: L("Sleep and wake")
        }
    }

    /// The macOS interface behind the source, shown for traceability.
    public var api: String {
        switch self {
        case .pathMonitor: "Network · NWPathMonitor"
        case .systemConfiguration: "SystemConfiguration · SCDynamicStore"
        case .interfaceList: "getifaddrs"
        case .wireless: "CoreWLAN · CWInterface"
        case .neighborTable: "sysctl · NET_RT_FLAGS / ARP"
        case .interfaceCounters: "sysctl · NET_RT_IFLIST2"
        case .power: "NSWorkspace · sleep / wake"
        }
    }

    /// Event-driven sources report changes as they happen; the others are read on each refresh.
    public var isEventDriven: Bool {
        switch self {
        case .pathMonitor, .systemConfiguration, .power: true
        case .interfaceList, .wireless, .neighborTable, .interfaceCounters: false
        }
    }
}

/// A value with where and when it was observed.
public struct Observed<Value: Sendable & Equatable>: Sendable, Equatable {
    public var value: Measured<Value>
    public var source: ObservationSource
    public var observedAt: Date?

    public init(_ value: Measured<Value>, source: ObservationSource, at: Date?) {
        self.value = value
        self.source = source
        observedAt = at
    }

    public static func pending(_ source: ObservationSource) -> Observed {
        Observed(.unavailable(.awaitingSample), source: source, at: nil)
    }
}

// MARK: - Readings

public enum NetworkConnectivity: String, Sendable, Hashable {
    /// The system has a usable route. It does not prove that any particular server is reachable.
    case satisfied
    case unsatisfied
    /// A route exists but must be brought up first (for example an on-demand VPN).
    case requiresConnection
}

public enum UnsatisfiedReason: String, Sendable, Hashable {
    case notAvailable, cellularDenied, wifiDenied, localNetworkDenied, vpnInactive

    public var title: String {
        switch self {
        case .notAvailable: L("No network available")
        case .cellularDenied: L("Cellular access denied")
        case .wifiDenied: L("Wi-Fi access denied")
        case .localNetworkDenied: L("Local network access denied")
        case .vpnInactive: L("Required VPN not active")
        }
    }
}

public enum NetworkInterfaceKind: String, Sendable, Hashable {
    case wifi, wiredEthernet, cellular, loopback, tunnel, other

    public var title: String {
        switch self {
        case .wifi: L("Wi-Fi")
        case .wiredEthernet: L("Wired network")
        case .cellular: L("Cellular")
        case .loopback: L("Loopback")
        case .tunnel: L("Tunnel interface")
        case .other: L("Other interface")
        }
    }

    public var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .wiredEthernet: "cable.connector.horizontal"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .loopback: "arrow.triangle.2.circlepath"
        case .tunnel: "lock.shield"
        case .other: "network"
        }
    }

    /// Tunnel interfaces are recognised by name only (utun, ipsec, ppp, tun, tap). Nothing is
    /// inferred about the software that created them or what they carry.
    public static func isTunnelName(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap"].contains { name.hasPrefix($0) && name.dropFirst($0.count).allSatisfy(\.isNumber) }
    }

    /// Hardware that carries traffic off this Mac (as opposed to tunnels and other virtual interfaces).
    public var isPhysical: Bool { self == .wifi || self == .wiredEthernet || self == .cellular }
}

public struct NetworkInterfaceRef: Sendable, Hashable {
    public var name: String
    public var kind: NetworkInterfaceKind

    public init(name: String, kind: NetworkInterfaceKind) {
        self.name = name
        self.kind = NetworkInterfaceKind.isTunnelName(name) ? .tunnel : kind
    }
}

/// What the system's path monitor reports.
public struct NetworkPathReading: Sendable, Equatable {
    public var connectivity: NetworkConnectivity
    public var unsatisfiedReason: UnsatisfiedReason?
    /// Usable interfaces in the system's order of preference.
    public var interfaces: [NetworkInterfaceRef]
    public var supportsIPv4: Bool
    public var supportsIPv6: Bool
    public var supportsDNS: Bool
    /// Metered, such as cellular or a phone's hotspot.
    public var isExpensive: Bool
    /// Low Data Mode.
    public var isConstrained: Bool

    public init(connectivity: NetworkConnectivity, unsatisfiedReason: UnsatisfiedReason? = nil, interfaces: [NetworkInterfaceRef],
                supportsIPv4: Bool, supportsIPv6: Bool, supportsDNS: Bool, isExpensive: Bool = false, isConstrained: Bool = false) {
        self.connectivity = connectivity
        self.unsatisfiedReason = unsatisfiedReason
        self.interfaces = interfaces
        self.supportsIPv4 = supportsIPv4
        self.supportsIPv6 = supportsIPv6
        self.supportsDNS = supportsDNS
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }
}

public struct InterfaceAddress: Sendable, Hashable {
    public var address: NetworkAddress
    public var prefixLength: Int?
    /// IPv6 privacy address; the system replaces it regularly.
    public var isTemporary: Bool
    public var isDeprecated: Bool

    public init(_ address: NetworkAddress, prefixLength: Int? = nil, isTemporary: Bool = false, isDeprecated: Bool = false) {
        self.address = address
        self.prefixLength = prefixLength
        self.isTemporary = isTemporary
        self.isDeprecated = isDeprecated
    }

    public var prefix: NetworkPrefix? { prefixLength.map { NetworkPrefix(address, length: $0) } }
}

/// The system's current network state: primary interface, its addresses, routers and resolvers.
/// Proxy settings are never read.
public struct NetworkConfigurationReading: Sendable, Equatable {
    public var primaryInterface: String?
    public var primaryInterfaceV6: String?
    public var routerV4: NetworkAddress?
    public var routerV6: NetworkAddress?
    /// Addresses of the primary interface only.
    public var addressesV4: [InterfaceAddress]
    public var addressesV6: [InterfaceAddress]
    public var dnsServers: [NetworkAddress]

    public init(primaryInterface: String? = nil, primaryInterfaceV6: String? = nil, routerV4: NetworkAddress? = nil, routerV6: NetworkAddress? = nil,
                addressesV4: [InterfaceAddress] = [], addressesV6: [InterfaceAddress] = [], dnsServers: [NetworkAddress] = []) {
        self.primaryInterface = primaryInterface
        self.primaryInterfaceV6 = primaryInterfaceV6
        self.routerV4 = routerV4
        self.routerV6 = routerV6
        self.addressesV4 = addressesV4
        self.addressesV6 = addressesV6
        self.dnsServers = dnsServers
    }

    public static let empty = NetworkConfigurationReading()

    /// Global IPv6 prefixes of the primary interface (link-local addresses excluded).
    public var prefixesV6: [NetworkPrefix] {
        var seen: [NetworkPrefix] = []
        for a in addressesV6 where a.address.scope != .linkLocal {
            let p = NetworkPrefix(a.address, length: a.prefixLength ?? 64)
            if !seen.contains(p) { seen.append(p) }
        }
        return seen
    }
}

/// A tunnel interface. Only its presence and whether it carries addresses are kept; its
/// addresses are not stored.
public struct TunnelInterface: Sendable, Hashable {
    public var name: String
    public var isUp: Bool
    public var hasIPv4: Bool
    /// An IPv6 address other than link-local.
    public var hasRoutableIPv6: Bool

    public init(name: String, isUp: Bool, hasIPv4: Bool, hasRoutableIPv6: Bool) {
        self.name = name
        self.isUp = isUp
        self.hasIPv4 = hasIPv4
        self.hasRoutableIPv6 = hasRoutableIPv6
    }

    /// Up and carrying a routable address. macOS keeps several idle tunnel interfaces with only
    /// link-local addresses; those are not counted.
    public var isActive: Bool { isUp && (hasIPv4 || hasRoutableIPv6) }
}

public enum WiFiBand: String, Sendable, Hashable {
    case ghz2, ghz5, ghz6

    public var title: String {
        switch self {
        case .ghz2: "2.4 GHz"
        case .ghz5: "5 GHz"
        case .ghz6: "6 GHz"
        }
    }
}

public struct WiFiChannel: Sendable, Hashable {
    public var number: Int
    public var band: WiFiBand?
    public var widthMHz: Int?

    public init(number: Int, band: WiFiBand?, widthMHz: Int?) {
        self.number = number
        self.band = band
        self.widthMHz = widthMHz
    }
}

public enum WiFiStandard: String, Sendable, Hashable {
    case a, b, g, n, ac, ax, be

    public var title: String {
        switch self {
        case .a: "802.11a"
        case .b: "802.11b"
        case .g: "802.11g"
        case .n: "Wi-Fi 4"
        case .ac: "Wi-Fi 5"
        case .ax: "Wi-Fi 6"
        case .be: "Wi-Fi 7"
        }
    }
}

public enum WiFiSecurity: String, Sendable, Hashable {
    case open, enhancedOpen, wep, personal, enterprise

    public var title: String {
        switch self {
        case .open: L("Open (unencrypted)")
        case .enhancedOpen: L("Enhanced Open")
        case .wep: L("WEP")
        case .personal: L("WPA Personal")
        case .enterprise: L("WPA Enterprise")
        }
    }
}

/// Wi-Fi link readings. The network name is not read: macOS requires Location permission for
/// it and NEXUS does not ask for that.
public struct WiFiReading: Sendable, Equatable {
    public var interfaceName: String
    public var isPoweredOn: Bool
    public var isAssociated: Bool
    public var rssi: Int?
    public var noise: Int?
    public var transmitRate: Double?
    public var channel: WiFiChannel?
    public var standard: WiFiStandard?
    public var security: WiFiSecurity?

    public init(interfaceName: String, isPoweredOn: Bool, isAssociated: Bool, rssi: Int? = nil, noise: Int? = nil, transmitRate: Double? = nil,
                channel: WiFiChannel? = nil, standard: WiFiStandard? = nil, security: WiFiSecurity? = nil) {
        self.interfaceName = interfaceName
        self.isPoweredOn = isPoweredOn
        self.isAssociated = isAssociated
        self.rssi = rssi
        self.noise = noise
        self.transmitRate = transmitRate
        self.channel = channel
        self.standard = standard
        self.security = security
    }

    /// Signal-to-noise ratio in dB.
    public var snr: Int? {
        guard let rssi, let noise, noise < 0 else { return nil }
        return rssi - noise
    }
}

public enum PowerEvent: String, Sendable, Hashable {
    case willSleep, didWake
}

// MARK: - Traffic

/// The system's cumulative byte counters for one interface (loopback excluded).
public struct InterfaceCounter: Sendable, Equatable {
    public var name: String
    public var received: UInt64
    public var sent: UInt64

    public init(name: String, received: UInt64, sent: UInt64) {
        self.name = name
        self.received = received
        self.sent = sent
    }
}

public struct ByteCount: Sendable, Equatable {
    public var received: UInt64 = 0
    public var sent: UInt64 = 0

    public init(received: UInt64 = 0, sent: UInt64 = 0) {
        self.received = received
        self.sent = sent
    }

    public static func += (l: inout ByteCount, r: ByteCount) {
        l.received &+= r.received
        l.sent &+= r.sent
    }

    func rate(over seconds: TimeInterval) -> ThroughputSample {
        ThroughputSample(bytesInPerSecond: Double(received) / seconds, bytesOutPerSecond: Double(sent) / seconds)
    }
}

/// Traffic between two counter readings, kept apart by what it means.
///
/// - `link` is the physical interface carrying the connection. Every byte that leaves or reaches
///   this Mac over that link is counted once: traffic through a tunnel in its encapsulated form,
///   and local network traffic too. This is the figure shown by default.
/// - `tunnels` is what tunnel interfaces carried. The same data also crossed the link, so the two
///   must never be added.
/// - `allInterfaces` adds up every interface, virtual ones included. Data passing through a
///   tunnel, bridge or virtual machine interface is counted more than once, so it shows interface
///   activity, not how much was transferred.
public struct NetworkTraffic: Sendable, Equatable {
    public var interval: TimeInterval
    public var linkName: String?
    public var linkBytes: ByteCount?
    public var tunnelBytes: ByteCount?
    public var allBytes: ByteCount

    public var link: ThroughputSample? { linkBytes?.rate(over: interval) }
    public var tunnels: ThroughputSample? { tunnelBytes?.rate(over: interval) }
    public var allInterfaces: ThroughputSample { allBytes.rate(over: interval) }

    /// Interfaces without a reading in both tables, or whose counters went backwards (the
    /// interface was recreated), are left out of this interval.
    public static func between(_ old: [InterfaceCounter], _ new: [InterfaceCounter], seconds: TimeInterval, link: String?) -> NetworkTraffic? {
        guard seconds > 0 else { return nil }
        let before = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var traffic = NetworkTraffic(interval: seconds, linkName: link, allBytes: ByteCount())
        for c in new {
            guard let p = before[c.name], c.received >= p.received, c.sent >= p.sent else { continue }
            let d = ByteCount(received: c.received - p.received, sent: c.sent - p.sent)
            traffic.allBytes += d
            if NetworkInterfaceKind.isTunnelName(c.name) {
                var tunnels = traffic.tunnelBytes ?? ByteCount()
                tunnels += d
                traffic.tunnelBytes = tunnels
            }
            if c.name == link { traffic.linkBytes = d }
        }
        return traffic
    }
}

/// One update from a source. The store merges readings into the current snapshot.
public enum NetworkReading: Sendable, Equatable {
    case path(NetworkPathReading)
    case configuration(NetworkConfigurationReading)
    case tunnels([TunnelInterface])
    case wifi(Measured<WiFiReading>)
    /// The hardware address the neighbour table holds for the IPv4 router.
    case gatewayHardware(Measured<HardwareAddress>)
    /// Cumulative byte counters of every interface except loopback.
    case counters(Measured<[InterfaceCounter]>)
    case power(PowerEvent)

    public var source: ObservationSource {
        switch self {
        case .path: .pathMonitor
        case .configuration: .systemConfiguration
        case .tunnels: .interfaceList
        case .wifi: .wireless
        case .gatewayHardware: .neighborTable
        case .counters: .interfaceCounters
        case .power: .power
        }
    }

    public enum Availability: Sendable { case complete, partial, unavailable, failed }

    public var unavailableReason: UnavailableReason? {
        switch self {
        case .wifi(let m): m.unavailableReason
        case .gatewayHardware(let m): m.unavailableReason
        case .counters(let m): m.unavailableReason
        default: nil
        }
    }

    /// Whether the reading carried what it is meant to. A connected Wi-Fi reading without a
    /// signal strength is partial.
    public var availability: Availability {
        switch self {
        case .wifi(.value(let w)): w.isPoweredOn && w.isAssociated && w.rssi == nil ? .partial : .complete
        case .wifi(.unavailable(let r)), .gatewayHardware(.unavailable(let r)), .counters(.unavailable(let r)):
            r == .collectionFailed ? .failed : .unavailable
        default: .complete
        }
    }
}

// MARK: - Snapshot

/// Everything NEXUS currently knows about the network, each part with its source and time.
public struct NetworkSnapshot: Sendable, Equatable {
    public var path: Observed<NetworkPathReading>
    public var configuration: Observed<NetworkConfigurationReading>
    public var tunnels: Observed<[TunnelInterface]>
    public var wifi: Observed<WiFiReading>
    public var gatewayHardware: Observed<HardwareAddress>
    /// The latest counters, kept only to compute the next interval.
    public var counters: Observed<[InterfaceCounter]>
    public var traffic: Observed<NetworkTraffic>
    public var isAsleep = false
    public var lastWake: Date?
    /// Increases whenever the attachment changes (interface, router, tunnel route, wake), so
    /// results started on an earlier attachment can be told apart and discarded.
    public var epoch = 0
    public var mode: AppMode

    public init(mode: AppMode) {
        self.mode = mode
        path = .pending(.pathMonitor)
        configuration = .pending(.systemConfiguration)
        tunnels = .pending(.interfaceList)
        wifi = .pending(.wireless)
        gatewayHardware = .pending(.neighborTable)
        counters = .pending(.interfaceCounters)
        traffic = .pending(.interfaceCounters)
    }

    public mutating func apply(_ reading: NetworkReading, at date: Date) {
        switch reading {
        case .path(let r): path = Observed(.value(r), source: .pathMonitor, at: date)
        case .configuration(let r): configuration = Observed(.value(r), source: .systemConfiguration, at: date)
        case .tunnels(let r): tunnels = Observed(.value(r), source: .interfaceList, at: date)
        case .wifi(let r): wifi = Observed(r, source: .wireless, at: date)
        case .gatewayHardware(let r): gatewayHardware = Observed(r, source: .neighborTable, at: date)
        case .counters(let r):
            let previous = counters
            counters = Observed(r, source: .interfaceCounters, at: date)
            traffic = Observed(trafficSince(previous, now: r, at: date), source: .interfaceCounters, at: date)
        case .power(.willSleep): isAsleep = true
        case .power(.didWake):
            isAsleep = false
            lastWake = date
        }
    }

    // MARK: Derived facts (direct readings only)

    public var isConnected: Bool { path.value.value?.connectivity == .satisfied }

    /// The interface carrying the default route.
    public var primaryInterface: NetworkInterfaceRef? {
        guard let config = configuration.value.value, let name = config.primaryInterface ?? config.primaryInterfaceV6 else { return nil }
        if let known = path.value.value?.interfaces.first(where: { $0.name == name }) { return known }
        if let wifi = wifi.value.value, wifi.interfaceName == name { return NetworkInterfaceRef(name: name, kind: .wifi) }
        return NetworkInterfaceRef(name: name, kind: .other)
    }

    public var isDefaultRouteViaTunnel: Bool { primaryInterface?.kind == .tunnel }

    /// The physical interface (Wi-Fi, wired, cellular) carrying the connection, also when the
    /// default route goes through a tunnel. Nil when not connected.
    public var physicalLink: NetworkInterfaceRef? {
        guard isConnected, let path = path.value.value else { return nil }
        if let primary = primaryInterface, primary.kind.isPhysical { return primary }
        return path.interfaces.first { $0.kind.isPhysical }
    }

    /// Counters from before the latest wake are not compared with later ones: the interval would
    /// span the sleep.
    private func trafficSince(_ previous: Observed<[InterfaceCounter]>, now: Measured<[InterfaceCounter]>, at date: Date) -> Measured<NetworkTraffic> {
        guard case .value(let new) = now else { return .unavailable(now.unavailableReason ?? .collectionFailed) }
        guard let old = previous.value.value, let then = previous.observedAt, !isFromBeforeWake(then), !isAsleep,
              let traffic = NetworkTraffic.between(old, new, seconds: date.timeIntervalSince(then), link: physicalLink?.name)
        else { return .unavailable(.awaitingSample) }
        return .value(traffic)
    }

    public var activeTunnels: [TunnelInterface] { (tunnels.value.value ?? []).filter(\.isActive) }

    /// Wi-Fi readings that describe the current link (associated and on the primary interface or
    /// the only Wi-Fi interface in use).
    public var currentWiFi: WiFiReading? {
        guard let w = wifi.value.value, w.isPoweredOn, w.isAssociated else { return nil }
        return w
    }

    /// True when a value was observed before the most recent wake and has not been re-read since.
    public func isFromBeforeWake(_ observedAt: Date?) -> Bool {
        guard let lastWake else { return false }
        guard let observedAt else { return false }
        return observedAt < lastWake
    }
}
