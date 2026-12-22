import Foundation
import Observation

/// Shared persistence for list-shaped documents.
@MainActor
struct ListDocument<Element: Codable & Sendable> {
    let name: String
    let files: JSONFileStore
    let writer: DocumentWriter

    var exists: Bool { FileManager.default.fileExists(atPath: files.url(name).path) }

    func load(seed: [Element]?) -> [Element] { read(seed: seed).list }

    /// `unreadable` is where the file was kept when it could not be read. The page says so: an
    /// empty list alone would look as if everything had been lost.
    func read(seed: [Element]?) -> (list: [Element], unreadable: URL?) {
        do {
            if let stored = try files.load([Element].self, name) { return (stored, nil) }
        } catch {
            NXLog.storage.error("Document unreadable; kept a copy and starting empty")
            return ([], keepCopy())
        }
        if let seed { save(seed); return (seed, nil) }
        return ([], nil)
    }

    /// Keeps the file: the next save would otherwise overwrite data that may be recoverable.
    /// Starting again without a save finds the copy already there and does not pile up more.
    private func keepCopy() -> URL? {
        let fm = FileManager.default
        let original = files.url(name)
        let prefix = "\((name as NSString).deletingPathExtension).unreadable-"
        let kept = (try? fm.contentsOfDirectory(at: files.directory, includingPropertiesForKeys: nil))?.first {
            $0.lastPathComponent.hasPrefix(prefix) && fm.contentsEqual(atPath: $0.path, andPath: original.path)
        }
        if let kept { return kept }
        let copy = files.url("\(prefix)\(Int(Date().timeIntervalSince1970)).json")
        do { try fm.copyItem(at: original, to: copy); return copy } catch { return original }
    }

    func save(_ list: [Element]) {
        guard let data = try? files.encode(list) else { return }
        let url = files.url(name), writer = self.writer
        writer.submit(data, to: url)
    }
}

// MARK: - SSH

public enum SSHConnectOutcome: Equatable, Sendable {
    case launched
    case simulated(command: String)
    case failed(String)
}

@MainActor
@Observable
public final class SSHStore {
    public private(set) var hosts: [SSHHost] = []
    @ObservationIgnored private let doc: ListDocument<SSHHost>
    @ObservationIgnored private let gate: LiveAccessGate
    @ObservationIgnored private weak var launcher: TerminalLauncher?
    @ObservationIgnored private let clock: NexusClock

    public init(files: JSONFileStore, writer: DocumentWriter, gate: LiveAccessGate, launcher: TerminalLauncher?, clock: NexusClock = SystemClock()) {
        doc = ListDocument(name: "ssh-hosts.json", files: files, writer: writer)
        self.gate = gate
        self.launcher = launcher
        self.clock = clock
    }

    public func load(seed: [SSHHost]?) { hosts = doc.load(seed: seed) }

    public var groups: [String] { Array(Set(hosts.map(\.group))).sorted() }
    public var favorites: [SSHHost] { hosts.filter(\.isFavorite).sorted { $0.name < $1.name } }
    public var recent: [SSHHost] {
        hosts.filter { $0.lastConnectedAt != nil }.sorted { ($0.lastConnectedAt ?? .distantPast) > ($1.lastConnectedAt ?? .distantPast) }.prefix(5).map { $0 }
    }

    public func upsert(_ host: SSHHost) throws {
        let valid = try host.validated()
        if let i = hosts.firstIndex(where: { $0.id == valid.id }) { hosts[i] = valid } else { hosts.append(valid) }
        doc.save(hosts)
    }

    public func delete(_ id: UUID) {
        hosts.removeAll { $0.id == id }
        doc.save(hosts)
    }

    public func toggleFavorite(_ id: UUID) {
        guard let i = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[i].isFavorite.toggle()
        doc.save(hosts)
    }

