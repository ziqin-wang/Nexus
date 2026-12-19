import Foundation
import os

/// Unified logging. Messages are static descriptions; user-supplied values
/// (hosts, names, paths, URLs) are never logged, so logs cannot leak configuration.
public enum NXLog {
    public static let app = Logger(subsystem: "local.nexus.NEXUS", category: "app")
    public static let collect = Logger(subsystem: "local.nexus.NEXUS", category: "collect")
    public static let storage = Logger(subsystem: "local.nexus.NEXUS", category: "storage")
    public static let security = Logger(subsystem: "local.nexus.NEXUS", category: "security")
}
