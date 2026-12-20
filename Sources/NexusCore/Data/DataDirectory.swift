import os
import Foundation

/// The single place NEXUS stores runtime data. Directories are created 0700 and files 0600.
///
/// Layout:
/// ```
/// <root>/settings.json            global preferences
/// <root>/local-history.sqlite     this Mac's own metrics (real in every mode)
/// <root>/Simulation/…             fictional demo workspace
/// <root>/Live/…                   the user's real configuration, created on first Live use
/// ```
public struct DataDirectory: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `~/Library/Application Support/NEXUS`, the default for the shipped app.
    public static func standard() throws -> DataDirectory {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return DataDirectory(root: base.appendingPathComponent("NEXUS", isDirectory: true))
    }

    public var settingsURL: URL { root.appendingPathComponent("settings.json") }
    public var localHistoryURL: URL { root.appendingPathComponent("local-history.sqlite") }

    public func workspace(_ mode: AppMode) -> URL {
        root.appendingPathComponent(mode == .simulation ? "Simulation" : "Live", isDirectory: true)
    }

    public func knownHostsURL(_ mode: AppMode) -> URL {
        workspace(mode).appendingPathComponent("known_hosts")
    }

    public func prepare(_ modes: [AppMode] = []) throws {
        try Self.ensureDirectory(root)
        for m in modes { try Self.ensureDirectory(workspace(m)) }
    }

    public static func ensureDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    public static func restrictFile(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Atomic, permission-restricted JSON documents.
public struct JSONFileStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func load<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        let u = url(name)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        let data = try Data(contentsOf: u)
        return try Self.decoder().decode(T.self, from: data)
    }

    public func encode<T: Encodable>(_ value: T) throws -> Data {
        try Self.encoder().encode(value)
    }

    public func write(_ data: Data, _ name: String) throws {
        try DataDirectory.ensureDirectory(directory)
        let u = url(name)
        try data.write(to: u, options: [.atomic])
        DataDirectory.restrictFile(u)
    }

    public func remove(_ name: String) {
        try? FileManager.default.removeItem(at: url(name))
    }
}

/// Coalesces document writes off the main thread. A burst of edits produces one write.
public actor DocumentWriter {
    private nonisolated let pending = OSAllocatedUnfairLock(initialState: [URL: Data]())
    private var flushTask: Task<Void, Never>?
    private let delay: Double

    public init(delay: Double = 0.4) {
        self.delay = delay
    }

    public func enqueue(_ data: Data, to url: URL) {
        submit(data, to: url)
    }

    public nonisolated func submit(_ data: Data, to url: URL) {
        pending.withLock { $0[url] = data }
        Task { await schedule() }
    }

    private func schedule() {
        guard flushTask == nil else { return }
        flushTask = Task { [delay] in
            _ = await Task.pause(seconds: delay)
            self.flush()
        }
    }

    public func flush() {
        flushTask?.cancel()
        flushTask = nil
        let batch = pending.withLock { batch in defer { batch.removeAll() }; return batch }
        for (url, data) in batch {
            do {
                try DataDirectory.ensureDirectory(url.deletingLastPathComponent())
                try data.write(to: url, options: [.atomic])
                DataDirectory.restrictFile(url)
            } catch {
                NXLog.storage.error("Document write failed")
            }
        }
    }
}
