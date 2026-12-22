import Foundation

/// Side-by-side comparison of a project's experiments: which metric matters, which parameters
/// actually differ, how far each run is from the baseline, and which one is best.
public struct ResearchComparison: Sendable, Equatable {
    /// The metric that decides, set by the user or worked out from the data.
    public private(set) var goal: ResearchGoal?
    /// Metric names, the deciding one first, then by how many experiments report them.
    public private(set) var metrics: [String] = []
    /// Parameters with more than one value. Settings shared by every run say nothing here.
    public private(set) var params: [String] = []
    public private(set) var baseline: ResearchTask?
    public private(set) var best: UUID?
    /// Metrics written as "91.3%" in one run and "0.913" in another.
    private var mixed: Set<String> = []

    public init(_ tasks: [ResearchTask], goal chosen: ResearchGoal? = nil, baselineID: UUID? = nil) {
        metrics = Self.names(tasks.map(\.metrics))
        mixed = Set(metrics.filter { name in
            let values = tasks.compactMap { $0.metric(name) }.filter { $0.number != nil }
            return values.contains(where: \.isPercent) && values.contains { !$0.isPercent && abs($0.number ?? 2) <= 1 }
        }.map { $0.lowercased() })
        // Counters such as "step" are reported but never what an experiment is judged by.
        let candidates = metrics.filter { name in
            !Self.counters.contains(name.lowercased()) && tasks.contains { $0.metric(name)?.number != nil }
        }
        goal = chosen ?? candidates.first.map { ResearchGoal(metric: $0, higherIsBetter: Self.higherIsBetter($0)) }
        if let name = goal?.metric, let i = metrics.firstIndex(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            metrics.insert(metrics.remove(at: i), at: 0)
        }
        params = Self.names(tasks.map { $0.params ?? [] }).filter { name in
            tasks.count < 2 || Set(tasks.map { $0.param(name)?.value ?? "" }).count > 1
        }
        baseline = tasks.first { $0.id == baselineID }
        if let goal {
            let scored = tasks.compactMap { t in number(t, goal.metric).map { (t.id, $0) } }
            if scored.count > 1 {
                best = scored.max { goal.higherIsBetter ? $0.1 < $1.1 : $0.1 > $1.1 }?.0
            }
        }
    }

    /// The value of a metric, on the same scale for every experiment compared here.
    public func number(_ task: ResearchTask, _ name: String) -> Double? {
        guard let m = task.metric(name), let v = m.number else { return nil }
        return mixed.contains(name.lowercased()) && !m.isPercent && abs(v) <= 1 ? v * 100 : v
    }

    public struct Delta: Sendable, Equatable {
        public var value: Double
        /// Relative to the baseline; nil when the baseline is zero.
        public var relative: Double?
        /// nil when the metric has no known direction or nothing changed.
        public var better: Bool?
    }

    /// Distance from the baseline, nil for the baseline itself.
    public func delta(_ task: ResearchTask, metric name: String) -> Delta? {
        guard let baseline, baseline.id != task.id, let a = number(baseline, name), let b = number(task, name) else { return nil }
        let d = b - a
        let up = goal.map { $0.metric.caseInsensitiveCompare(name) == .orderedSame ? $0.higherIsBetter : Self.higherIsBetter(name) } ?? Self.higherIsBetter(name)
        return Delta(value: d, relative: a == 0 ? nil : d / abs(a), better: d == 0 || Self.counters.contains(name.lowercased()) ? nil : (d > 0) == up)
    }

    /// Lower is better for losses, errors, latencies and the like.
    public static func higherIsBetter(_ metric: String) -> Bool {
        let name = metric.lowercased()
        let lower = ["loss", "err", "ppl", "perplex", "latency", "time", "wer", "cer", "fid", "rmse", "mae", "mse", "nll", "bpc", "bpd", "cost", "memory", "flops", "损失", "误差", "错误", "延迟", "耗时"]
        return !lower.contains { name.contains($0) }
    }

    private static let counters: Set<String> = ["step", "steps", "epoch", "epochs", "iter", "iters", "iteration", "seed", "params", "步数", "轮数"]

    /// Distinct names over all lists, most frequent first, ties in order of appearance.
    private static func names(_ lists: [[ResearchMetric]]) -> [String] {
        var order: [String] = [], count: [String: Int] = [:]
        for name in lists.flatMap({ $0 }).map(\.name) {
            if count[name] == nil { order.append(name) }
            count[name, default: 0] += 1
        }
        return order.enumerated().sorted { (count[$0.element]!, $1.offset) > (count[$1.element]!, $0.offset) }.map(\.element)
    }
}

