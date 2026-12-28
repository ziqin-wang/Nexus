import SwiftUI
import NexusCore

struct NotificationsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var minimum: EventSeverity = .info
    @State private var category: EventCategory?
    @State private var unreadOnly = false
    @State private var confirmClear = false
    @State private var authorization: NotificationAuthorization = .unavailable

    private var store: EventStore { container.workspace.events }

    private var filtered: [NexusEvent] {
        store.events.filter { e in
            e.severity >= minimum && (category == nil || e.category == category) && (!unreadOnly || !e.isRead)
        }
    }

    private var grouped: [(String, [NexusEvent])] {
        let cal = NXLocalization.shared.calendar, now = container.now
        var groups: [(String, [NexusEvent])] = []
        for e in filtered {
            let title: String
            if cal.isDate(e.date, inSameDayAs: now) { title = L("Today") }
            else if cal.isDateInYesterday(e.date) { title = L("Yesterday") }
            else { title = NXFormat.longDay(e.date) }
            if let i = groups.firstIndex(where: { $0.0 == title }) { groups[i].1.append(e) } else { groups.append((title, [e])) }
        }
        return groups
    }

    var body: some View {
        let prefs = container.settings.notifications
        // What was asked for and does not happen is worth the top of the page, the rest is a note at its end.
        let refused = prefs.systemNotifications && authorization == .denied
        Page(maxWidth: 980, spacing: 28) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                HStack(spacing: NX.Space.l) {
                    QuietTabs(title: L("Severity"), selection: $minimum, options: [(.info, L("All")), (.warning, L("Warnings+")), (.critical, L("Critical"))])
                    Spacer(minLength: 0)
                    QuietMenu(title: L("Category"), selection: $category, options: [(nil, L("All categories"))] + EventCategory.allCases.map { ($0, $0.title) })
                    QuietMenu(title: L("Show unread only"), selection: $unreadOnly, options: [(false, L("All events")), (true, L("Unread only"))])
                }
                if refused {
                    AttentionRow(symbol: "bell.slash", color: NX.warning, subject: L("macOS notifications are on"), sentence: L("Permission denied in System Settings.")) { settingsButton }
                }
            }
            if filtered.isEmpty {
                EmptyStateView(symbol: "bell.slash", title: store.events.isEmpty ? L("No events yet") : L("Nothing matches these filters"),
                               message: L("Server outages, GPU idle time, network check failures, baseline changes, finished experiments, renewals and local resource alerts appear here."))
            }
            ForEach(grouped, id: \.0) { title, events in
                VStack(alignment: .leading, spacing: NX.Space.xs) {
                    SectionTitle(title: title, detail: "\(events.count)")
                    LazyVStack(spacing: 0) { ForEach(events) { EventListRow(event: $0) } }
                }
            }
            if !refused {
                HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
                    (Text(prefs.systemNotifications ? L("macOS notifications are on") : L("macOS notifications are off")).foregroundStyle(NX.textSecondary) + Text("  " + statusDetail(prefs)))
                        .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
                    settingsButton
                }
            }
        }
        .navigationTitle(L("Notifications"))
        .navigationSubtitle(L("%@ unread", store.unreadCount))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { store.markAllRead() } label: { Label(L("Mark All Read"), systemImage: "checkmark.circle") }.help(L("Mark All Read")).disabled(store.unreadCount == 0)
                Menu {
                    Button(L("Notification Settings…")) { router.open(.settings) }
                    Divider()
                    Button(L("Clear All") + "…", role: .destructive) { confirmClear = true }.disabled(store.events.isEmpty)
                } label: { Label(L("More"), systemImage: "ellipsis") }
                    .menuIndicator(.hidden)
            }
        }
        .confirmationDialog(L("Clear all events?"), isPresented: $confirmClear) {
            Button(L("Clear All"), role: .destructive) { store.clearAll() }
        } message: { Text(L("The event history for this workspace is permanently deleted.")) }
        .task { authorization = await container.notificationAuthorization() }
    }

    private var settingsButton: some View {
        Button(L("Notification Settings…")) { router.open(.settings) }.buttonStyle(.quiet(NX.accent)).fixedSize()
    }

    private func statusDetail(_ p: NotificationPreferences) -> String {
        let off = p.disabledCategories.intersection(EventCategory.current).count
        var parts = [off == 0 ? L("Events are always recorded here.") : LP("%@ category is switched off and not recorded.", "%@ categories are switched off and not recorded.", off)]
        if p.systemNotifications {
            parts.append(L("Banners for %@ and above.", p.minimumSystemSeverity.title))
            if authorization == .unavailable { parts.append(L("Unavailable outside the app bundle.")) }
        }
        if p.quietHours.enabled { parts.append(L("Quiet hours %@–%@.", Self.hm(p.quietHours.start), Self.hm(p.quietHours.end))) }
        parts.append(L("Cooldown %@ min.", Int(p.cooldownMinutes)))
        return parts.joined(separator: " ")
    }

    static func hm(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

struct EventListRow: View {
    var event: NexusEvent
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private var module: AppModule {
        switch event.category {
        case .serverOffline, .serverRecovered, .gpuIdle, .gpuMemory: .servers
        case .networkCheck, .baselineChange: .network
        case .taskCompleted, .taskFailed, .researchDue: .research
        case .subscriptionDue: .subscriptions
        case .localResource: .localMonitor
        case .system: .settings
        }
    }

    var body: some View {
        let store = container.workspace.events, tone = Tone(event.severity)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: event.category.symbol).font(.system(size: 13)).foregroundStyle(event.severity == .info ? NX.textTertiary : tone.color).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.displayTitle).font(NX.Font.body).fontWeight(event.isRead ? .regular : .semibold).lineLimit(1)
                    if event.simulated { SimulatedBadge() }
                }
                Text(event.displayMessage).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: NX.Space.m)
            HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
                if event.severity > .info { Text(event.severity.title).foregroundStyle(tone.color) }
                Button(event.category.title) { store.markRead([event.id]); router.open(module) }
                    .buttonStyle(.plain).foregroundStyle(NX.textSecondary).help(L("Open %@", module.title))
                Text(NXFormat.time(event.date)).foregroundStyle(NX.textTertiary).monospacedDigit().frame(minWidth: 36, alignment: .trailing)
            }
            .font(NX.Font.caption).lineLimit(1).fixedSize()
        }
        .padding(8)
        .overlay(alignment: .topLeading) {
            if !event.isRead { Circle().fill(NX.accent).frame(width: 5, height: 5).offset(x: 3, y: 14).accessibilityLabel(L("Unread")) }
        }
        .contentShape(Rectangle())
        .onTapGesture { store.markRead([event.id], read: true) }
        .hoverHighlight(radius: NX.Radius.small)
        .padding(.horizontal, -8)
        .contextMenu {
            Button(event.isRead ? L("Mark as Unread") : L("Mark as Read")) { store.markRead([event.id], read: !event.isRead) }
            Button(L("Open %@", module.title)) { router.open(module) }
            Divider()
            Button(L("Delete"), role: .destructive) { store.delete([event.id]) }
        }
        .accessibilityElement(children: .combine)
    }
}
