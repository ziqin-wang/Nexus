import Darwin
import Foundation

/// Evidence about NEXUS's own network use, kept apart from what the observation code claims.
///
/// macOS has no public interface for one process's network byte counts (Activity Monitor's
/// Network tab uses a private one). What a process can see is its own open sockets, so NEXUS
/// samples those at every refresh: internet sockets (IPv4/IPv6) and, among them, connected ones
/// (TCP connections, or UDP with a remote port). A connection opened and closed between two
/// samples can be missed, so a clean result is strong evidence, not proof. Only this process's
/// own descriptors are read; no addresses are kept.
public struct ProcessNetworkCheck: Sendable, Equatable {
    public var samples = 0
    public var failedSamples = 0
    /// Samples in which this process held at least one internet socket.
    public var samplesWithSockets = 0
    /// Samples in which this process held at least one connected internet socket.
    public var samplesWithConnections = 0
    public var maxSockets = 0
    public var maxConnections = 0

    public init() {}

    mutating func record(_ sample: ProcessSocketSample?) {
        samples += 1
        guard let sample else { failedSamples += 1; return }
        if sample.internet > 0 { samplesWithSockets += 1 }
        if sample.connected > 0 { samplesWithConnections += 1 }
        maxSockets = max(maxSockets, sample.internet)
        maxConnections = max(maxConnections, sample.connected)
    }
}

public struct ProcessSocketSample: Sendable, Equatable {
    public var internet = 0
    public var connected = 0

    public init(internet: Int = 0, connected: Int = 0) {
        self.internet = internet
        self.connected = connected
    }

    /// Counts this process's own internet sockets. Nil if the system refused.
    public static func current() -> ProcessSocketSample? {
        let pid = getpid()
        let stride = MemoryLayout<proc_fdinfo>.stride
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return nil }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return nil }
        var sample = ProcessSocketSample()
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
            guard info.psi.soi_family == AF_INET || info.psi.soi_family == AF_INET6 else { continue }
            sample.internet += 1
            switch info.psi.soi_kind {
            case Int32(SOCKINFO_TCP): if info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_fport != 0 { sample.connected += 1 }
            case Int32(SOCKINFO_IN): if info.psi.soi_proto.pri_in.insi_fport != 0 { sample.connected += 1 }
            default: break
            }
        }
        return sample
    }
}
