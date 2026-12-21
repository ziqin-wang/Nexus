import CoreWLAN
import Darwin
import Foundation
import Network
import SystemConfiguration

/// Reads this Mac's network state through local system interfaces. It sends no packets, needs no
/// special permission, never reads proxy settings, and never reads the Wi-Fi network name
/// (that would need Location permission). Nothing is read before `start`.
///
/// Readings: path status (NWPathMonitor), primary interface, its addresses, routers and DNS
/// servers (SCDynamicStore), tunnel interfaces present (getifaddrs, addresses not kept), Wi-Fi
/// link figures (CoreWLAN), the router's hardware address (neighbour table, only that entry
/// kept) and each interface's byte counters (names and counts only).
public final class SystemNetworkSource: NetworkObservationSource, @unchecked Sendable {
    public let mode = AppMode.live
    public let meter = ObservationCostMeter()

    // Everything below is touched only on `queue`.
    private let queue = DispatchQueue(label: "local.nexus.network-observation", qos: .utility)
    private var sink: NetworkReadingSink?
    private var monitor: NWPathMonitor?
    private var store: SCDynamicStore?
    private var lastConfiguration: NetworkConfigurationReading?
    private var running = false

    public init() {}

    public func start(_ sink: NetworkReadingSink) {
        queue.async { [self] in
            guard !running else { return }
            running = true
            self.sink = sink
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self, self.running else { return }
                let reading = self.meter.measure(.pathMonitor) { SystemNetworkParsing.path(path) }
                self.sink?.send(.path(reading), .event)
            }
            monitor.start(queue: queue)
            self.monitor = monitor
            startDynamicStore()
        }
    }

    public func refresh() {
        queue.async { [self] in
            guard running, let sink else { return }
            if let path = monitor?.currentPath {
                sink.send(.path(meter.measure(.pathMonitor) { SystemNetworkParsing.path(path) }), .read)
            }
            sendConfiguration(.read)
            sink.send(.tunnels(meter.measure(.interfaceList) { SystemNetworkReaders.tunnels() }), .read)
            sink.send(.wifi(meter.measure(.wireless) { SystemNetworkReaders.wifi() }), .read)
            // A tunnel's router has no link-layer address, so the neighbour table is not consulted.
            let viaTunnel = lastConfiguration?.primaryInterface.map(NetworkInterfaceKind.isTunnelName) ?? false
            let router = viaTunnel ? nil : lastConfiguration?.routerV4
            sink.send(.gatewayHardware(meter.measure(.neighborTable) {
                router.map(SystemNetworkReaders.neighborHardware(for:)) ?? .unavailable(.notPresent)
            }), .read)
            sink.send(.counters(meter.measure(.interfaceCounters) { SystemNetworkReaders.counters() }), .read)
        }
    }

    public func stop() {
        queue.async { [self] in
            guard running else { return }
            running = false
            monitor?.cancel()
            monitor = nil
            if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
            store = nil
            sink = nil
            lastConfiguration = nil
        }
    }

    // MARK: System configuration

    private enum Key {
        static let globalIPv4 = "State:/Network/Global/IPv4"
        static let globalIPv6 = "State:/Network/Global/IPv6"
        static let globalDNS = "State:/Network/Global/DNS"
        static let interfaces = "State:/Network/Interface"
        // Explicit keys only: a broad `Global/.*` pattern would also match the proxy settings.
        static let interfacePatterns = ["State:/Network/Interface/[^/]+/IPv4", "State:/Network/Interface/[^/]+/IPv6"]
    }

    private func startDynamicStore() {
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            let source = Unmanaged<SystemNetworkSource>.fromOpaque(info).takeUnretainedValue()
            source.sendConfiguration(.event)
        }
        guard let store = SCDynamicStoreCreate(nil, "NEXUS network observation" as CFString, callback, &context) else {
            return
        }
        SCDynamicStoreSetNotificationKeys(store, [Key.globalIPv4, Key.globalIPv6, Key.globalDNS, Key.interfaces] as CFArray, Key.interfacePatterns as CFArray)
        SCDynamicStoreSetDispatchQueue(store, queue)
        self.store = store
        sendConfiguration(.read)
    }

    /// Called on `queue` (the dynamic store delivers its callbacks there).
    private func sendConfiguration(_ delivery: NetworkDelivery) {
        guard running, let store else { return }
        let reading = meter.measure(.systemConfiguration) { () -> NetworkConfigurationReading in
            func dictionary(_ key: String) -> [String: Any]? { SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] }
            let g4 = dictionary(Key.globalIPv4), g6 = dictionary(Key.globalIPv6)
            let p4 = g4?["PrimaryInterface"] as? String, p6 = g6?["PrimaryInterface"] as? String
            return SystemNetworkParsing.configuration(
                global4: g4, global6: g6, dns: dictionary(Key.globalDNS),
                interface4: p4.flatMap { dictionary("State:/Network/Interface/\($0)/IPv4") },
                interface6: (p6 ?? p4).flatMap { dictionary("State:/Network/Interface/\($0)/IPv6") })
        }
        lastConfiguration = reading
        sink?.send(.configuration(reading), delivery)
    }
}

