import Foundation
import Testing
@testable import NexusCore

/// Language is global UI state, so these tests run serially and always restore English.
@Suite("Bilingual localization", .serialized)
struct LocalizationTests {
    func withLanguage<T>(_ lang: AppLanguage, _ body: () throws -> T) rethrows -> T {
        let old = NXLocalization.shared.language
        NXLocalization.shared.language = lang
        defer { NXLocalization.shared.language = old }
        return try body()
    }

    @Test func formatterHandlesSequentialPositionalAndPercent() {
        #expect(NXText.format("%@ of %@", ["a", "b"]) == "a of b")
        #expect(NXText.format("%2$@ then %1$@", ["a", "b"]) == "b then a")
        #expect(NXText.format("100% sure, %@%", ["5"]) == "100% sure, 5%")
        #expect(NXText.format("%@ %@", ["only"]) == "only ", "missing args never crash")
        #expect(NXText.format("no placeholders", []) == "no placeholders")
    }

    @Test func switchesBothWays() {
        withLanguage(.english) { #expect(L("Servers") == "Servers") }
        withLanguage(.simplifiedChinese) {
            #expect(L("Servers") == "服务器")
            #expect(L("%@ is offline", "Server Alpha") == "Server Alpha 已离线")
            #expect(LP("%@ host", "%@ hosts", 3) == "3 台主机")
            #expect(L("GPU %@ on %@ is idle", 1, "Server Beta") == "Server Beta 的 GPU 1 处于空闲", "positional reordering")
            #expect(L("A key that has no translation") == "A key that has no translation", "falls back to English")
        }
        withLanguage(.english) { #expect(LP("%@ host", "%@ hosts", 1) == "1 host") }
    }

    @Test func storedTextRerendersInCurrentLanguage() throws {
        let text = LocalizedText("%@ consecutive collection failures. %@", [.raw("3"), .nested(LocalizedText("Connection timed out."))])
        let data = try JSONEncoder().encode(text)
        let decoded = try JSONDecoder().decode(LocalizedText.self, from: data)
        withLanguage(.english) { #expect(decoded.resolved == "3 consecutive collection failures. Connection timed out.") }
        withLanguage(.simplifiedChinese) { #expect(decoded.resolved == "连续 3 次采集失败。连接超时。") }
        #expect(decoded.english == "3 consecutive collection failures. Connection timed out.")
    }

    @Test func domainTitlesAndErrorsAreLocalized() {
        withLanguage(.simplifiedChinese) {
            #expect(ServerConnectionState.online.title == "在线")
            #expect(AppModule.network.title == "网络")
            #expect(DataProvenance.official.title == "官方")
            #expect(ValidationError.invalidPort.errorDescription == "端口必须在 1 到 65535 之间。")
            #expect(ValidationError.empty("Host").errorDescription == "主机 为必填项。")
            #expect(NXFormat.duration(90_000) == "1天 1小时")
            #expect(ResetSchedule.monthly(day: 3).title == "每月 3 日")
        }
        withLanguage(.english) { #expect(NXFormat.duration(90_000) == "1d 1h") }
    }

    @Test func tableIsComplete() {
        #expect(ZhHans.table.count > 900)
        for (k, v) in ZhHans.table {
            #expect(!v.isEmpty, "empty translation for \(k)")
            let count = { (s: String) in s.components(separatedBy: "%@").count - 1 + Set(s.matches(of: /%(\d+)\$@/).map { String($0.1) }).count }
            #expect(count(k) == count(v), "placeholder mismatch for \(k)")
        }
    }

    @Test func languageSettingPersists() throws {
        var s = AppSettings()
        s.language = .simplifiedChinese
        let decoded = try JSONFileStore.decoder().decode(AppSettings.self, from: JSONFileStore.encoder().encode(s))
        #expect(decoded.language == .simplifiedChinese)
        #expect(AppLanguage.simplifiedChinese.other == .english)
    }
}

@Suite("Concurrency: timeouts, cancellation, scheduling")
struct ConcurrencyTests {
    @Test func timeoutFiresAndFastPathReturns() async throws {
        let start = Date()
        await #expect(throws: TimeoutError.self) {
            try await withTimeout(seconds: 0.2) { try await Task.sleep(for: .seconds(5)); return 1 }
        }
        #expect(Date().timeIntervalSince(start) < 2, "the slow operation is cancelled, not awaited")
        #expect(try await withTimeout(seconds: 2) { 42 } == 42)
    }

    @Test func processRunnerTerminatesOnTimeout() async {
        let start = Date()
        await #expect(throws: TimeoutError.self) {
            _ = try await SystemCommandRunner().run(executable: "/bin/sleep", arguments: ["10"], timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test @MainActor func repeatingTaskIsSingleFlightAndStops() async {
        let task = RepeatingTask()
        var runs = 0
        var concurrent = 0, maxConcurrent = 0
        task.start(interval: { 0.01 }) {
            concurrent += 1; maxConcurrent = max(maxConcurrent, concurrent)
            runs += 1
            _ = await Task.pause(seconds: 0.02)
            concurrent -= 1
        }
        task.start(interval: { 0.01 }) { runs += 1 }  // restarting replaces the old loop
        _ = await Task.pause(seconds: 0.2)
        task.stop()
        let after = runs
        _ = await Task.pause(seconds: 0.1)
        #expect(runs == after, "no iterations after stop")
        #expect(maxConcurrent <= 1)
        #expect(!task.isRunning)
    }

    @Test func refreshPolicyAdaptsToVisibility() {
        let s = RefreshSettings()
        let fg = RefreshPolicy.localInterval(activity: .foreground, settings: s, lowPower: false, thermal: .nominal)
        let bg = RefreshPolicy.localInterval(activity: .background, settings: s, lowPower: false, thermal: .nominal)
        let hot = RefreshPolicy.localInterval(activity: .foreground, settings: s, lowPower: true, thermal: .serious)
        #expect(fg == 2 && bg == 10 && hot == 8)
        #expect(RefreshPolicy.remoteInterval(base: 30, activity: .background, settings: s, lowPower: false) == 90)
    }
}

@Suite("Local metrics")
@MainActor
struct LocalMetricsTests {
    @Test func cpuTickMath() throws {
        let a = [CPUTicks(user: 100, system: 50, idle: 850, nice: 0), CPUTicks(user: 0, system: 0, idle: 1_000, nice: 0)]
        let b = [CPUTicks(user: 200, system: 100, idle: 900, nice: 0), CPUTicks(user: 0, system: 0, idle: 1_100, nice: 0)]
        let s = try #require(CPUTicks.usage(previous: a, current: b))
        #expect(abs(s.perCore[0] - 0.75) < 0.0001 && s.perCore[1] == 0)
        #expect(abs(s.total - 150.0 / 300.0) < 0.0001)
        let wrapped = [CPUTicks(user: 5, system: 0, idle: 0, nice: 0), CPUTicks(user: 0, system: 0, idle: 1_200, nice: 0)]
        #expect(try #require(CPUTicks.usage(previous: b, current: wrapped)).perCore[0] == 0, "counter wrap is discarded, not misreported")
    }

    @Test func realSamplerUsesSupportedAPIs() async throws {
        let sampler = SystemMetricsSampler()
        let first = await sampler.sample(options: LocalSamplingOptions(network: false))
        #expect(first.cpu.unavailableReason == .awaitingSample, "first sample cannot produce a rate")
        #expect(first.network.unavailableReason == .disabledByUser)
        _ = await Task.pause(seconds: 0.3)
        let second = await sampler.sample(options: LocalSamplingOptions(network: false))
        let cpu = try #require(second.cpu.value)
        #expect((0...1).contains(cpu.total) && cpu.perCore.count == second.system.logicalCores)
        let mem = try #require(second.memory.value)
        #expect(mem.total > 0 && mem.used <= mem.total)
        #expect(try #require(second.disk.value).total > 0)
        #expect(second.system.socTemperature.unavailableReason == .noPublicAPI, "never estimated")
    }

    @Test func localAlertsNeedSustainedLoad() {
        let events = collectEvents()
        var settings = AppSettings()
        settings.localAlerts.cpu = 0.9
        let store = LocalMonitorStore(provider: SystemMetricsSampler(), history: HistoryStore(url: nil), settings: { settings }, post: events.sink)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func snap(_ t: TimeInterval, cpu: Double, battery: Double = 0.8) -> LocalSnapshot {
            LocalSnapshot(timestamp: t0 + t, cpu: .value(CPUSample(total: cpu, user: cpu, system: 0, perCore: [cpu])), memory: .unavailable(.awaitingSample),
                          disk: .unavailable(.awaitingSample), battery: .value(BatterySample(level: battery, state: .discharging)), network: .unavailable(.disabledByUser),
                          system: SystemSample(uptime: 1, thermal: .nominal, lowPowerMode: false, chipName: nil, logicalCores: 1, performanceCores: nil, efficiencyCores: nil))
        }
        store.ingest(snap(0, cpu: 0.95))
        store.ingest(snap(60, cpu: 0.97))
        #expect(events.drafts().isEmpty)
        store.ingest(snap(130, cpu: 0.96))
        #expect(events.drafts().map(\.dedupKey) == ["local.cpu"])
        store.ingest(snap(140, cpu: 0.2, battery: 0.1))
        #expect(events.drafts().contains { $0.dedupKey == "local.battery" })
        #expect(store.points(.cpu).count == 4)
    }
}

@Suite("Research tasks")
@MainActor
struct ResearchTests {
    @Test func transitionsAndSimulationProgress() throws {
        let clock = ManualClock()
        let events = collectEvents()
        let store = ResearchStore(files: JSONFileStore(directory: makeTempDirectory()), writer: DocumentWriter(), simulated: true, clock: clock, post: events.sink)
        try store.upsert(ResearchTask(name: "Run", project: "P", status: .planned, expectedDuration: 600))
        let id = store.tasks[0].id
        store.setStatus(id, .running)
        #expect(store.tasks[0].startedAt == clock.now)
        clock.advance(by: 700)
        store.advanceSimulation()
        #expect(store.tasks[0].status == .completed && store.tasks[0].endedAt != nil)
        #expect(events.drafts().contains { $0.category == .taskCompleted })
    }

    @Test func liveModeNeverChangesTasksAutomatically() throws {
        let clock = ManualClock()
        let store = ResearchStore(files: JSONFileStore(directory: makeTempDirectory()), writer: DocumentWriter(), simulated: false, clock: clock, post: { _ in })
        try store.upsert(ResearchTask(name: "Run", project: "P", status: .running, startedAt: clock.now, expectedDuration: 10))
        clock.advance(by: 1_000)
        store.advanceSimulation()
        #expect(store.tasks[0].status == .running)
    }

    @Test func logTailReadsOnlyTheChosenFile() async throws {
        let file = makeTempDirectory().appendingPathComponent("train.log")
        try String(repeating: "x", count: 100_000).appending("\nlast line").write(to: file, atomically: true, encoding: .utf8)
        let tail = try await ResearchStore.readLogTail(path: file.path, maxBytes: 1_024).get()
        #expect(tail.hasSuffix("last line") && tail.utf8.count <= 1_024)
        let bad = await ResearchStore.readLogTail(path: "relative.log")
        #expect((try? bad.get()) == nil)
    }
}

/// Part of the serialized localization suite: it also switches the global language.
extension LocalizationTests {
    @Test func durationsRerender() throws {
        let t = LocalizedText("Reachable again after %@.", [.duration(3_660)])
        let decoded = try JSONDecoder().decode(LocalizedText.self, from: JSONEncoder().encode(t))
        let old = NXLocalization.shared.language
        defer { NXLocalization.shared.language = old }
        NXLocalization.shared.language = .english
        #expect(decoded.resolved == "Reachable again after 1h 1m.")
        NXLocalization.shared.language = .simplifiedChinese
        #expect(decoded.resolved == "中断 1小时 1分钟 后恢复可达。")
    }
}
