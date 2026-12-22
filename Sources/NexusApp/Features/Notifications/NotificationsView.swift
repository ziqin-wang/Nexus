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
        Page(maxWidth: 980) {
            statusBar
            if filtered.isEmpty {
                Card {
                    EmptyStateView(symbol: "bell.slash", title: store.events.isEmpty ? L("No events yet") : L("Nothing matches these filters"),
                                   message: L("Server outages, GPU idle time, network check failures, baseline changes, finished experiments, renewals and local resource alerts appear here."))
                }
            }
            ForEach(grouped, id: \.0) { title, events in
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    SectionTitle(title: title, detail: LP("%@ event", "%@ events", events.count))
                    Card(padding: 6) {
                        VStack(spacing: 0) {
                            ForEach(events) { e in
                                EventListRow(event: e)
                                if e.id != events.last?.id { Divider().padding(.leading, 49) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(L("Notifications"))
        .navigationSubtitle(L("%@ unread", store.unreadCount))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker(L("Severity"), selection: $minimum) {
                    Text(L("All")).tag(EventSeverity.info)
                    Text(L("Warnings+")).tag(EventSeverity.warning)
                    Text(L("Critical")).tag(EventSeverity.critical)
                }
                .pickerStyle(.segmented).fixedSize()
                Menu {
                    Button(L("All categories")) { category = nil }
                    Divider()
                    ForEach(EventCategory.allCases) { c in
                        Button { category = c } label: { if category == c { Label(c.title, systemImage: "checkmark") } else { Text(c.title) } }
                    }
                } label: { Label(category?.title ?? L("Category"), systemImage: "line.3.horizontal.decrease.circle") }
                Toggle(isOn: $unreadOnly) { Label(L("Unread"), systemImage: "envelope.badge") }.help(L("Show unread only"))
                Button { store.markAllRead() } label: { Label(L("Mark All Read"), systemImage: "checkmark.circle") }.disabled(store.unreadCount == 0)
                Button(role: .destructive) { confirmClear = true } label: { Label(L("Clear"), systemImage: "trash") }.disabled(store.events.isEmpty)
            }
        }
        .confirmationDialog(L("Clear all events?"), isPresented: $confirmClear) {
            Button(L("Clear All"), role: .destructive) { store.clearAll() }
        } message: { Text(L("The event history for this workspace is permanently deleted.")) }
        .task { authorization = await container.notificationAuthorization() }
    }

    private var statusBar: some View {
        let prefs = container.settings.notifications
        return HStack(spacing: NX.Space.m) {
            Image(systemName: prefs.systemNotifications ? "bell.badge.fill" : "bell.slash").foregroundStyle(prefs.systemNotifications ? NX.accent : NX.textTertiary)
            VStack(alignment: .leading, spacing: 1) {
                Text(prefs.systemNotifications ? L("macOS notifications are on") : L("macOS notifications are off")).font(NX.Font.bodyMedium)
                Text(statusDetail(prefs)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            }
            Spacer()
            Button(L("Notification Settings…")) { router.open(.settings) }.controlSize(.small)
        }
        .padding(NX.Space.m)
        .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
    }

    private func statusDetail(_ p: NotificationPreferences) -> String {
        let off = p.disabledCategories.intersection(EventCategory.current).count
        var parts = [off == 0 ? L("Events are always recorded here.") : LP("%@ category is switched off and not recorded.", "%@ categories are switched off and not recorded.", off)]
        if p.systemNotifications {
            parts.append(L("Banners for %@ and above.", p.minimumSystemSeverity.title))
            if authorization == .denied { parts.append(L("Permission denied in System Settings.")) }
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
        let store = container.workspace.events
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(event.isRead ? Color.clear : NX.accent).frame(width: 7, height: 7).padding(.top, 10)
            Image(systemName: event.category.symbol).font(.system(size: 14)).foregroundStyle(event.severity == .info ? NX.textSecondary : Tone(event.severity).color).frame(width: 24, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.displayTitle).font(NX.Font.bodyMedium).fontWeight(event.isRead ? .regular : .semibold)
                    if event.severity > .info { StatusPill(tone: Tone(event.severity), text: event.severity.title, compact: true) }
                    if event.simulated { SimulatedBadge() }
                }
                Text(event.displayMessage).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
                Text("\(event.category.title) · \(NXFormat.time(event.date))").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            Spacer()
            Button { store.markRead([event.id]); router.open(module) } label: { Image(systemName: "arrow.up.right") }
                .buttonStyle(.borderless).foregroundStyle(NX.textTertiary).help(L("Open %@", module.title))
                .accessibilityLabel(L("Open %@", module.title))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { store.markRead([event.id], read: true) }
        .hoverHighlight()
        .contextMenu {
            Button(event.isRead ? L("Mark as Unread") : L("Mark as Read")) { store.markRead([event.id], read: !event.isRead) }
            Button(L("Open %@", module.title)) { router.open(module) }
            Divider()
            Button(L("Delete"), role: .destructive) { store.delete([event.id]) }
        }
        .accessibilityElement(children: .combine)
    }
}