// MARK: - Readers (system calls)

enum SystemNetworkReaders {
    /// Byte counters of every interface except loopback (`NET_RT_IFLIST2`). Rates are worked out
    /// by the snapshot from two readings.
    static func counters() -> Measured<[InterfaceCounter]> {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return .unavailable(.collectionFailed) }
        length += 1024 // an interface may appear between the two calls
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return .unavailable(.collectionFailed) }
        return .value(SystemNetworkParsing.interfaceCounters(Array(buffer.prefix(length))))
    }

    static func wifi() -> Measured<WiFiReading> {
        guard let iface = CWWiFiClient.shared().interface(), let name = iface.interfaceName else { return .unavailable(.notPresent) }
        let power = iface.powerOn()
        let rssi = iface.rssiValue()
        // CoreWLAN reports 0 dBm when the interface is not associated.
        guard power, rssi != 0 else { return .value(WiFiReading(interfaceName: name, isPoweredOn: power, isAssociated: false)) }
        let noise = iface.noiseMeasurement()
        let rate = iface.transmitRate()
        let channel = iface.wlanChannel().map {
            WiFiChannel(number: $0.channelNumber, band: SystemNetworkParsing.band($0.channelBand.rawValue), widthMHz: SystemNetworkParsing.width($0.channelWidth.rawValue))
        }
        return .value(WiFiReading(interfaceName: name, isPoweredOn: true, isAssociated: true, rssi: rssi, noise: noise != 0 ? noise : nil,
                                  transmitRate: rate > 0 ? rate : nil, channel: channel,
                                  standard: SystemNetworkParsing.standard(iface.activePHYMode().rawValue),
                                  security: SystemNetworkParsing.security(iface.security().rawValue)))
    }

    /// Looks up the router in the IPv4 neighbour (ARP) table. Only the router's entry is kept.
    static func neighborHardware(for router: NetworkAddress) -> Measured<HardwareAddress> {
        guard router.family == .v4 else { return .unavailable(.notSupported) }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0 else { return .unavailable(.collectionFailed) }
        guard length > 0 else { return .unavailable(.awaitingSample) }
        length += length / 8 + 512
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return .unavailable(.collectionFailed) }
        guard let hw = SystemNetworkParsing.neighborHardware(for: router, in: Array(buffer.prefix(length))) else { return .unavailable(.awaitingSample) }
        return .value(hw)
    }

    /// Tunnel interfaces present, with whether they carry addresses. Addresses are not kept.
    static func tunnels() -> [TunnelInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var entries: [SystemNetworkParsing.InterfaceEntry] = []
        for ifa in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: ifa.pointee.ifa_name)
            guard NetworkInterfaceKind.isTunnelName(name) else { continue }
            var entry = SystemNetworkParsing.InterfaceEntry(name: name, isUp: ifa.pointee.ifa_flags & UInt32(IFF_UP) != 0, family: 0, bytes: [])
            if let sa = ifa.pointee.ifa_addr {
                entry.family = Int32(sa.pointee.sa_family)
                if entry.family == AF_INET {
                    entry.bytes = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin_addr) { Array($0) } }
                } else if entry.family == AF_INET6 {
                    entry.bytes = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) } }
                }
            }
            entries.append(entry)
        }
        return SystemNetworkParsing.tunnels(entries)
    }
}

