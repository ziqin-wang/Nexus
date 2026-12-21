import Foundation

/// One observed change. A change is a fact about the network, never a judgement that
/// something is wrong.
public struct NetworkChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case connected(via: NetworkInterfaceRef?)
        case disconnected(reason: UnsatisfiedReason?)
        case primaryInterface(from: NetworkInterfaceRef?, to: NetworkInterfaceRef?)
        case router(AddressFamily, from: NetworkAddress?, to: NetworkAddress?)
        /// Same router address, different device.
        case gatewayHardware(from: HardwareAddress, to: HardwareAddress)
        case ipv4Address(from: [NetworkAddress], to: [NetworkAddress])
        case ipv6Prefixes(from: [NetworkPrefix], to: [NetworkPrefix])
        case dnsServers(from: [NetworkAddress], to: [NetworkAddress])
        case familySupport(AddressFamily, available: Bool)
        case metered(Bool)
        case lowDataMode(Bool)
        case wifiPower(on: Bool)
        case wifiAssociation(joined: Bool)
        case wifiChannel(from: WiFiChannel?, to: WiFiChannel?)
        case tunnelRoute(viaTunnel: Bool)
        case activeTunnels(from: Int, to: Int)
        case sleep
        case wake
        /// Measured from the wake to the first fresh report of a usable network.
        case readyAfterWake(seconds: Double)

        /// Ordering for choosing the headline of a group of simultaneous changes.
        public var rank: Int {
            switch self {
            case .sleep, .wake: 100
            case .disconnected: 96
            case .connected: 95
            case .tunnelRoute: 82
            case .primaryInterface: 80
            case .router: 70
            case .gatewayHardware: 65
            case .wifiPower: 60
            case .wifiAssociation: 58
            case .ipv4Address: 50
            case .ipv6Prefixes: 48
            case .familySupport: 45
            case .dnsServers: 40
            case .activeTunnels: 35
            case .wifiChannel: 30
            case .metered: 25
            case .lowDataMode: 24
            case .readyAfterWake: 20
            }
        }

        /// Changes after which earlier results describe a different attachment.
        public var startsNewAttachment: Bool {
            switch self {
            case .connected, .disconnected, .primaryInterface, .router, .gatewayHardware, .tunnelRoute, .wake: true
            default: false
            }
        }
    }

    public let id: Int
    public let at: Date
    public let kind: Kind
    public let source: ObservationSource
    /// How long the network was unavailable before a `connected` change, measured directly.
    public var outage: TimeInterval?
}

/// Compares each newly known value with the last known value of the same field. Unknown
/// values (not yet read, read failed) neither create changes nor erase what is known.
public struct NetworkChangeDetector: Sendable {
    private var path: NetworkPathReading?
    private var configuration: NetworkConfigurationReading?
    private var primary: NetworkInterfaceRef??
    private var viaTunnel: Bool?
    private var gateway: (router: NetworkAddress, hardware: HardwareAddress)?
    private var wifi: WiFiReading?
    private var activeTunnelCount: Int?

    public init() {}