/// What deserves attention now, across all projects.
public struct ResearchAgenda: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Identifiable {
        public var project: ResearchProject
        public var todo: ResearchTodo
        /// Days until due, negative when late; nil without a date.
        public var daysLeft: Int?
        public var id: UUID { todo.id }
    }

    public struct Stall: Sendable, Equatable, Identifiable {
        public enum Reason: Sendable, Equatable { case quiet(days: Int), noNextStep }
        public var project: ResearchProject
        public var reason: Reason
        public var id: UUID { project.id }
    }

    /// Late and due today.
    public var today: [Item] = []
    /// Dated within the next two weeks.
    public var soon: [Item] = []
    /// The first undated step of each active project.
    public var next: [Item] = []
    /// The next milestone of each project, nearest first.
    public var milestones: [Item] = []
    public var running: [ResearchTask] = []
    public var queued: [ResearchTask] = []
    /// Ended within the last month without a conclusion.
    public var toAnalyze: [ResearchTask] = []
    public var stalled: [Stall] = []

    public var isEmpty: Bool {
        today.isEmpty && soon.isEmpty && next.isEmpty && milestones.isEmpty && running.isEmpty && queued.isEmpty && toAnalyze.isEmpty && stalled.isEmpty
    }

    public static let quietDays = 14

    public init(projects: [ResearchProject], tasks: [ResearchTask], now: Date, calendar: Calendar = .current) {
        let open = projects.filter(\.isActive)
        for p in open {
            for t in p.openTodos {
                let item = Item(project: p, todo: t, daysLeft: t.daysLeft(now: now, calendar: calendar))
                guard let days = item.daysLeft else { continue }
                if days <= 0 { today.append(item) } else if !t.isMilestone, days <= 14 { soon.append(item) }
            }
            if let step = p.openTodos.first(where: { $0.due == nil && !$0.isMilestone }) { next.append(Item(project: p, todo: step)) }
            if let m = p.openTodos.first(where: { $0.isMilestone && ($0.daysLeft(now: now, calendar: calendar) ?? -1) > 0 }) {
                milestones.append(Item(project: p, todo: m, daysLeft: m.daysLeft(now: now, calendar: calendar)))
            }
            let mine = tasks.filter { $0.project == p.name }
            if !mine.contains(where: { $0.status == .running || $0.status == .queued }) {
                // Whole days on the calendar, like every other day count.
                let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Self.lastActivity(p, tasks: mine)), to: calendar.startOfDay(for: now)).day ?? 0
                if days >= Self.quietDays { stalled.append(Stall(project: p, reason: .quiet(days: days))) }
                else if p.stage != .review, p.openTodos.isEmpty { stalled.append(Stall(project: p, reason: .noNextStep)) }
            }
        }
        let byDate: (Item, Item) -> Bool = { ($0.daysLeft ?? .max, $0.todo.createdAt) < ($1.daysLeft ?? .max, $1.todo.createdAt) }
        today.sort(by: byDate)
        soon.sort(by: byDate)
        milestones.sort(by: byDate)
        running = tasks.filter { $0.status == .running }.sorted { ($0.startedAt ?? $0.createdAt) > ($1.startedAt ?? $1.createdAt) }
        queued = tasks.filter { $0.status == .queued }.sorted { $0.createdAt < $1.createdAt }
        toAnalyze = tasks.filter { $0.needsAnalysis && now.timeIntervalSince($0.endedAt ?? $0.createdAt) < 30 * 86_400 }
            .sorted { ($0.endedAt ?? $0.createdAt) > ($1.endedAt ?? $1.createdAt) }
    }

    /// The last time anything was added, finished or written down in a project.
    public static func lastActivity(_ p: ResearchProject, tasks: [ResearchTask]) -> Date {
        ([p.createdAt] + p.todos.flatMap { [$0.createdAt, $0.doneAt].compactMap { $0 } } + p.notes.map(\.date) + tasks.map(\.lastActivity)).max() ?? p.createdAt
    }
}

/// One entry of a project's history: written notes, ended experiments and reached milestones.
public enum ResearchLogEntry: Sendable, Equatable, Identifiable {
    case note(ResearchNote)
    case experiment(ResearchTask)
    case milestone(ResearchTodo)

    public var id: UUID {
        switch self {
        case .note(let n): n.id
        case .experiment(let t): t.id
        case .milestone(let m): m.id
        }
    }

