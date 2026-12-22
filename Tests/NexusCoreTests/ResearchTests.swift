import Foundation
import Testing

@testable import NexusCore

private let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 2; return c }()
private func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: h))! }
/// A Monday.
private let now = d(2026, 12, 21, 10)

@Suite struct NaturalDateTests {
    @Test(arguments: [
        ("明天交初稿", d(2026, 12, 22), "交初稿"), ("交初稿 后天", d(2026, 12, 23), "交初稿"), ("周五组会", d(2026, 12, 25), "组会"),
        ("组会 下周三", d(2026, 12, 30), "组会"), ("周一对齐", d(2026, 12, 21), "对齐"), ("1月28日 投稿", d(2027, 1, 28), "投稿"),
        ("投稿 1/28", d(2027, 1, 28), "投稿"), ("投稿 2027-01-28", d(2027, 1, 28), "投稿"), ("3天后复查", d(2026, 12, 24), "复查"),
        ("两周后 复查", d(2027, 1, 4), "复查"), ("月底前 整理", d(2026, 12, 31), "整理"), ("Submit by Friday", d(2026, 12, 25), "Submit"), ("周五前 交表", d(2026, 12, 25), "交表"), ("下周三前整理消融表", d(2026, 12, 30), "整理消融表"), ("周五前往北京", d(2026, 12, 25), "前往北京"), ("明天前端评审", d(2026, 12, 22), "前端评审"), ("续费 26号", d(2026, 12, 26), "续费"), ("续费 5号", d(2027, 1, 5), "续费"),
        ("Submit draft tomorrow", d(2026, 12, 22), "Submit draft"), ("next Friday group meeting", d(2027, 1, 1), "group meeting"),
        ("Deadline Jan 28", d(2027, 1, 28), "Deadline"), ("review in 3 days", d(2026, 12, 24), "review"), ("12月21日 今天", d(2026, 12, 21), "今天"),
    ])
    func reads(_ text: String, _ date: Date, _ rest: String) {
        let found = NaturalDate.extract(text, now: now, calendar: cal)
        #expect(found?.date == date && found?.remainder == rest, "\(text) → \(String(describing: found))")
    }

    @Test(arguments: ["用 3/4 的数据重训", "Compare the May results of both runs", "2月30日 不存在", "window 512", "", "复现 GPT-4"])
    func leavesTitlesAlone(_ text: String) {
        #expect(NaturalDate.extract(text, now: now, calendar: cal) == nil)
    }
}

@Suite struct ResearchCaptureTests {
    @Test func todoWithDateAndProject() {
        let c = ResearchCapture("重跑 baseline 明天 #orion", projects: ["Project Orion", "Lyra"], now: now, calendar: cal)
        #expect(c.title == "重跑 baseline" && c.due == d(2026, 12, 22) && c.project == "Project Orion" && c.params.isEmpty)
    }

    @Test func experimentWithParameters() {
        let c = ResearchCapture("稀疏注意力 lr=3e-4 layers=12, window=512 #新课题", projects: [], now: now, calendar: cal)
        #expect(c.title == "稀疏注意力" && c.project == "新课题")
        #expect(c.params == [ResearchMetric(name: "lr", value: "3e-4"), ResearchMetric(name: "layers", value: "12"), ResearchMetric(name: "window", value: "512")])
    }

    @Test func aBareDateStaysATitle() {
        let c = ResearchCapture("明天", now: now, calendar: cal)
        #expect(c.title == "明天" && c.due == nil)
    }

    @Test func pairsAcceptWhateverIsPasted() {
        let want = [ResearchMetric(name: "acc", value: "0.91"), ResearchMetric(name: "loss", value: "0.3")]
        #expect(ResearchText.pairs("acc=0.91, loss: 0.3") == want)
        #expect(ResearchText.pairs("acc 0.91\nloss\t0.3") == want)
        #expect(ResearchText.pairs(#"{"loss": 0.3, "acc": 0.91}"#) == want)
        #expect(ResearchText.pairs("acc：0.5；acc：0.91；loss：0.3") == want)
        #expect(ResearchText.pairs("just some words") == [] && ResearchText.pairs("") == [] && ResearchText.pairs("{broken") == [])
        #expect(ResearchText.pairs(ResearchText.text(want)) == want)
    }

