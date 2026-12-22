import Foundation
import Observation

/// Projects and their experiments. NEXUS records them; it never starts, stops or changes real jobs.
@MainActor
@Observable
public final class ResearchStore {
    public private(set) var projects: [ResearchProject] = []
    /// Where a saved file was kept when it could not be read.
    public private(set) var unreadableCopy: URL?
    public private(set) var tasks: [ResearchTask] = []
    @ObservationIgnored private let projectDoc: ListDocument<ResearchProject>
    @ObservationIgnored private let doc: ListDocument<ResearchTask>
    @ObservationIgnored private let clock: NexusClock
    @ObservationIgnored private let post: @MainActor (EventDraft) -> Void
    @ObservationIgnored public let simulated: Bool

    public init(files: JSONFileStore, writer: DocumentWriter, simulated: Bool, clock: NexusClock = SystemClock(), post: @escaping @MainActor (EventDraft) -> Void) {
        projectDoc = ListDocument(name: "research-projects.json", files: files, writer: writer)
        doc = ListDocument(name: "research.json", files: files, writer: writer)
        self.simulated = simulated
        self.clock = clock
        self.post = post
    }

    public func load(seed: [ResearchTask]?, projects seedProjects: [ResearchProject]? = nil) {
        // The demo projects belong to the demo experiments: never add them to an existing list.
        let fresh = !doc.exists
        let experiments = doc.read(seed: seed), plans = projectDoc.read(seed: fresh ? seedProjects : nil)
        (tasks, projects) = (experiments.list, plans.list)
        unreadableCopy = experiments.unreadable ?? plans.unreadable
        adoptOrphans()
    }

    /// Experiments recorded before projects existed (or imported without them) keep their project
    /// name; each such name becomes a project, dated by its first experiment.
    private func adoptOrphans() {
        let known = Set(projects.map(\.name))
        let orphans = Dictionary(grouping: tasks.filter { !known.contains($0.project) }, by: \.project)
        guard !orphans.isEmpty else { return }
        for (name, list) in orphans.sorted(by: { $0.key < $1.key }) {
            projects.append(ResearchProject(name: name, createdAt: list.map(\.createdAt).min() ?? clock.now))
        }
        projectDoc.save(projects)
    }

    // MARK: Reading

    public var running: [ResearchTask] { tasks.filter { $0.status == .running } }
    public func project(_ id: UUID?) -> ResearchProject? { projects.first { $0.id == id } }
    public func project(named name: String) -> ResearchProject? { projects.first { $0.name == name } }
    public func task(_ id: UUID?) -> ResearchTask? { tasks.first { $0.id == id } }
    public func tasks(in project: ResearchProject) -> [ResearchTask] {
        tasks.filter { $0.project == project.name }.sorted { ($0.startedAt ?? $0.createdAt) > ($1.startedAt ?? $1.createdAt) }
    }

    public func agenda() -> ResearchAgenda { ResearchAgenda(projects: projects, tasks: tasks, now: clock.now) }

    public func comparison(_ project: ResearchProject) -> ResearchComparison {
        ResearchComparison(tasks(in: project), goal: project.goal, baselineID: project.baselineID)
    }

    /// Progress of the last `days` days, for a weekly report. All projects when none is given.
    public func report(_ project: ResearchProject? = nil, days: Int = 7) -> String {
        let now = clock.now
        let start = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
        return ResearchReport.markdown(projects: project.map { [$0] } ?? projects, tasks: tasks, from: start, to: now)
    }

    // MARK: Projects

    /// Adds or replaces a project. Names are unique; renaming moves its experiments along.
    @discardableResult
    public func upsert(_ project: ResearchProject) throws -> ResearchProject {
        let valid = try project.validated()
        guard !projects.contains(where: { $0.id != valid.id && $0.name.caseInsensitiveCompare(valid.name) == .orderedSame }) else { throw ResearchError.duplicateName }
        if let i = projects.firstIndex(where: { $0.id == valid.id }) {
            let old = projects[i].name
            projects[i] = valid
            if old != valid.name {
                for j in tasks.indices where tasks[j].project == old { tasks[j].project = valid.name }
                doc.save(tasks)
            }
        } else {
            projects.append(valid)
        }
        projectDoc.save(projects)
        return valid
    }

    /// Changes one project in place; an invalid result is ignored and reported as false.
    @discardableResult
    public func edit(_ id: UUID, _ change: (inout ResearchProject) -> Void) -> Bool {
        guard var p = project(id) else { return false }
        change(&p)
        return (try? upsert(p)) != nil
    }