// MARK: - Parsing (pure, tested with fictional input)

enum SystemNetworkParsing {
    static func path(_ p: NWPath) -> NetworkPathReading {
        let connectivity: NetworkConnectivity = switch p.status {
        case .satisfied: .satisfied
        case .requiresConnection: .requiresConnection
        default: .unsatisfied
        }
        var reason: UnsatisfiedReason?
        if connectivity != .satisfied {
            reason = switch p.unsatisfiedReason {
            case .cellularDenied: .cellularDenied
            case .wifiDenied: .wifiDenied
            case .localNetworkDenied: .localNetworkDenied
            case .vpnInactive: .vpnInactive
            default: .notAvailable
            }
        }
        let interfaces = p.availableInterfaces.map { i -> NetworkInterfaceRef in
            let kind: NetworkInterfaceKind = switch i.type {
            case .wifi: .wifi
            case .wiredEthernet: .wiredEthernet
            case .cellular: .cellular
            case .loopback: .loopback
            default: .other
            }
            return NetworkInterfaceRef(name: i.name, kind: kind)
        }
        return NetworkPathReading(connectivity: connectivity, unsatisfiedReason: reason, interfaces: interfaces,
                                  supportsIPv4: p.supportsIPv4, supportsIPv6: p.supportsIPv6, supportsDNS: p.supportsDNS,
                                  isExpensive: p.isExpensive, isConstrained: p.isConstrained)
    }

    static func configuration(global4: [String: Any]?, global6: [String: Any]?, dns: [String: Any]?,
                              interface4: [String: Any]?, interface6: [String: Any]?) -> NetworkConfigurationReading {
        var r = NetworkConfigurationReading()
        r.primaryInterface = global4?["PrimaryInterface"] as? String
        r.primaryInterfaceV6 = global6?["PrimaryInterface"] as? String
        r.routerV4 = (global4?["Router"] as? String).flatMap(NetworkAddress.init)
        r.routerV6 = (global6?["Router"] as? String).flatMap(NetworkAddress.init)
        r.dnsServers = ((dns?["ServerAddresses"] as? [String]) ?? []).compactMap(NetworkAddress.init)
        if let i4 = interface4 {
            let masks = (i4["SubnetMasks"] as? [String]) ?? []
            r.addressesV4 = ((i4["Addresses"] as? [String]) ?? []).enumerated().compactMap { i, text in
                NetworkAddress(text).map { InterfaceAddress($0, prefixLength: masks.indices.contains(i) ? prefixLength(mask: masks[i]) : nil) }
            }
        }
        if let i6 = interface6 {
            let lengths = (i6["PrefixLength"] as? [Int]) ?? []
            let flags = (i6["Flags"] as? [Int]) ?? []
            r.addressesV6 = ((i6["Addresses"] as? [String]) ?? []).enumerated().compactMap { i, text in
                guard let address = NetworkAddress(text) else { return nil }
                let f = flags.indices.contains(i) ? flags[i] : 0
                // Kernel address flags: IN6_IFF_DEPRECATED 0x10, IN6_IFF_TEMPORARY 0x80.
                return InterfaceAddress(address, prefixLength: lengths.indices.contains(i) ? lengths[i] : nil,
                                        isTemporary: f & 0x80 != 0, isDeprecated: f & 0x10 != 0)
            }
        }
        return r
    }

    static func prefixLength(mask: String) -> Int? {
        NetworkAddress(mask).map { $0.bytes.reduce(0) { $0 + $1.nonzeroBitCount } }
    }

