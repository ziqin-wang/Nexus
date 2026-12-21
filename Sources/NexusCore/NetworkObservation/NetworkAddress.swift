import CryptoKit
import Foundation

// Network observation (phase 2A): what this Mac reports about its network, read passively.
//
// Real addresses never leave NEXUS. Address types print only their family and scope in every
// text form Swift produces on its own (`description`, `debugDescription`, reflection used by
// `dump` and test failures), so a stray log line or failure message never carries one. On-screen
// text goes through `NetworkRedactor`, which shows a short per-launch tag unless the user turns
// redaction off in the local UI.

/// What kind of address range an address belongs to. Pure classification by published ranges.
public enum AddressScope: String, Sendable, CaseIterable {
    case unspecified, loopback, linkLocal, privateNetwork, sharedCarrier, benchmark, documentation, multicast, global

    public var title: String {
        switch self {
        case .unspecified: L("Unspecified")
        case .loopback: L("Loopback")
        case .linkLocal: L("Link-local")
        case .privateNetwork: L("Private")
        case .sharedCarrier: L("Carrier-shared")
        case .benchmark: L("Benchmark range")
        case .documentation: L("Documentation range")
        case .multicast: L("Multicast")
        case .global: L("Public")
        }
    }

    public var explanation: String {
        switch self {
        case .unspecified: L("No address assigned.")
        case .loopback: L("Reaches only this Mac.")
        case .linkLocal: L("Valid only on the directly attached network segment.")
        case .privateNetwork: L("A private range (RFC 1918 or IPv6 unique local). Not routed on the public internet.")
        case .sharedCarrier: L("The range carriers use for shared address translation (RFC 6598).")
        case .benchmark: L("The range reserved for network benchmarking (RFC 2544). Not routed on the public internet.")
        case .documentation: L("A range reserved for documentation and examples.")
        case .multicast: L("A multicast group address.")
        case .global: L("A publicly routable address.")
        }
    }

    static func classify(_ b: [UInt8]) -> AddressScope {
        func within(_ prefix: [UInt8], _ bits: Int) -> Bool {
            var remaining = bits
            for (i, p) in prefix.enumerated() where remaining > 0 {
                let take = min(8, remaining)
                let mask: UInt8 = take == 8 ? 0xFF : UInt8(truncatingIfNeeded: 0xFF << (8 - take))
                if b[i] & mask != p & mask { return false }
                remaining -= take
            }
            return true
        }
        if b.count == 4 {
            if b == [0, 0, 0, 0] { return .unspecified }
            if within([127], 8) { return .loopback }
            if within([169, 254], 16) { return .linkLocal }
            if within([10], 8) || within([172, 16], 12) || within([192, 168], 16) { return .privateNetwork }
            if within([100, 64], 10) { return .sharedCarrier }
            if within([198, 18], 15) { return .benchmark }
            if within([192, 0, 2], 24) || within([198, 51, 100], 24) || within([203, 0, 113], 24) { return .documentation }
            if within([224], 4) { return .multicast }
            return .global
        }
        if b.allSatisfy({ $0 == 0 }) { return .unspecified }
        if b.dropLast().allSatisfy({ $0 == 0 }) && b.last == 1 { return .loopback }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF { return classify(Array(b[12...])) }
        if within([0xFE, 0x80], 10) { return .linkLocal }
        if within([0xFC], 7) { return .privateNetwork }
        if within([0x20, 0x01, 0x0D, 0xB8], 32) { return .documentation }
        if within([0xFF], 8) { return .multicast }
        return .global
    }
}

/// IPv4 or IPv6.
public enum AddressFamily: String, Codable, Sendable, Hashable, CaseIterable {
    case v4, v6
    public var title: String { self == .v4 ? "IPv4" : "IPv6" }
}