    /// User-initiated only. In Simulation mode nothing is launched; the command is returned instead.
    public func connect(_ id: UUID) -> SSHConnectOutcome {
        guard let host = hosts.first(where: { $0.id == id }) else { return .failed(L("Host not found")) }
        do {
            let request = try SSHCommandBuilder.launchRequest(for: host)
            let command = try SSHCommandBuilder.displayCommand(for: host)
            do {
                try gate.authorize(.terminalLaunch)
            } catch {
                return .simulated(command: command)
            }
            guard let launcher else { return .failed(L("Terminal is unavailable")) }
            try launcher.launch(request)
            if let i = hosts.firstIndex(where: { $0.id == id }) {
                hosts[i].lastConnectedAt = clock.now
                hosts[i].connectCount += 1
                doc.save(hosts)
            }
            return .launched
        } catch {
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    public func replaceAll(_ list: [SSHHost]) {
        hosts = list
        doc.save(hosts)
    }

    public func host(alias: String) -> SSHHost? { hosts.first { $0.configName == alias } }

    /// Adds hosts chosen from an ssh_config the user picked. Only allowed in Live mode, so real
    /// machines never mix with the fictional Simulation workspace. Existing aliases are skipped.
    public func importEntries(_ entries: [SSHConfigEntry], defaultUser: String) throws -> (added: [SSHHost], skipped: [String]) {
        try gate.authorize(.terminalLaunch)
        var added: [SSHHost] = []
        var skipped: [String] = []
        for e in entries {
            guard host(alias: e.alias) == nil else { skipped.append(e.alias); continue }
            let candidate = SSHHost(name: e.alias, host: e.hostName ?? e.alias, port: e.port ?? 22, username: e.user ?? defaultUser,
                                    identityFile: e.identityFile, group: "SSH config", alias: e.alias, connectViaAlias: true)
            guard let valid = try? candidate.validated() else { skipped.append(e.alias); continue }
            hosts.append(valid)
            added.append(valid)
        }
        if !added.isEmpty { doc.save(hosts) }
        return (added, skipped)
    }
}

// MARK: - AI usage

@MainActor
@Observable
public final class AIUsageStore {
    public private(set) var records: [AIUsageRecord] = []
    public private(set) var quotas: [AIQuota] = []
    @ObservationIgnored private let recordDoc: ListDocument<AIUsageRecord>
    @ObservationIgnored private let quotaDoc: ListDocument<AIQuota>
    @ObservationIgnored private let clock: NexusClock

    public init(files: JSONFileStore, writer: DocumentWriter, clock: NexusClock = SystemClock()) {
        recordDoc = ListDocument(name: "ai-usage.json", files: files, writer: writer)
        quotaDoc = ListDocument(name: "ai-quotas.json", files: files, writer: writer)
        self.clock = clock
    }

    public func load(seedRecords: [AIUsageRecord]?, seedQuotas: [AIQuota]?) {
        records = recordDoc.load(seed: seedRecords)
        quotas = quotaDoc.load(seed: seedQuotas)
    }

    public var tools: [String] { Array(Set(records.map(\.tool) + quotas.map(\.tool))).sorted() }

    public func upsert(_ r: AIUsageRecord) throws {
        let valid = try r.validated()
        if let i = records.firstIndex(where: { $0.id == valid.id }) { records[i] = valid } else { records.append(valid) }
        recordDoc.save(records)
    }

    public func deleteRecords(_ ids: Set<UUID>) {
        records.removeAll { ids.contains($0.id) }
        recordDoc.save(records)
    }

    public func upsert(_ q: AIQuota) throws {
        var valid = q
        valid.tool = try InputValidator.displayName(q.tool, field: "Tool", maxLength: 60)
        valid.label = try InputValidator.displayName(q.label, field: "Quota name", maxLength: 80)
        valid.unit = try InputValidator.displayName(q.unit.isEmpty ? "units" : q.unit, field: "Unit", maxLength: 20)
        if let l = q.limit, l < 0 { throw ValidationError.outOfRange("Limit") }
        if let u = q.used, u < 0 { throw ValidationError.outOfRange("Used") }
        if let i = quotas.firstIndex(where: { $0.id == valid.id }) { quotas[i] = valid } else { quotas.append(valid) }
        quotaDoc.save(quotas)
    }

    public func deleteQuota(_ id: UUID) {
        quotas.removeAll { $0.id == id }
        quotaDoc.save(quotas)
    }

    /// Imports CSV rows from a file the user picked. Returns (imported, skipped).
    @discardableResult
    public func importCSV(_ text: String) -> (Int, Int) {
        let parsed = AIUsageMath.parseCSV(text)
        records.append(contentsOf: parsed.records)
        recordDoc.save(records)
        return (parsed.records.count, parsed.skipped)
    }

    /// Removes records and quotas whose provenance is `.simulated`. Users cannot enter that
    /// provenance, so only generated demo data is affected.
    public func removeSimulated() {
        let r = records.count, q = quotas.count
        records.removeAll { $0.provenance == .simulated }
        quotas.removeAll { $0.provenance == .simulated }
        if records.count != r { recordDoc.save(records) }
        if quotas.count != q { quotaDoc.save(quotas) }
    }

    public func replaceAll(records r: [AIUsageRecord], quotas q: [AIQuota]) {
        records = r
        quotas = q
        recordDoc.save(records)
        quotaDoc.save(quotas)
    }

    public func todayTokens() -> Int {
        let start = Calendar.current.startOfDay(for: clock.now)
        return records.filter { $0.date >= start }.compactMap(\.totalTokens).reduce(0, +)
    }
}