    public var date: Date {
        switch self {
        case .note(let n): n.date
        case .experiment(let t): t.endedAt ?? t.createdAt
        case .milestone(let m): m.doneAt ?? m.createdAt
        }
    }

    /// Newest first.
    public static func log(_ project: ResearchProject, tasks: [ResearchTask]) -> [ResearchLogEntry] {
        let entries = project.notes.map(ResearchLogEntry.note)
            + tasks.filter { $0.project == project.name && $0.status.isFinished && $0.endedAt != nil }.map(ResearchLogEntry.experiment)
            + project.todos.filter { $0.isMilestone && $0.doneAt != nil }.map(ResearchLogEntry.milestone)
        return entries.sorted { $0.date > $1.date }
    }
}

/// A progress report in Markdown, assembled from what was already recorded.
public enum ResearchReport {
    public static func markdown(projects: [ResearchProject], tasks: [ResearchTask], from start: Date, to end: Date, calendar: Calendar = .current) -> String {
        var out = ["# " + L("Progress %@ – %@", NXFormat.day(start), NXFormat.day(end))]
        func within(_ d: Date?) -> Bool { d.map { $0 >= start && $0 <= end } ?? false }
        for p in projects {
            let mine = tasks.filter { $0.project == p.name }
            let notes = p.notes.filter { within($0.date) }.sorted { ($0.isKey ? 0 : 1, $0.date) < ($1.isKey ? 0 : 1, $1.date) }
            let done = p.todos.filter { within($0.doneAt) }
            let ended = mine.filter { $0.status.isFinished && within($0.endedAt) }.sorted { ($0.endedAt ?? end) < ($1.endedAt ?? end) }
            let running = mine.filter { $0.status == .running }
            guard !(notes.isEmpty && done.isEmpty && ended.isEmpty && running.isEmpty) else { continue }
            out.append("\n## \(p.name)")
            if !p.question.isEmpty { out.append("> " + p.question.replacingOccurrences(of: "\n", with: "\n> ")) }
            section(L("Findings"), notes.map { ($0.isKey ? "**\(oneLine($0.text))**" : oneLine($0.text)) }, &out)
            let comparison = ResearchComparison(mine, goal: p.goal, baselineID: p.baselineID)
            section(L("Experiments"), ended.map { describe($0, comparison) } + running.map { "\($0.name) — " + L("running for %@", NXFormat.duration($0.runtime(now: end))) }, &out)
            section(L("Done"), done.map(\.title), &out)
            let next = p.openTodos.prefix(5).map { t in t.title + (t.due.map { " (\(NXFormat.day($0)))" } ?? "") }
            section(L("Next"), Array(next), &out)
        }
        if out.count == 1 { out.append("\n" + L("Nothing was recorded in this period.")) }
        return out.joined(separator: "\n") + "\n"
    }

    private static func describe(_ t: ResearchTask, _ c: ResearchComparison) -> String {
        var parts = [t.name]
        let values = c.metrics.prefix(3).compactMap { name -> String? in
            guard let m = t.metric(name) else { return nil }
            let delta = c.delta(t, metric: name).flatMap(\.relative).map { " (" + NXFormat.signedPercent($0) + ")" } ?? ""
            return "\(m.name) \(m.value)\(delta)"
        }
        if !values.isEmpty { parts.append(values.joined(separator: ", ")) }
        if t.status != .completed { parts.append(t.status.title) }
        if let v = t.verdict { parts.append(v.title) }
        if !t.resultSummary.isEmpty { parts.append(oneLine(t.resultSummary)) }
        return parts.joined(separator: " — ")
    }

    private static func section(_ title: String, _ lines: [String], _ out: inout [String]) {
        guard !lines.isEmpty else { return }
        out.append("\n**\(title)**\n")
        out.append(contentsOf: lines.map { "- \($0)" })
    }

    private static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// How much happened on each day: steps finished, experiments started or ended, entries in the log.
public enum ResearchActivity {
    public static func perDay(_ projects: [ResearchProject], _ tasks: [ResearchTask], calendar: Calendar = .current) -> [Date: Int] {
        let dates = projects.flatMap { $0.todos.compactMap(\.doneAt) + $0.notes.map(\.date) } + tasks.flatMap { [$0.startedAt, $0.endedAt].compactMap { $0 } }
        return Dictionary(dates.map { (calendar.startOfDay(for: $0), 1) }, uniquingKeysWith: +)
    }
}
