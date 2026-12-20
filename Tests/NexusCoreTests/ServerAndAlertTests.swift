import Foundation
import Testing
@testable import NexusCore

@Suite("Server monitoring")
@MainActor
struct ServerStoreTests {
    func makeStore(provider: ServerMetricsProvider, clock: ManualClock) -> (ServerStore, () -> [EventDraft]) {
        let events = collectEvents()
        let store = ServerStore(provider: provider, history: HistoryStore(url: nil), files: JSONFileStore(directory: makeTempDirectory()),
                                writer: DocumentWriter(), clock: clock, settings: { AppSettings() }, post: events.sink)
        return (store, events.drafts)
    }

    @Test func offlineAfterThresholdThenRecovers() async throws {
        let clock = ManualClock()
        let provider = ScriptedServerProvider()
        let (store, events) = makeStore(provider: provider, clock: clock)
        try store.upsert(ServerConfig(name: "Server Alpha", host: "alpha.nexus.test", username: "r", monitoringEnabled: true))
        let id = store.servers[0].id
        provider.push(.ok(snapshot(at: clock.now)), .fail(.timeout), .fail(.timeout), .fail(.unreachable("x")), .ok(snapshot(at: clock.now)))

        await store.poll(id)
        #expect(store.runtime[id]?.state == .online)
        await store.poll(id)
        guard case .retrying(1, _) = store.runtime[id]!.state else { Issue.record("first failure → retrying"); return }
        await store.poll(id)
        #expect(store.runtime[id]!.state.isOffline)
        await store.poll(id)
        #expect(events().filter { $0.category == .serverOffline }.count == 1, "offline is announced once")
        clock.advance(by: 120)
        await store.poll(id)
        #expect(store.runtime[id]!.state.isOnline)
        #expect(events().contains { $0.category == .serverRecovered })
    }

    @Test func exponentialBackoffGrowsAndCaps() async throws {
        let clock = ManualClock()
        let provider = ScriptedServerProvider()
        let (store, _) = makeStore(provider: provider, clock: clock)
        try store.upsert(ServerConfig(name: "S", host: "s.test", username: "r", pollInterval: 30, monitoringEnabled: true))
        let id = store.servers[0].id
        let healthy = store.nextDelay(id)
        for _ in 0..<3 { await store.poll(id) }  // all fail (empty script)
        let backedOff = store.nextDelay(id)
        #expect(backedOff > healthy * 4)
        for _ in 0..<20 { await store.poll(id) }
        #expect(store.nextDelay(id) <= 600)
        let b = ExponentialBackoff(base: 10, maximum: 300)
        #expect(b.delay(afterFailures: 0) == 10 && b.delay(afterFailures: 1) == 20 && b.delay(afterFailures: 10) == 300)
    }

    @Test func gpuIdleAndVRAMAlerts() async throws {
        let clock = ManualClock()
        let provider = ScriptedServerProvider()
        let (store, events) = makeStore(provider: provider, clock: clock)
        try store.upsert(ServerConfig(name: "Server Beta", host: "beta.nexus.test", username: "r", monitoringEnabled: true,
                                      gpuMemoryAlertThreshold: 0.9, gpuIdleUtilizationThreshold: 5, gpuIdleMinutes: 2))
        let id = store.servers[0].id
        for _ in 0..<4 {
            provider.push(.ok(snapshot(at: clock.now, gpus: [gpu(0, util: 95, memUsed: 78_000), gpu(1, util: 0)])))
            await store.poll(id)
            clock.advance(by: 60)
        }
        let drafts = events()
        #expect(drafts.filter { $0.category == .gpuIdle }.count == 1, "idle announced once after the idle window")
        #expect(drafts.contains { $0.category == .gpuMemory })
        #expect(store.gpuSummary.idle == 1 && store.gpuSummary.busy == 1)
        #expect(store.points(ServerSeries.gpuUtil(id, 0)).count == 4)
    }

    @Test func disabledServerIsNeverPolled() async throws {
        let clock = ManualClock()
        let provider = ScriptedServerProvider()
        let (store, _) = makeStore(provider: provider, clock: clock)
        try store.upsert(ServerConfig(name: "S", host: "s.test", username: "r", monitoringEnabled: false))
        store.start()
        await store.poll(store.servers[0].id)
        #expect(provider.callCount == 0)
        #expect(store.runtime[store.servers[0].id]?.state == .notMonitored)
        store.stop()
    }