    @Test(arguments: [("0.913", 0.913), ("91.3%", 91.3), ("41k", 41_000), ("3e-4", 0.0003), ("1,024", 1024)])
    func metricNumbers(_ text: String, _ value: Double) {
        #expect(ResearchMetric(name: "x", value: text).number == value)
        #expect(ResearchMetric(name: "x", value: "dense").number == nil)
    }
}

@Suite struct ResearchInsightTests {
    func run(_ name: String, _ metrics: [String: String], _ params: [String: String] = [:], status: ResearchStatus = .completed) -> ResearchTask {
        ResearchTask(name: name, project: "P", status: status, metrics: metrics.sorted { $0.key < $1.key }.map { ResearchMetric(name: $0.key, value: $0.value) },
                     params: params.sorted { $0.key < $1.key }.map { ResearchMetric(name: $0.key, value: $0.value) })
    }

    @Test func comparisonFindsWhatDiffersAndWhatIsBest() {
        let base = run("base", ["loss": "2.0", "step": "10k"], ["lr": "1", "seed": "7"])
        let better = run("better", ["loss": "1.5", "step": "20k"], ["lr": "2", "seed": "7"])
        let c = ResearchComparison([base, better], baselineID: base.id)
        #expect(c.goal == ResearchGoal(metric: "loss", higherIsBetter: false))
        #expect(c.params == ["lr"], "settings shared by every run are left out")
        #expect(c.best == better.id && c.metrics.first == "loss")
        let delta = c.delta(better, metric: "loss")
        #expect(delta?.relative == -0.25 && delta?.better == true)
        #expect(c.delta(base, metric: "loss") == nil && c.delta(better, metric: "step")?.better == nil)
    }

    @Test func directionFollowsTheMetricUnlessChosen() {
        #expect(ResearchComparison.higherIsBetter("top1_acc") && !ResearchComparison.higherIsBetter("val_loss") && !ResearchComparison.higherIsBetter("延迟 ms"))
        let a = run("a", ["score": "1"]), b = run("b", ["score": "2"])
        #expect(ResearchComparison([a, b]).best == b.id)
        #expect(ResearchComparison([a, b], goal: ResearchGoal(metric: "score", higherIsBetter: false)).best == a.id)
        #expect(ResearchComparison([a]).best == nil && ResearchComparison([]).goal == nil)
        #expect(ResearchComparison([run("x", ["note": "n/a"])]).goal == nil)
    }

    @Test func percentAndFractionAreTheSameMetric() {
        let a = run("a", ["acc": "91.3%"]), b = run("b", ["acc": "0.925"]), c = ResearchComparison([a, b], baselineID: a.id)
        #expect(c.best == b.id && c.number(b, "acc") == 92.5)
        #expect(abs((c.delta(b, metric: "acc")?.relative ?? 0) - 1.2 / 91.3) < 1e-9 && c.delta(b, metric: "acc")?.better == true)
        // Without a percent sign anywhere, numbers stay what they are.
        #expect(ResearchComparison([run("x", ["loss": "0.5"]), run("y", ["loss": "2"])]).number(run("x", ["loss": "0.5"]), "loss") == 0.5)
    }

    @Test func quietDaysAreCalendarDays() {
        var p = ResearchProject(name: "P", createdAt: d(2026, 12, 1, 23))
        p.todos = [ResearchTodo(title: "next", createdAt: d(2026, 12, 1, 23))]
        let a = ResearchAgenda(projects: [p], tasks: [], now: d(2026, 12, 21, 1), calendar: cal)
        #expect(a.stalled.map(\.reason) == [.quiet(days: 20)])
    }

