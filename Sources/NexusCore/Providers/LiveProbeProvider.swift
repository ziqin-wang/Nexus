import Foundation
import Network
import Darwin

/// Real probes. Each call first asks the `LiveAccessGate`; in Simulation mode it returns a
/// denial observation without touching the network. Targets come only from user configuration.
public final class LiveProbeProvider: ProbeProvider, @unchecked Sendable {
    private let gate: LiveAccessGate
    private let secrets: SecretStore
    private let session: URLSession
    public var isSimulated: Bool { false }

    public init(gate: LiveAccessGate, secrets: SecretStore) {
        self.gate = gate
        self.secrets = secrets
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["User-Agent": "NEXUS-HealthCheck/1.0"]
        session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    public static func secretKey(for probe:ProbeConfig) -> String {
        "probe.\(probe.id.uuidString)." + digest(Data((probe.target.url ?? "").utf8))
    }

    public func observe(_ probe: ProbeConfig) async -> ProbeObservation {
        let method = "\(probe.kind.title) · \(probe.ipFamily == .any ? "auto" : probe.ipFamily.title)"
        do {
            try gate.authorize(.networkProbes)
        } catch {
            return ProbeObservation(failure: .other(error.localizedDescription), method: method)
        }
        do {
            let validated = try probe.validated()
            return try await withTimeout(seconds: validated.timeout) { [self] in
                switch validated.kind {
                case .tcp: return try await tcp(validated, method: method)
                case .http: return try await http(validated, method: method)
                case .dns: return try await dns(validated, method: method)
                case .icmp: return try await ICMPEcho.ping(host: validated.target.host, family: validated.ipFamily, timeout: validated.timeout, method: method)
                }
            }
        } catch is TimeoutError {
            return ProbeObservation(failure: .timeout, method: method)
        } catch let e as ValidationError {
            return ProbeObservation(failure: .other(e.localizedDescription), method: method)
        } catch {
            return ProbeObservation(failure: .other(error.localizedDescription), method: method)
        }
    }

    // MARK: TCP

    private func tcp(_ probe: ProbeConfig, method: String) async throws -> ProbeObservation {
        guard let port = NWEndpoint.Port(rawValue: UInt16(probe.target.port ?? 0)) else { throw ValidationError.invalidPort }
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            switch probe.ipFamily {
            case .ipv4: ip.version = .v4
            case .ipv6: ip.version = .v6
            case .any: break
            }
        }
        let connection = NWConnection(host: NWEndpoint.Host(probe.target.host), port: port, using: params)
        let start = DispatchTime.now()
        let resumed = LockedValue(false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProbeObservation, Error>) in
                connection.stateUpdateHandler = { state in
                    func finish(_ obs: ProbeObservation) {
                        let first = resumed.withLock { done -> Bool in
                            if done { return false }
                            done = true
                            return true
                        }
                        guard first else { return }
                        connection.cancel()
                        cont.resume(returning: obs)
                    }
                    switch state {
                    case .ready:
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
                        finish(ProbeObservation(latencyMs: ms, method: method))
                    case .failed(let error):
                        finish(ProbeObservation(failure: Self.map(error), method: method))
                    case .waiting(let error):
                        finish(ProbeObservation(failure: Self.map(error), method: method))
                    case .cancelled:
                        finish(ProbeObservation(failure: .other("Cancelled"), method: method))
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

    private static func map(_ error: NWError) -> ProbeObservation.Failure {
        switch error {
        case .posix(let code) where code == .ECONNREFUSED: return .refused
        case .posix(let code) where code == .ETIMEDOUT: return .timeout
        case .posix(let code) where code == .EHOSTUNREACH || code == .ENETUNREACH: return .unreachable(code.rawValue.description)
        case .dns(let code): return .resolutionFailed("DNS error \(code)")
        default: return .other(error.localizedDescription)
        }
    }

    // MARK: HTTP

    private func http(_ probe: ProbeConfig, method: String) async throws -> ProbeObservation {
        let url = try InputValidator.httpURL(probe.target.url ?? "")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: probe.timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        if probe.requiresHeader == true {
            guard let header = secrets.secret(for:Self.secretKey(for:probe)), !header.isEmpty else {
                return ProbeObservation(failure:.permissionDenied,method:method)
            }
            guard url.scheme == "https" else { return ProbeObservation(failure:.other("Authorization requires HTTPS"),method:method) }
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        let start = DispatchTime.now()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            var data = Data()
            defer { bytes.task.cancel() }
            for try await byte in bytes {
                data.append(byte)
                if data.count == 256 * 1024 { break }
            }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            let code = (response as? HTTPURLResponse)?.statusCode
            return ProbeObservation(latencyMs: ms, statusCode: code, body: data.prefix(256 * 1_024), method: method)
        } catch let e as URLError {
            switch e.code {
            case .timedOut: return ProbeObservation(failure: .timeout, method: method)
            case .cannotFindHost, .dnsLookupFailed: return ProbeObservation(failure: .resolutionFailed(e.localizedDescription), method: method)
            case .cannotConnectToHost: return ProbeObservation(failure: .refused, method: method)
            default: return ProbeObservation(failure: .other(e.localizedDescription), method: method)
            }
        }
    }

    // MARK: DNS

    private func dns(_ probe: ProbeConfig, method: String) async throws -> ProbeObservation {
        let host = probe.target.host
        let family = probe.ipFamily
        let start = DispatchTime.now()
        let result: Result<[String], ProbeObservation.Failure> = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: Resolver.resolve(host, family: family))
            }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        switch result {
        case .success(let addresses): return ProbeObservation(latencyMs: ms, answer: addresses.joined(separator: ","), method: method)
        case .failure(let f): return ProbeObservation(latencyMs: ms, failure: f, method: method)
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil // Report the 3xx as-is; never follow to an unconfigured host.
    }
}

enum Resolver {
    static func family(_ f: IPFamily) -> Int32 {
        switch f {
        case .any: AF_UNSPEC
        case .ipv4: AF_INET
        case .ipv6: AF_INET6
        }
    }

    static func resolve(_ host: String, family: IPFamily) -> Result<[String], ProbeObservation.Failure> {
        var hints = addrinfo()
        hints.ai_family = Self.family(family)
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, nil, &hints, &res)
        guard rc == 0, let first = res else {
            return .failure(.resolutionFailed(String(cString: gai_strerror(rc))))
        }
        defer { freeaddrinfo(first) }
        var addresses = Set<String>()
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let ai = p {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.insert(String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
            p = ai.pointee.ai_next
        }
        return addresses.isEmpty ? .failure(.resolutionFailed("No addresses")) : .success(addresses.sorted())
    }

    static func firstAddress(_ host: String, family: IPFamily) -> (storage: sockaddr_storage, length: socklen_t, family: Int32)? {
        var hints = addrinfo()
        hints.ai_family = Self.family(family)
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let ai = res else { return nil }
        defer { freeaddrinfo(ai) }
        var storage = sockaddr_storage()
        withUnsafeMutableBytes(of: &storage) { dst in
            dst.copyMemory(from: UnsafeRawBufferPointer(start: ai.pointee.ai_addr, count: Int(ai.pointee.ai_addrlen)))
        }
        return (storage, ai.pointee.ai_addrlen, ai.pointee.ai_family)
    }
}

/// Unprivileged ICMP echo using a datagram ICMP socket (no root, no raw sockets).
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

    /// Builds an echo request. Type 8 for IPv4, 128 for IPv6 (kernel fills the v6 checksum).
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

    /// Returns true if `reply` is an echo reply for our sequence (IPv4 replies may include the IP header).
    public static func isReply(_ reply: [UInt8], sequence: UInt16, v6: Bool) -> Bool {
        var offset = 0
        if !v6, let first = reply.first, first >> 4 == 4 { offset = Int(first & 0x0F) * 4 }
        guard reply.count >= offset + 8 else { return false }
        let type = reply[offset]
        guard type == (v6 ? 129 : 0) else { return false }
        let seq = UInt16(reply[offset + 6]) << 8 | UInt16(reply[offset + 7])
        return seq == sequence
    }

    static func ping(host: String, family: IPFamily, timeout: Double, method: String) async throws -> ProbeObservation {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: pingBlocking(host: host, family: family, timeout: timeout, method: method))
            }
        }
    }

    static func pingBlocking(host: String, family: IPFamily, timeout: Double, method: String) -> ProbeObservation {
        guard let target = Resolver.firstAddress(host, family: family) else {
            return ProbeObservation(failure: .resolutionFailed(host.isEmpty ? "empty host" : "lookup failed"), method: method)
        }
        let v6 = target.family == AF_INET6
        let fd = socket(target.family, SOCK_DGRAM, v6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
        guard fd >= 0 else {
            return ProbeObservation(failure: errno == EPERM || errno == EACCES ? .permissionDenied : .other("socket: \(errno)"), method: method)
        }
        defer { close(fd) }
        let sequence = UInt16.random(in: 1...UInt16.max)
        let packet = packet(identifier: UInt16(truncatingIfNeeded: getpid()), sequence: sequence, v6: v6)
        var storage = target.storage
        let start = DispatchTime.now()
        let sent = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, buf.baseAddress, buf.count, 0, $0, target.length) }
            }
        }
        guard sent == packet.count else { return ProbeObservation(failure: .unreachable("send failed (\(errno))"), method: method) }

        let deadline = start.uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var buffer = [UInt8](repeating: 0, count: 1_500)
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let remainingMs = Int32((deadline - DispatchTime.now().uptimeNanoseconds) / 1_000_000)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, max(1, remainingMs))
            if ready <= 0 { break }
            let n = recv(fd, &buffer, buffer.count, 0)
            if n > 0, isReply(Array(buffer.prefix(n)), sequence: sequence, v6: v6) {
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
                return ProbeObservation(latencyMs: ms, method: method)
            }
        }
        return ProbeObservation(failure: .timeout, method: method)
    }
}