/// An IP address observed on this Mac.
public struct NetworkAddress: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let family: AddressFamily
    let bytes: [UInt8]

    /// Parses standard notation; an IPv6 zone suffix (`%en0`) is dropped.
    public init?(_ text: String) {
        let plain = String(text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        guard let b = Self.bytes(plain) else { return nil }
        self.init(bytes: b)
    }

    init(bytes: [UInt8]) {
        self.bytes = bytes
        family = bytes.count == 4 ? .v4 : .v6
    }

    static func bytes(_ s: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, s, &v6) == 1 { return withUnsafeBytes(of: &v6) { Array($0) } }
        return nil
    }

    public var scope: AddressScope { AddressScope.classify(bytes) }

    /// Standard notation. For local display only, through `NetworkRedactor`.
    public var exposedText: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let ok = bytes.withUnsafeBytes { raw in
            inet_ntop(family == .v4 ? AF_INET : AF_INET6, raw.baseAddress, &buffer, socklen_t(buffer.count)) != nil
        }
        guard ok else { return "" }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// The network part for a prefix length, host bits cleared.
    public func masked(to prefixLength: Int) -> NetworkAddress {
        var out = bytes
        var remaining = max(0, prefixLength)
        for i in out.indices {
            let take = min(8, remaining)
            let mask: UInt8 = take >= 8 ? 0xFF : (take == 0 ? 0 : UInt8(truncatingIfNeeded: 0xFF << (8 - take)))
            out[i] &= mask
            remaining = max(0, remaining - take)
        }
        return NetworkAddress(bytes: out)
    }

    public var description: String { "<\(family.title) \(scope.rawValue)>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["family": family.rawValue, "scope": scope.rawValue], displayStyle: .struct) }
}

/// A network prefix such as an IPv6 /64. IPv6 temporary addresses rotate inside one prefix,
/// so prefixes, not addresses, are what identifies an IPv6 attachment.
public struct NetworkPrefix: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let network: NetworkAddress
    public let length: Int

    public init(_ address: NetworkAddress, length: Int) {
        network = address.masked(to: length)
        self.length = length
    }

    public var description: String { "<\(network.family.title) prefix /\(length)>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["length": length], displayStyle: .struct) }
}

/// A link-layer (MAC) address.
public struct HardwareAddress: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == 6, bytes.contains(where: { $0 != 0 }) else { return nil }
        self.bytes = bytes
    }

    /// Parses `aa:bb:cc:dd:ee:ff`.
    public init?(_ text: String) {
        let parts = text.split(separator: ":")
        guard parts.count == 6 else { return nil }
        let values = parts.compactMap { UInt8($0, radix: 16) }
        guard values.count == 6 else { return nil }
        self.init(bytes: values)
    }

    /// Set when the address was assigned locally rather than burnt in by the maker.
    public var isLocallyAdministered: Bool { bytes[0] & 0x02 != 0 }

    public var exposedText: String { bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }

    public var description: String { "<hardware address>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Turns addresses into on-screen text. With redaction on (the default) an address shows as its
/// scope, family and a short tag; the tag comes from a key made at launch, so equal addresses
/// share a tag within one run and tags cannot be linked across runs.
public struct NetworkRedactor: Sendable {
    public var revealsAddresses: Bool
    private let key: [UInt8]

    public init(revealsAddresses: Bool = false, key: [UInt8]? = nil) {
        self.revealsAddresses = revealsAddresses
        if let key {
            self.key = key
        } else {
            var generator = SystemRandomNumberGenerator()
            self.key = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
    }

    public func text(_ address: NetworkAddress) -> String {
        revealsAddresses ? address.exposedText : "\(address.scope.title) \(address.family.title) · \(tag(address.bytes))"
    }

    public func text(_ prefix: NetworkPrefix) -> String {
        revealsAddresses
            ? "\(prefix.network.exposedText)/\(prefix.length)"
            : L("%@ prefix /%@ · %@", prefix.network.scope.title, String(prefix.length), tag(prefix.network.bytes))
    }

    public func text(_ hardware: HardwareAddress) -> String {
        revealsAddresses ? hardware.exposedText : L("Hardware address · %@", tag(hardware.bytes))
    }

    public func tag(_ bytes: [UInt8]) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: bytes, using: SymmetricKey(data: key))
        return "#" + code.prefix(2).map { String(format: "%02X", $0) }.joined()
    }
}