    @Test func agendaSortsByWhatIsUrgent() {
        var busy = ResearchProject(name: "Busy", createdAt: d(2026, 12, 1))
        busy.todos = [
            ResearchTodo(title: "late", due: d(2026, 12, 19), createdAt: d(2026, 12, 18)), ResearchTodo(title: "today", due: d(2026, 12, 21), createdAt: d(2026, 12, 18)),
            ResearchTodo(title: "soon", due: d(2026, 12, 28), createdAt: d(2026, 12, 18)), ResearchTodo(title: "someday", createdAt: d(2026, 12, 18)),
            ResearchTodo(title: "deadline", due: d(2027, 1, 28), isMilestone: true, createdAt: d(2026, 12, 18)),
            ResearchTodo(title: "done", due: d(2026, 12, 20), createdAt: d(2026, 12, 18), doneAt: d(2026, 12, 20)),
        ]
        let quiet = ResearchProject(name: "Quiet", createdAt: d(2026, 11, 1))
        var held = ResearchProject(name: "Held", createdAt: d(2026, 1, 1)); held.onHold = true
        let stepless = ResearchProject(name: "Stepless", createdAt: d(2026, 12, 20))
        let ended = ResearchTask(name: "r", project: "Busy", status: .completed, createdAt: d(2026, 12, 18), startedAt: d(2026, 12, 18), endedAt: d(2026, 12, 19))
        var old = ended; old.id = UUID(); old.startedAt = d(2026, 10, 1); old.endedAt = d(2026, 10, 2)
        let a = ResearchAgenda(projects: [busy, quiet, held, stepless], tasks: [ended, old], now: now, calendar: cal)
        #expect(a.today.map(\.todo.title) == ["late", "today"] && a.today.first?.daysLeft == -2)
        #expect(a.soon.map(\.todo.title) == ["soon"] && a.next.map(\.todo.title) == ["someday"] && a.milestones.map(\.daysLeft) == [38])
        #expect(a.toAnalyze.map(\.id) == [ended.id], "results older than a month are not nagged about")
        #expect(a.stalled.map(\.reason) == [.quiet(days: 50), .noNextStep])
        #expect(ResearchAgenda(projects: [], tasks: [], now: now, calendar: cal).isEmpty)
    }
}

@MainActor @Suite struct ResearchStoreTests {
    final class Box { var events: [EventDraft] = [] }

    func store(_ dir: URL = makeTempDirectory(), box: Box = Box(), clock: NexusClock = ManualClock(now)) -> (ResearchStore, DocumentWriter) {
        let writer = DocumentWriter()
        let s = ResearchStore(files: JSONFileStore(directory: dir), writer: writer, simulated: false, clock: clock) { box.events.append($0) }
        return (s, writer)
    }