    /// Byte counters from a NET_RT_IFLIST2 dump. Each RTM_IFINFO2 message (if_msghdr2, 64-bit
    /// counters) is followed by the interface's link-level sockaddr_dl, which holds its name.
    /// Address messages in between are skipped, and so is loopback.
    static func interfaceCounters(_ buffer: [UInt8]) -> [InterfaceCounter] {
        let header = MemoryLayout<if_msghdr2>.size
        var out: [InterfaceCounter] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + 4 <= raw.count {
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length > 0, offset + length <= raw.count else { break }
                defer { offset += length }
                guard Int32(raw[offset + 3]) == RTM_IFINFO2, length >= header + 8 else { continue }
                let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard message.ifm_flags & IFF_LOOPBACK == 0 else { continue }
                let sdl = offset + header
                let nameLength = Int(raw[sdl + 5])
                guard raw[sdl + 1] == UInt8(AF_LINK), nameLength > 0, sdl + 8 + nameLength <= offset + length,
                      let name = String(bytes: raw[(sdl + 8)..<(sdl + 8 + nameLength)], encoding: .utf8) else { continue }
                out.append(InterfaceCounter(name: name, received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes))
            }
        }
        return out
    }

    /// Finds the router's entry in a NET_RT_FLAGS/RTF_LLINFO dump: each message is an rt_msghdr,
    /// then the destination (sockaddr_inarp) and the link-layer address (sockaddr_dl).
    static func neighborHardware(for router: NetworkAddress, in buffer: [UInt8]) -> HardwareAddress? {
        let header = MemoryLayout<rt_msghdr>.size
        var offset = 0
        while offset + header <= buffer.count {
            let length = Int(UInt16(buffer[offset]) | UInt16(buffer[offset + 1]) << 8)
            guard length >= header, offset + length <= buffer.count else { break }
            let end = offset + length
            let sin = offset + header
            if sin + 8 <= end, buffer[sin + 1] == UInt8(AF_INET), Array(buffer[(sin + 4)..<(sin + 8)]) == router.bytes {
                let sdl = sin + roundUp(Int(buffer[sin]))
                if sdl + 8 <= end, buffer[sdl + 1] == UInt8(AF_LINK) {
                    let nameLength = Int(buffer[sdl + 5]), addressLength = Int(buffer[sdl + 6])
                    let start = sdl + 8 + nameLength
                    if addressLength == 6, start + 6 <= end, let hw = HardwareAddress(bytes: Array(buffer[start..<(start + 6)])) { return hw }
                }
            }
            offset = end
        }
        return nil
    }

    static func roundUp(_ n: Int) -> Int { n > 0 ? 1 + ((n - 1) | 3) : 4 }

    struct InterfaceEntry {
        var name: String
        var isUp: Bool
        var family: Int32
        var bytes: [UInt8]
    }

    static func tunnels(_ entries: [InterfaceEntry]) -> [TunnelInterface] {
        var order: [String] = []
        var found: [String: TunnelInterface] = [:]
        for e in entries where NetworkInterfaceKind.isTunnelName(e.name) {
            if found[e.name] == nil {
                order.append(e.name)
                found[e.name] = TunnelInterface(name: e.name, isUp: e.isUp, hasIPv4: false, hasRoutableIPv6: false)
            }
            if e.isUp { found[e.name]?.isUp = true }
            if e.family == AF_INET, e.bytes.count == 4 { found[e.name]?.hasIPv4 = true }
            if e.family == AF_INET6, e.bytes.count == 16, AddressScope.classify(e.bytes) != .linkLocal { found[e.name]?.hasRoutableIPv6 = true }
        }
        return order.compactMap { found[$0] }
    }

    // CoreWLAN enums by raw value, so newer SDK cases do not break older builds.
    static func band(_ raw: Int) -> WiFiBand? { [1: .ghz2, 2: .ghz5, 3: .ghz6][raw] }
    static func width(_ raw: Int) -> Int? { [1: 20, 2: 40, 3: 80, 4: 160][raw] }
    static func standard(_ raw: Int) -> WiFiStandard? { [1: .a, 2: .b, 3: .g, 4: .n, 5: .ac, 6: .ax, 7: .be][raw] }
    static func security(_ raw: Int) -> WiFiSecurity? {
        switch raw {
        case 0: .open
        case 1, 6: .wep
        case 2, 3, 4, 5, 11, 13: .personal
        case 7, 8, 9, 10, 12: .enterprise
        case 14, 15: .enhancedOpen
        default: nil
        }
    }
}