    /// The project with this name, created when there is none.
    @discardableResult
    public func ensureProject(_ name: String) throws -> ResearchProject {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = projects.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) { return found }
        return try upsert(ResearchProject(name: wanted.isEmpty ? L("General") : wanted, createdAt: clock.now))
    }

    /// Removes a project with its experiments and returns them so the deletion can be undone.
    @discardableResult
    public func deleteProject(_ id: UUID) -> (project: ResearchProject, tasks: [ResearchTask])? {
        guard let p = project(id) else { return nil }
        let removed = tasks.filter { $0.project == p.name }
        tasks.removeAll { $0.project == p.name }
        projects.removeAll { $0.id == id }
        doc.save(tasks)
        projectDoc.save(projects)
        return (p, removed)
    }

    public func restore(_ project: ResearchProject, tasks removed: [ResearchTask]) {
        if !projects.contains(where: { $0.id == project.id }) { projects.append(project) }
        tasks.append(contentsOf: removed.filter { t in !tasks.contains { $0.id == t.id } })
        projectDoc.save(projects)
        doc.save(tasks)
    }

    // MARK: To-dos and notes

    @discardableResult
    public func addTodo(_ title: String, to id: UUID, due: Date? = nil, milestone: Bool = false) -> Bool {
        edit(id) { $0.todos.append(ResearchTodo(title: title, due: due, isMilestone: milestone, createdAt: clock.now)) }
    }

    public func toggleTodo(_ todo: UUID, in id: UUID) {
        edit(id) { p in
            guard let i = p.todos.firstIndex(where: { $0.id == todo }) else { return }
            p.todos[i].doneAt = p.todos[i].doneAt == nil ? clock.now : nil
        }
    }

    @discardableResult
    public func addNote(_ text: String, to id: UUID, key: Bool = false) -> Bool {
        edit(id) { $0.notes.append(ResearchNote(date: clock.now, text: text, isKey: key)) }
    }

    // MARK: Experiments

    public func upsert(_ task: ResearchTask) throws {
        var valid = try task.validated()
        valid.project = try ensureProject(valid.project).name
        if let i = tasks.firstIndex(where: { $0.id == valid.id }) {
            let old = tasks[i]
            guard old != valid else { return }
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

    /// A planned copy with the same setup and none of the results: the next run of a sweep.
    @discardableResult
    public func duplicate(_ id: UUID) -> ResearchTask? {
        guard let t = task(id) else { return nil }
        let copy = ResearchTask(name: Self.nextName(t.name, taken: Set(tasks.map(\.name))), project: t.project, serverID: t.serverID, gpuIndices: t.gpuIndices,
                                createdAt: clock.now, expectedDuration: t.expectedDuration, tags: t.tags, purpose: t.purpose, params: t.params)
        tasks.append(copy)
        doc.save(tasks)
        return copy
    }

    /// "Run" → "Run 2" → "Run 3".
    static func nextName(_ name: String, taken: Set<String>) -> String {
        var base = name, n = 2
        if let m = TextScan.first(#"^(.*\S)\s+(\d{1,3})$"#, in: name), let b = m.groups[1], let k = m.int(2) { base = b; n = k + 1 }
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Fills timestamps and posts completion/failure events for a status change.
    private func applyTransition(from old: ResearchStatus, to task: ResearchTask) -> ResearchTask {
        var t = task
        let now = clock.now
        if t.status == .paused {
            t.pausedAt = now
        } else if let since = t.pausedAt {
            t.pausedSeconds = (t.pausedSeconds ?? 0) + max(0, now.timeIntervalSince(since))
            t.pausedAt = nil
        }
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

    @discardableResult
    public func delete(_ id: UUID) -> ResearchTask? {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = tasks.remove(at: i)
        doc.save(tasks)
        return removed
    }

    public func replaceAll(_ list: [ResearchTask], projects new: [ResearchProject] = []) {
        tasks = list
        projects = new
        doc.save(tasks)
        projectDoc.save(projects)
        adoptOrphans()
    }

    // MARK: Time

    /// Days before a milestone at which it is announced.
    public static let milestoneLeads = [0, 1, 3, 7]

    /// Announces milestones of active projects. Deduplicated per milestone, date and lead time.
    public func checkReminders() {
        let now = clock.now
        for p in projects where p.isActive {
            for m in p.openTodos where m.isMilestone {
                guard let due = m.due, let days = m.daysLeft(now: now), days >= 0, let lead = Self.milestoneLeads.first(where: { days <= $0 }) else { continue }
                let title: LocalizedText = switch days {
                case 0: LocalizedText("%@ is due today", raw: m.title)
                case 1: LocalizedText("%@ is due tomorrow", raw: m.title)
                default: LocalizedText("%@ is due in %@ days", raw: m.title, "\(days)")
                }
                post(EventDraft(category: .researchDue, severity: days <= 1 ? .warning : .info, title: title, message: LocalizedText("%@", raw: p.name),
                                sourceID: p.id.uuidString, dedupKey: "research.due.\(m.id).\(Int(due.timeIntervalSince1970)).\(lead)", cooldownMinutes: 60 * 24 * 90))
            }
        }
    }

    /// Simulation only: running tasks complete when their expected duration elapses.
    /// Live mode never changes task state automatically.
    public func advanceSimulation() {
        guard simulated else { return }
        let now = clock.now
        for t in tasks where t.isPastEstimate(now: now) {
            var done = t
            done.resultSummary = done.resultSummary.isEmpty ? L("Simulated run finished.") : done.resultSummary
            if let i = tasks.firstIndex(where: { $0.id == t.id }) { tasks[i] = done }
            setStatus(t.id, .completed)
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
                let data = try handle.read(upToCount: maxBytes) ?? Data()
                return .success(String(decoding: data, as: UTF8.self))
            } catch {
                return .failure(error)
            }
        }.value
    }
}

public enum ResearchError: Error, LocalizedError, Equatable {
    case duplicateName
    public var errorDescription: String? { L("A project with this name already exists.") }
}