    @Test func oldFilesGainProjects() async throws {
        let dir = makeTempDirectory()
        // Written by 1.4: no projects document, no purpose, parameters or verdict.
        let legacy = #"[{"id":"7B1C0000-0000-4000-8000-000000000001","name":"Run A","project":"Thesis","gpuIndices":[],"status":"completed","createdAt":"2026-10-01T00:00:00Z","notes":"","logSource":{"none":{}},"resultSummary":"ok","metrics":[],"tags":[]}]"#
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("research.json"))
        let (s, writer) = store(dir)
        s.load(seed: SeedData.research(now: now), projects: SeedData.researchProjects(now: now))
        #expect(s.projects.map(\.name) == ["Thesis"] && s.projects[0].createdAt == d(2026, 10, 1) && s.tasks.count == 1)
        await writer.flush()
        let (again, _) = store(dir)
        again.load(seed: nil)
        #expect(again.projects == s.projects && again.tasks == s.tasks)
    }

    @Test func renamingAProjectMovesItsExperiments() throws {
        let (s, _) = store()
        s.load(seed: nil)
        try s.upsert(ResearchTask(name: "Run", project: "Old"))
        let p = try #require(s.projects.first)
        #expect(s.edit(p.id) { $0.name = "New" })
        #expect(s.tasks[0].project == "New" && s.tasks(in: s.projects[0]).count == 1)
        try s.upsert(ResearchProject(name: "Other"))
        #expect(throws: ResearchError.duplicateName) { try s.upsert(ResearchProject(name: "new")) }
        #expect(!s.edit(p.id) { $0.name = "other" } && s.projects[0].name == "New")
        #expect(!s.edit(p.id) { $0.name = " " })
    }

    @Test func deletionCanBeUndone() throws {
        let (s, _) = store()
        s.load(seed: SeedData.research(now: now), projects: SeedData.researchProjects(now: now))
        let before = (s.projects.count, s.tasks.count)
        let removed = try #require(s.deleteProject(s.projects[0].id))
        #expect(s.projects.count == before.0 - 1 && s.tasks.count == before.1 - removed.tasks.count && !removed.tasks.isEmpty)
        s.restore(removed.project, tasks: removed.tasks)
        #expect(s.projects.count == before.0 && s.tasks.count == before.1)
        let task = try #require(s.delete(s.tasks[0].id))
        try s.upsert(task)
        #expect(s.tasks.count == before.1)
    }

    @Test func pausesDoNotCountAsRunning() throws {
        let clock = ManualClock(now), (s, _) = store(clock: clock)
        let t = ResearchTask(name: "Run", project: "P", createdAt: now, expectedDuration: 4 * 3_600)
        try s.upsert(t)
        #expect(s.tasks[0].runtime(now: now) == nil)
        s.setStatus(t.id, .running); clock.advance(by: 3_600)
        s.setStatus(t.id, .paused); clock.advance(by: 10 * 3_600)
        #expect(s.tasks[0].runtime(now: clock.now) == 3_600)
        s.setStatus(t.id, .running); clock.advance(by: 3_600)
        #expect(s.tasks[0].runtime(now: clock.now) == 7_200)
        s.setStatus(t.id, .paused); clock.advance(by: 3_600); s.setStatus(t.id, .completed)
        #expect(s.tasks[0].runtime(now: clock.now.addingTimeInterval(9_999)) == 7_200)
    }

    @Test func duplicatingKeepsTheSetupOnly() throws {
        let (s, _) = store()
        s.load(seed: nil)
        try s.upsert(ResearchTask(name: "Run", project: "P", status: .completed, startedAt: now, endedAt: now, resultSummary: "x", metrics: [.init(name: "a", value: "1")], params: [.init(name: "lr", value: "1")], verdict: .confirmed))
        let copy = try #require(s.duplicate(s.tasks[0].id))
        #expect(copy.name == "Run 2" && copy.status == .planned && copy.params?.count == 1 && copy.metrics.isEmpty && copy.verdict == nil && copy.startedAt == nil && copy.resultSummary.isEmpty)
        #expect(s.duplicate(copy.id)?.name == "Run 3")
        #expect(ResearchStore.nextName("ViT 2025", taken: ["ViT 2025"]) == "ViT 2025 2")
    }

    @Test func milestonesAreAnnouncedOncePerLeadTime() throws {
        let box = Box()
        let (s, _) = store(box: box)
        s.load(seed: nil)
        var p = ResearchProject(name: "P")
        let today = Calendar.current.startOfDay(for: now)
        func inDays(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: today)! }
        p.todos = [ResearchTodo(title: "Paper", due: inDays(5), isMilestone: true), ResearchTodo(title: "Far", due: inDays(30), isMilestone: true), ResearchTodo(title: "Plain", due: inDays(1))]
        try s.upsert(p)
        s.checkReminders()
        #expect(box.events.count == 1 && box.events[0].category == .researchDue && box.events[0].dedupKey.hasSuffix(".7"))
    }

    @Test func reportListsOnlyWhatHappened() {
        let (s, _) = store()
        s.load(seed: SeedData.research(now: now), projects: SeedData.researchProjects(now: now))
        let text = s.report()
        #expect(text.contains("## Project Orion") && text.contains("Sparse · window 512") && text.contains("- **") && !text.contains("Project Vega"))
        let (empty, _) = store()
        empty.load(seed: nil)
        #expect(empty.report().split(separator: "\n").count == 2)
    }

    @Test func unreadableFilesAreKept() async throws {
        let dir = makeTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("research.json"))
        let (s, writer) = store(dir)
        s.load(seed: nil)
        #expect(s.tasks.isEmpty)
        try s.upsert(ResearchTask(name: "New", project: "P"))
        await writer.flush()
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("unreadable") }
        #expect(kept.count == 1 && (try? String(contentsOf: dir.appendingPathComponent(kept[0]), encoding: .utf8)) == "not json")
    }

    @Test func linksAcceptPagesAndFiles() throws {
        #expect(try ResearchLink.make("www.example.com/a").title == "example.com")
        #expect(try ResearchLink.make("/tmp/results/plot.pdf").title == "plot.pdf")
        #expect(throws: (any Error).self) { try ResearchLink.make("javascript:alert(1)") }
        #expect(throws: (any Error).self) { try ResearchLink.make("/tmp/../etc") }
        #expect(throws: (any Error).self) { try ResearchLink.make("  ") }
    }
}