    public mutating func detect(_ reading: NetworkReading, in snapshot: NetworkSnapshot) -> [NetworkChange.Kind] {
        var out: [NetworkChange.Kind] = []
        switch reading {
        case .path(let b):
            if let a = path {
                let wasUp = a.connectivity == .satisfied, isUp = b.connectivity == .satisfied
                if !wasUp && isUp { out.append(.connected(via: snapshot.primaryInterface ?? b.interfaces.first)) }
                if wasUp && !isUp { out.append(.disconnected(reason: b.unsatisfiedReason)) }
                if wasUp && isUp {
                    if a.supportsIPv4 != b.supportsIPv4 { out.append(.familySupport(.v4, available: b.supportsIPv4)) }
                    if a.supportsIPv6 != b.supportsIPv6 { out.append(.familySupport(.v6, available: b.supportsIPv6)) }
                }
                if a.isExpensive != b.isExpensive { out.append(.metered(b.isExpensive)) }
                if a.isConstrained != b.isConstrained { out.append(.lowDataMode(b.isConstrained)) }
            }
            path = b

        case .configuration(let b):
            let newPrimary = snapshot.primaryInterface
            if let a = configuration {
                if case .some(let old) = primary, old?.name != newPrimary?.name { out.append(.primaryInterface(from: old, to: newPrimary)) }
                if a.routerV4 != b.routerV4 { out.append(.router(.v4, from: a.routerV4, to: b.routerV4)) }
                if a.routerV6 != b.routerV6 { out.append(.router(.v6, from: a.routerV6, to: b.routerV6)) }
                let v4a = a.addressesV4.map(\.address), v4b = b.addressesV4.map(\.address)
                if Set(v4a) != Set(v4b) { out.append(.ipv4Address(from: v4a, to: v4b)) }
                if Set(a.prefixesV6) != Set(b.prefixesV6) { out.append(.ipv6Prefixes(from: a.prefixesV6, to: b.prefixesV6)) }
                // Resolver order matters to the system, so a reordering counts as a change.
                if a.dnsServers != b.dnsServers { out.append(.dnsServers(from: a.dnsServers, to: b.dnsServers)) }
            }
            let tunnel = snapshot.isDefaultRouteViaTunnel
            if let viaTunnel, viaTunnel != tunnel { out.append(.tunnelRoute(viaTunnel: tunnel)) }
            configuration = b
            primary = .some(newPrimary)
            viaTunnel = tunnel

        case .gatewayHardware(.value(let hw)):
            if let router = snapshot.configuration.value.value?.routerV4 {
                if let g = gateway, g.router == router, g.hardware != hw { out.append(.gatewayHardware(from: g.hardware, to: hw)) }
                gateway = (router, hw)
            }

        case .wifi(.value(let b)):
            if let a = wifi {
                if a.isPoweredOn != b.isPoweredOn {
                    out.append(.wifiPower(on: b.isPoweredOn))
                } else if a.isAssociated != b.isAssociated {
                    out.append(.wifiAssociation(joined: b.isAssociated))
                } else if a.isAssociated, b.isAssociated, a.channel != b.channel {
                    out.append(.wifiChannel(from: a.channel, to: b.channel))
                }
            }
            wifi = b

        case .tunnels(let list):
            let count = list.filter(\.isActive).count
            if let activeTunnelCount, activeTunnelCount != count { out.append(.activeTunnels(from: activeTunnelCount, to: count)) }
            activeTunnelCount = count

        case .gatewayHardware(.unavailable), .wifi(.unavailable), .counters, .power:
            break
        }
        return out
    }
}

/// Changes that happen close together form one group, shown as one entry on the timeline.
public struct NetworkChangeGroup: Sendable, Equatable, Identifiable {
    public let id: Int
    public fileprivate(set) var changes: [NetworkChange]
    public let epoch: Int

    public var start: Date { changes.first?.at ?? .distantPast }
    public var end: Date { changes.last?.at ?? .distantPast }

    /// The most significant change; the earliest one wins a tie.
    public var headline: NetworkChange {
        changes.enumerated().max { l, r in
            l.element.kind.rank != r.element.kind.rank ? l.element.kind.rank < r.element.kind.rank : l.offset > r.offset
        }!.element
    }
}

public struct NetworkChangeLog: Sendable, Equatable {
    public private(set) var groups: [NetworkChangeGroup] = []
    /// Changes less than this far apart join one group. Display grouping only.
    public var window: TimeInterval = 5
    public var capacity = 400
    private var nextID = 1

    public init() {}

    public var changes: [NetworkChange] { groups.flatMap(\.changes) }

    @discardableResult
    public mutating func record(_ kinds: [NetworkChange.Kind], at date: Date, source: ObservationSource, epoch: Int,
                                outage: TimeInterval? = nil) -> [NetworkChange] {
        guard !kinds.isEmpty else { return [] }
        var made: [NetworkChange] = []
        for kind in kinds {
            var change = NetworkChange(id: nextID, at: date, kind: kind, source: source)
            if case .connected = kind { change.outage = outage }
            nextID += 1
            made.append(change)
        }
        let joinsWake: Bool = {
            // The readiness measurement belongs with its wake, however long the network took.
            guard kinds.contains(where: { if case .readyAfterWake = $0 { true } else { false } }), let last = groups.last else { return false }
            return last.changes.contains { $0.kind == .wake }
        }()
        if let last = groups.indices.last, joinsWake || date.timeIntervalSince(groups[last].end) <= window, !kinds.contains(.sleep), !groups[last].changes.contains(where: { $0.kind == .sleep }) {
            groups[last].changes.append(contentsOf: made)
        } else {
            groups.append(NetworkChangeGroup(id: made[0].id, changes: made, epoch: epoch))
        }
        if groups.count > capacity { groups.removeFirst(groups.count - capacity) }
        return made
    }
}
