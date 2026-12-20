import Foundation
import Observation

/// Shared persistence for list-shaped documents.
@MainActor
struct ListDocument<Element: Codable & Sendable> {
    let name: String
    let files: JSONFileStore
    let writer: DocumentWriter

    func load(seed: [Element]?) -> [Element] {
        do {
            if let stored = try files.load([Element].self, name) { return stored }
        } catch {
            NXLog.storage.error("Document unreadable; starting empty")
            return []
        }
        if let seed { save(seed); return seed }
        return []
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

// MARK: - Subscriptions

@MainActor
@Observable
public final class SubscriptionStore {
    public private(set) var subscriptions: [Subscription] = []
    @ObservationIgnored private let doc: ListDocument<Subscription>
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void

    public init(files: JSONFileStore, writer: DocumentWriter, clock: NexusClock = SystemClock(), post: @escaping @MainActor (EventDraft) -> Void) {
        doc = ListDocument(name: "subscriptions.json", files: files, writer: writer)
        self.clock = clock
        self.post = post
    }

    public func load(seed: [Subscription]?) { subscriptions = doc.load(seed: seed) }

    public func upsert(_ s: Subscription) throws {
        var valid = try s.validated()
        if let i = subscriptions.firstIndex(where: { $0.id == valid.id }) {
            let old = subscriptions[i]
            if old.currency != valid.currency {
                valid.priceHistory = old.priceHistory.map { point in
                    var copy = point
                    copy.currency = point.currency ?? old.currency
                    return copy
                } + [PricePoint(date: clock.now, amount: valid.price)]
            } else if old.price != valid.price {
                valid.priceHistory = old.priceHistory + [PricePoint(date: clock.now, amount: valid.price)]
            }
            subscriptions[i] = valid
        } else {
            if valid.priceHistory.count <= 1 { valid.priceHistory = [PricePoint(date: valid.startDate, amount: valid.price)] }
            subscriptions.append(valid)
        }
        doc.save(subscriptions)
    }

    public func delete(_ id: UUID) {
        subscriptions.removeAll { $0.id == id }
        doc.save(subscriptions)
    }

    public func replaceAll(_ list: [Subscription]) {
        subscriptions = list
        doc.save(subscriptions)
    }

    /// Removes subscriptions whose signature is in `signatures` (used to drop old demo data).
    public func removeMatching(_ signatures: Set<String>, signature: (Subscription) -> String) {
        let before = subscriptions.count
        subscriptions.removeAll { signatures.contains(signature($0)) }
        if subscriptions.count != before { doc.save(subscriptions) }
    }

    public var categories: [String] { Array(Set(subscriptions.map(\.category))).sorted() }

    public func upcoming(days: Int) -> [SubscriptionMath.Upcoming] {
        SubscriptionMath.upcoming(subscriptions, within: days, now: clock.now)
    }

    public func totals() -> [CurrencyTotals] { SubscriptionMath.totalsByCurrency(subscriptions, now: clock.now) }

    /// Posts renewal reminders whose lead time has been reached. Deduplicated per renewal date.
    public func checkReminders() {
        let now = clock.now
        for u in SubscriptionMath.upcoming(subscriptions, within: 60, now: now) {
            let s = u.subscription
            guard let lead = s.reminderDays.sorted().first(where: { u.daysAway <= $0 }) else { continue }
            let title: LocalizedText
            switch (s.autoRenew, u.daysAway) {
            case (true, 0): title = LocalizedText("%@ renews today", raw: s.name)
            case (true, 1): title = LocalizedText("%@ renews tomorrow", raw: s.name)
            case (true, _): title = LocalizedText("%@ renews in %@ days", raw: s.name, "\(u.daysAway)")
            case (false, 0): title = LocalizedText("%@ expires today", raw: s.name)
            case (false, 1): title = LocalizedText("%@ expires tomorrow", raw: s.name)
            case (false, _): title = LocalizedText("%@ expires in %@ days", raw: s.name, "\(u.daysAway)")
            }
            var args: [LocalizedText.Arg] = [.raw(NXFormat.currency(s.price, code: s.currency)), .nested(LocalizedText(s.cycle.englishTitle))]
            args.append(.raw(s.paymentNote.isEmpty ? "" : " · \(s.paymentNote)"))
            post(EventDraft(category: .subscriptionDue, severity: u.daysAway <= 1 ? .warning : .info,
                            title: title,
                            message: LocalizedText("%@ · %@%@", args),
                            sourceID: s.id.uuidString,
                            dedupKey: "sub.\(s.id).\(Int(u.date.timeIntervalSince1970)).\(lead)", cooldownMinutes: 60 * 24 * 90))
        }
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

// MARK: - Research

@MainActor
@Observable
public final class ResearchStore {
    public private(set) var tasks: [ResearchTask] = []
    @ObservationIgnored private let doc: ListDocument<ResearchTask>
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void
    @ObservationIgnored public let simulated: Bool

    public init(files: JSONFileStore, writer: DocumentWriter, simulated: Bool, clock: NexusClock = SystemClock(), post: @escaping @MainActor (EventDraft) -> Void) {
        doc = ListDocument(name: "research.json", files: files, writer: writer)
        self.simulated = simulated
        self.clock = clock
        self.post = post
    }

    public func load(seed: [ResearchTask]?) { tasks = doc.load(seed: seed) }

    public var projects: [String] { Array(Set(tasks.map(\.project))).sorted() }
    public var running: [ResearchTask] { tasks.filter { $0.status == .running } }

    public func upsert(_ task: ResearchTask) throws {
        var valid = try task.validated()
        if let i = tasks.firstIndex(where: { $0.id == valid.id }) {
            let old = tasks[i]
            if old.status != valid.status { valid = applyTransition(from: old.status, to: valid) }
            tasks[i] = valid
        } else {
            tasks.append(valid)
        }
        doc.save(tasks)
    }

    public func setStatus(_ id: UUID, _ status: ResearchStatus) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].status != status else { return }
        var t = tasks[i]
        let old = t.status
        t.status = status
        tasks[i] = applyTransition(from: old, to: t)
        doc.save(tasks)
    }

    /// Fills timestamps and posts completion/failure events for a status change.
    private func applyTransition(from old: ResearchStatus, to task: ResearchTask) -> ResearchTask {
        var t = task
        let now = clock.now
        if t.status == .running, t.startedAt == nil { t.startedAt = now }
        if t.status.isFinished, t.endedAt == nil { t.endedAt = now }
        if !t.status.isFinished { t.endedAt = nil }
        switch t.status {
        case .completed:
            post(EventDraft(category: .taskCompleted, severity: .info, title: LocalizedText("%@ completed", raw: t.name),
                            message: LocalizedText("%@ · ran %@", [.raw(t.project), .duration(t.runtime(now: now) ?? 0)]), sourceID: t.id.uuidString, dedupKey: "task.done.\(t.id)", cooldownMinutes: 1))
        case .failed:
            post(EventDraft(category: .taskFailed, severity: .warning, title: LocalizedText("%@ failed", raw: t.name),
                            message: t.resultSummary.isEmpty ? LocalizedText("%@ · marked as failed", raw: t.project) : LocalizedText("%@", raw: t.resultSummary), sourceID: t.id.uuidString, dedupKey: "task.fail.\(t.id)", cooldownMinutes: 1))
        default: break
        }
        return t
    }

    public func delete(_ id: UUID) {
        tasks.removeAll { $0.id == id }
        doc.save(tasks)
    }

    public func replaceAll(_ list: [ResearchTask]) {
        tasks = list
        doc.save(tasks)
    }

    /// Simulation only: running tasks complete when their expected duration elapses.
    /// Live mode never changes task state automatically.
    public func advanceSimulation() {
        guard simulated else { return }
        let now = clock.now
        for t in tasks where t.status == .running {
            if let expected = t.expectedDuration, let rt = t.runtime(now: now), rt >= expected {
                var done = t
                done.resultSummary = done.resultSummary.isEmpty ? L("Simulated run finished.") : done.resultSummary
                if let i = tasks.firstIndex(where: { $0.id == t.id }) { tasks[i] = done }
                setStatus(t.id, .completed)
            }
        }
    }

    /// Reads the tail of a local log file the user explicitly attached. Never called automatically.
    public nonisolated static func readLogTail(path: String, maxBytes: Int = 64 * 1_024) async -> Result<String, Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                let valid = try InputValidator.filePath(path)
                let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: valid))
                defer { try? handle.close() }
                let size = try handle.seekToEnd()
                try handle.seek(toOffset: size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0)
                let data = try handle.read(upToCount:maxBytes) ?? Data()
                return .success(String(decoding: data, as: UTF8.self))
            } catch {
                return .failure(error)
            }
        }.value
    }
}