    @Test func simulatedGammaHasDeterministicOutage() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 540 * 1_000))
        let provider = MockServerProvider(clock: clock, latency: 0...0)
        let gamma = SeedData.servers(now: clock.now).first { $0.id == SimulatedFleet.gammaID }!
        let snap = try await provider.collect(gamma)
        #expect(snap.gpus.count == 8)
        clock.advance(by: 400)
        await #expect(throws: ServerCollectionError.self) { _ = try await provider.collect(gamma) }
    }

    @Test func validationRejectsUnsafeServer() {
        let store = makeStore(provider: ScriptedServerProvider(), clock: ManualClock()).0
        #expect(throws: ValidationError.self) { try store.upsert(ServerConfig(name: "x", host: "h;id", username: "r")) }
        #expect(throws: ValidationError.self) { try store.upsert(ServerConfig(name: "x", host: "h.test", username: "r", auth: .identityFile(path: "rel/key"))) }
        #expect(store.servers.isEmpty)
    }
}

@Suite("Alerting, deduplication and quiet hours")
@MainActor
struct AlertTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func event(_ c: EventCategory = .serverOffline, _ s: EventSeverity = .critical) -> NexusEvent {
        NexusEvent(date: now, category: c, severity: s, title: "t", message: "m", dedupKey: "k", simulated: true)
    }

    @Test func cooldownAndCategories() {
        var prefs = NotificationPreferences(systemNotifications: true, cooldownMinutes: 30)
        let policy = AlertPolicy(preferences: prefs)
        #expect(policy.evaluate(event(), lastEmitted: nil, now: now) == .record(deliverToSystem: true))
        #expect(policy.evaluate(event(), lastEmitted: now.addingTimeInterval(-600), now: now) == .suppressed(reason: "cooldown"))
        #expect(policy.evaluate(event(), lastEmitted: now.addingTimeInterval(-3_600), now: now) == .record(deliverToSystem: true))
        prefs.disabledCategories = [.serverOffline]
        #expect(AlertPolicy(preferences: prefs).evaluate(event(), lastEmitted: nil, now: now) == .suppressed(reason: "category disabled"))
    }

    @Test func severityAndSystemToggle() {
        let off = AlertPolicy(preferences: NotificationPreferences(systemNotifications: false))
        #expect(off.evaluate(event(), lastEmitted: nil, now: now) == .record(deliverToSystem: false), "recorded in-app, no banner")
        let on = AlertPolicy(preferences: NotificationPreferences(systemNotifications: true, minimumSystemSeverity: .critical))
        #expect(on.evaluate(event(.gpuIdle, .info), lastEmitted: nil, now: now) == .record(deliverToSystem: false))
    }

    @Test func quietHoursAcrossMidnight() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let q = QuietHours(enabled: true, start: 22 * 60, end: 7 * 60)
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: h, minute: m))! }
        #expect(q.contains(at(23), calendar: cal))
        #expect(q.contains(at(3), calendar: cal))
        #expect(!q.contains(at(7), calendar: cal))
        #expect(!q.contains(at(12), calendar: cal))
        #expect(!QuietHours(enabled: false).contains(at(23), calendar: cal))
    }

    @Test func eventStoreDedupReadAndPersistence() async {
        let history = HistoryStore(url: nil)
        let dispatcher = RecordingNotificationDispatcher()
        let clock = ManualClock(now)
        let prefs = NotificationPreferences(systemNotifications: true)
        let store = EventStore(history: history, dispatcher: dispatcher, simulated: true, clock: clock, preferences: { prefs })
        let draft = EventDraft(category: .serverOffline, severity: .critical, title: LocalizedText("%@ is offline", raw: "Server Alpha"),
                               message: LocalizedText("Connection timed out."), dedupKey: "srv.offline.1", cooldownMinutes: 5)
        #expect(store.post(draft) != nil)
        #expect(store.post(draft) == nil, "duplicate inside cooldown is suppressed")
        clock.advance(by: 301)
        #expect(store.post(draft) != nil)
        #expect(store.unreadCount == 2)
        store.markAllRead()
        #expect(store.unreadCount == 0)
        var reloadPrefs = prefs
        reloadPrefs.quietHours = QuietHours(enabled: false)
        let savedPrefs = reloadPrefs
        try? await Task.sleep(for: .milliseconds(200))
        let reloaded = EventStore(history: history, dispatcher: dispatcher, simulated: true, clock: clock, preferences: { savedPrefs })
        await reloaded.load()
        #expect(reloaded.events.count == 2)
        #expect(reloaded.events.allSatisfy { $0.isRead })
        #expect(reloaded.events[0].titleText?.key == "%@ is offline")
        #expect(dispatcher.delivered.count == 2)
    }
}
