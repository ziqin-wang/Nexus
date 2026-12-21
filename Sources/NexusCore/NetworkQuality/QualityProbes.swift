import Darwin
import Foundation
import Network

/// The only two things the network module ever sends, and only through `LiveQualityProber`
/// behind its gate: one ICMP echo to the router's literal address, and one TCP handshake with a
/// confirmed target, closed as soon as it completes. No payload, no HTTP, no stored credentials.
enum QualityProbes {
    /// Connects and closes. Answered = the handshake completed; a timeout = no answer.
    static func handshake(host: String, port: Int, timeout: Double) async -> QualityOutcome {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)), !host.isEmpty else { return .failed }
        do {
            return try await withTimeout(seconds: timeout) { await connect(host: host, port: port) }
        } catch {
            return .noAnswer
        }
    }

    private static func connect(host: String, port: NWEndpoint.Port) async -> QualityOutcome {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let start = DispatchTime.now()
        let resumed = LockedValue(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<QualityOutcome, Never>) in
                connection.stateUpdateHandler = { state in
                    func finish(_ outcome: QualityOutcome) {
                        let first = resumed.withLock { done -> Bool in
                            defer { done = true }
                            return !done
                        }
                        guard first else { return }
                        connection.cancel()
                        cont.resume(returning: outcome)
                    }
                    switch state {
                    case .ready:
                        finish(.answered(ms: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000))
                    case .failed(let error), .waiting(let error):
                        if case .posix(let code) = error, code == .ETIMEDOUT { finish(.noAnswer) } else { finish(.failed) }
                    case .cancelled:
                        finish(.noAnswer)
                    default:
                        break
                    }
                }
                connection.start(queue: .global(qos: .utility))
            }
        } onCancel: {
            connection.cancel()
        }
    }

    /// One echo to a literal address (never a name: nothing is looked up).
    static func echo(_ address: String, timeout: Double) async -> QualityOutcome {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: ICMPEcho.ping(address, timeout: timeout))
            }
        }
    }
}

/// Unprivileged ICMP echo through a datagram ICMP socket (no root, no raw sockets).
public enum ICMPEcho {
    /// Internet checksum (RFC 1071).
    public static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum &+= UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count { sum &+= UInt32(bytes[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) &+ (sum >> 16) }
        return ~UInt16(truncatingIfNeeded: sum)
    }

    /// An echo request: type 8 for IPv4, 128 for IPv6 (the kernel fills the v6 checksum).
    public static func packet(identifier: UInt16, sequence: UInt16, v6: Bool) -> [UInt8] {
        var p: [UInt8] = [v6 ? 128 : 8, 0, 0, 0,
                          UInt8(identifier >> 8), UInt8(identifier & 0xFF),
                          UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        p += Array("NEXUS-PROBE-0000".utf8)
        if !v6 {
            let c = checksum(p)
            p[2] = UInt8(c >> 8); p[3] = UInt8(c & 0xFF)
        }
        return p
    }

    /// True if `reply` is an echo reply for our sequence (IPv4 replies may include the IP header).
    public static func isReply(_ reply: [UInt8], sequence: UInt16, v6: Bool) -> Bool {
        var offset = 0
        if !v6, let first = reply.first, first >> 4 == 4 { offset = Int(first & 0x0F) * 4 }
        guard reply.count >= offset + 8 else { return false }
        guard reply[offset] == (v6 ? 129 : 0) else { return false }
        return UInt16(reply[offset + 6]) << 8 | UInt16(reply[offset + 7]) == sequence
    }

    static func ping(_ address: String, timeout: Double) -> QualityOutcome {
        var storage = sockaddr_storage()
        let length: socklen_t
        let family: Int32
        var v4 = sockaddr_in(), v6 = sockaddr_in6()
        if inet_pton(AF_INET, address, &v4.sin_addr) == 1 {
            v4.sin_family = sa_family_t(AF_INET)
            v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutableBytes(of: &storage) { dst in withUnsafeBytes(of: v4) { dst.copyMemory(from: $0) } }
            (length, family) = (socklen_t(MemoryLayout<sockaddr_in>.size), AF_INET)
        } else if inet_pton(AF_INET6, address, &v6.sin6_addr) == 1 {
            v6.sin6_family = sa_family_t(AF_INET6)
            v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            withUnsafeMutableBytes(of: &storage) { dst in withUnsafeBytes(of: v6) { dst.copyMemory(from: $0) } }
            (length, family) = (socklen_t(MemoryLayout<sockaddr_in6>.size), AF_INET6)
        } else {
            return .failed
        }
        let isV6 = family == AF_INET6
        let fd = socket(family, SOCK_DGRAM, isV6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
        guard fd >= 0 else { return .failed }
        defer { close(fd) }
        let sequence = UInt16.random(in: 1...UInt16.max)
        let packet = packet(identifier: UInt16(truncatingIfNeeded: getpid()), sequence: sequence, v6: isV6)
        let start = DispatchTime.now()
        let sent = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, buf.baseAddress, buf.count, 0, $0, length) }
            }
        }
        guard sent == packet.count else { return .failed }
        let deadline = start.uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var buffer = [UInt8](repeating: 0, count: 1_500)
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let remainingMs = Int32((deadline - DispatchTime.now().uptimeNanoseconds) / 1_000_000)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, max(1, remainingMs)) <= 0 { break }
            let n = recv(fd, &buffer, buffer.count, 0)
            if n > 0, isReply(Array(buffer.prefix(n)), sequence: sequence, v6: isV6) {
                return .answered(ms: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
            }
        }
        return .noAnswer
    }
}
