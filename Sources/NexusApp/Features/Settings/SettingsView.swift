import SwiftUI
import AppKit
import NexusCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", modules = "Modules", monitoring = "Monitoring", notifications = "Notifications", menuBar = "Menu Bar", privacy = "Privacy & Data"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .modules: "square.grid.2x2"
        case .monitoring: "gauge.with.dots.needle.33percent"
        case .notifications: "bell"
        case .menuBar: "menubar.rectangle"
        case .privacy: "lock.shield"
        }
    }
}

struct SettingsView: View {
    var embedded: Bool
    @Environment(AppContainer.self) private var container
    @State private var tab: SettingsTab = .general
    @State private var roomy = true

    var body: some View {
        if embedded {
            // Inside the main window: same canvas and toolbar pattern as the other modules.
            content(tab)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: 780)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(NX.canvas)
                .navigationTitle(L("Settings"))
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        // Six segments need room; a narrow window gets a menu instead of an overflow arrow.
                        let picker = Picker(L("Section"), selection: $tab) {
                            ForEach(SettingsTab.allCases) { Text(L($0.rawValue)).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        if roomy { picker.pickerStyle(.segmented) } else { picker.pickerStyle(.menu) }
                    }
                }
                .onGeometryChange(for: Bool.self) { $0.size.width >= 840 } action: { roomy = $0 }
        } else {
            // Standalone ⌘, window: the standard macOS settings tab bar.
            TabView(selection: $tab) {
                ForEach(SettingsTab.allCases) { t in
                    content(t)
                        .tabItem { Label(L(t.rawValue), systemImage: t.symbol) }
                        .tag(t)
                }
            }
            .navigationTitle(L("Settings"))
        }
    }

    @ViewBuilder
    private func content(_ t: SettingsTab) -> some View {
        switch t {
        case .general: GeneralSettings()
        case .modules: ModuleSettings()
        case .monitoring: MonitoringSettings()
        case .notifications: NotificationSettings()
        case .menuBar: MenuBarSettings()
        case .privacy: PrivacySettingsView()
        }
    }
}

/// Binding helper into AppSettings.
@MainActor
private func setting<T>(_ container: AppContainer, _ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
    Binding(get: { container.settings[keyPath: keyPath] }, set: { v in container.settingsStore.update { $0[keyPath: keyPath] = v } })
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppContainer.self) private var container
    @Environment(ToastCenter.self) private var toasts
    @State private var showLiveSheet = false
    @State private var confirmReset = false
    @State private var switching = false

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { container.settings.language }, set: { LanguageSwitcher.apply($0, container: container) })) {
                    ForEach(AppLanguage.allCases) { Text($0.nativeName).tag($0) }
                } label: {
                    Label(L("Language"), systemImage: "globe")
                }
                .pickerStyle(.segmented)
                Text(L("Switches immediately. System-provided menus (Edit, Window) follow after the next launch."))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                Picker(L("Appearance"), selection: setting(container, \.appearance)) {
                    ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: { Text(L("Interface")) }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle().fill(container.mode == .simulation ? NX.simulated : NX.good).frame(width: 8, height: 8)
                            Text(container.mode == .simulation ? L("Simulation mode") : L("Live mode")).font(NX.Font.bodyMedium)
                        }
                        Text(container.mode == .simulation
                             ? L("All servers, network checks and remote actions are simulated with fictional data. Nothing leaves this Mac.")
                             : L("Sources you configure and enable are contacted for real. Simulation data is kept separately."))
                            .font(NX.Font.caption).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if switching { ProgressView().controlSize(.small) }
                    if container.mode == .simulation {
                        Button(L("Enable Live Mode…")) { showLiveSheet = true }
                    } else {
                        Button(L("Return to Simulation")) {
                            switching = true
                            Task { try? await container.switchMode(to: .simulation, confirmed: true); switching = false }
                        }
                    }
                }
                if container.mode == .simulation {
                    Button(L("Reset Simulation Data…")) { confirmReset = true }
                }
            } header: { Text(L("Data source mode")) }

            Section {
                LabeledContent(L("Version"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
                LabeledContent(L("Data folder")) {
                    Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([container.directory.root]) }
                }
            } header: { Text(L("About")) }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showLiveSheet) { LiveModeSheet() }
        .confirmationDialog(L("Reset simulation data?"), isPresented: $confirmReset) {
            Button(L("Reset"), role: .destructive) { Task { try? await container.resetSimulationData(); toasts.show(L("Simulation data restored")) } }
        } message: { Text(L("Restore demo infrastructure and experiments. Keep subscriptions, AI records and Live data.")) }
    }
}

enum LanguageSwitcher {
    @MainActor
    static func apply(_ language: AppLanguage, container: AppContainer) {
        container.settingsStore.update { $0.language = language }
        // AppKit's own menus (Edit, Window…) read this at launch.
        UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
    }
}

struct LiveModeSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var understood = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.l) {
            HStack(spacing: 10) {
                IconTile(symbol: "bolt.shield", color: NX.warning, size: 36)
                Text(L("Enable Live mode")).font(NX.Font.pageTitle)
            }
            Text(L("Live mode has a separate workspace. Previously enabled checks resume. Imported items start paused."))
                .font(NX.Font.body).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                bullet("server.rack", L("Servers you enable are polled over SSH with one fixed, read-only query, using your SSH agent or the key file you chose."))
                bullet("network", L("The Network page reads this Mac's connection, router, DNS and Wi-Fi signal from macOS and keeps a week of minute summaries on this Mac. It sends nothing until you turn on quality checks."))
                bullet("terminal", L("“Connect in Terminal” opens Terminal and starts ssh when you click it."))
                bullet("lock.shield", L("No telemetry, no cloud service, no automatic discovery. Configuration stays in your data folder with owner-only permissions."))
            }
            Toggle(L("I understand that enabled sources will be contacted from this Mac."), isOn: $understood)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Enable Live Mode")) {
                    Task {
                        do { try await container.switchMode(to: .live, confirmed: true); dismiss() } catch { self.error = error.localizedDescription }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!understood)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(NX.accent)
            Text(text).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Modules

struct ModuleSettings: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        Form {
            Section {
                ForEach(AppModule.allCases.filter(\.canDisable)) { m in
                    Toggle(isOn: Binding(get: { container.settings.isEnabled(m) }, set: { on in
                        container.settingsStore.update { if on { $0.disabledModules.remove(m) } else { $0.disabledModules.insert(m) } }
                        container.applyModuleSettings()
                    })) {
                        Label(m.title, systemImage: m.symbol)
                    }
                }
            } header: { Text(L("Modules")) } footer: {
                Text(L("A disabled module disappears from the sidebar and stops all of its collection."))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Monitoring

struct MonitoringSettings: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        Form {
            if container.settings.isEnabled(.network) { NetworkSettingsSection() }
            Section {
                Picker(L("This Mac, window visible"), selection: setting(container, \.refresh.localForeground)) {
                    ForEach([1.0, 2, 3, 5, 10], id: \.self) { Text(L("Every %@ s", Int($0))).tag($0) }
                }
                Picker(L("This Mac, in background"), selection: setting(container, \.refresh.localBackground)) {
                    ForEach([5.0, 10, 20, 30, 60], id: \.self) { Text(L("Every %@ s", Int($0))).tag($0) }
                }
                Picker(L("Servers in background"), selection: setting(container, \.refresh.backgroundMultiplier)) {
                    ForEach([1.0, 2, 3, 5], id: \.self) { Text(L("%@× slower", Int($0))).tag($0) }
                }
                Toggle(L("Slow down further in Low Power Mode"), isOn: setting(container, \.refresh.respectLowPowerMode))
            } header: { Text(L("Refresh cadence")) } footer: {
                Text(L("Sampling also slows automatically when macOS reports a serious thermal state."))
            }
            Section(L("Local alerts")) {
                LabeledContent(L("Sustained CPU above")) {
                    Picker("", selection: setting(container, \.localAlerts.cpu)) { ForEach([0.8, 0.9, 0.95], id: \.self) { Text(NXFormat.percent($0)).tag($0) } }.labelsHidden().fixedSize()
                }
                Toggle(L("Critical memory pressure"), isOn: setting(container, \.localAlerts.memoryPressure))
                LabeledContent(L("Startup disk free below")) {
                    Picker("", selection: setting(container, \.localAlerts.diskFree)) { ForEach([0.05, 0.1, 0.15, 0.2], id: \.self) { Text(NXFormat.percent($0)).tag($0) } }.labelsHidden().fixedSize()
                }
                LabeledContent(L("Battery below")) {
                    Picker("", selection: setting(container, \.localAlerts.batteryLow)) { ForEach([0.1, 0.15, 0.2, 0.3], id: \.self) { Text(NXFormat.percent($0)).tag($0) } }.labelsHidden().fixedSize()
                }
            }
            Section {
                Stepper(L("Minute-level history: %@ days", container.settings.retention.minuteResolutionDays), value: setting(container, \.retention.minuteResolutionDays), in: 1...30)
                Stepper(L("Hourly history: %@ days", container.settings.retention.hourResolutionDays), value: setting(container, \.retention.hourResolutionDays), in: 7...730, step: 7)
                Stepper(L("Event history: %@ days", container.settings.retention.eventDays), value: setting(container, \.retention.eventDays), in: 7...365, step: 7)
            } header: { Text(L("History retention")) } footer: {
                Text(L("Samples are averaged per minute in memory and written in batches, then rolled up hourly. Older data is pruned automatically."))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Network

/// Quality checks (the only thing the network module sends), problem notifications and the
/// history kept on this Mac.
struct NetworkSettingsSection: View {
    @Environment(AppContainer.self) private var container
    @Environment(ToastCenter.self) private var toasts
    @State private var editingTargets = false
    @State private var confirmClear = false

    private var network: NetworkSettings { container.settings.network }
    private var monitor: NetworkMonitor { container.workspace.network }

    var body: some View {
        Section {
            if container.mode == .live {
                Toggle(isOn: Binding(get: { network.qualityChecks && !network.qualityTargets.isEmpty }, set: { on in
                    if on, network.qualityTargets.isEmpty { editingTargets = true } else { setQuality(on) }
                })) {
                    Text(L("Quality checks"))
                    Text(L("Latency to your router and the internet, every 10 seconds"))
                }
                LabeledContent(L("Targets")) {
                    HStack(spacing: NX.Space.s) {
                        Text(network.qualityTargets.isEmpty ? L("Not set") : network.qualityTargets.map(\.display).joined(separator: ", "))
                            .font(NX.Font.mono).foregroundStyle(NX.textSecondary).lineLimit(1).truncationMode(.middle)
                        Button(L("Edit…")) { editingTargets = true }
                    }
                }
            } else {
                LabeledContent(L("Quality checks"), value: L("Simulated, nothing is sent"))
            }
            Toggle(isOn: setting(container, \.network.notifyProblems)) {
                Text(L("Notify about network problems"))
                Text(L("When the connection drops or the internet stops answering for 2 minutes, or stays slow for 5. Once per problem."))
            }
            if container.mode == .live {
                LabeledContent(L("History")) {
                    HStack(spacing: NX.Space.s) {
                        Text(L("7 days, on this Mac · %@", NXFormat.bytes(UInt64(max(0, monitor.storedBytes)), style: .file)))
                            .foregroundStyle(NX.textSecondary)
                        Button(L("Clear…"), role: .destructive) { confirmClear = true }
                    }
                }
            }
        } header: { Text(L("Network")) } footer: {
            Text(container.mode == .live
                 ? L("Observation only reads what macOS reports and sends nothing. Quality checks send one ICMP echo to the router and one TCP handshake to each target; they are off until you turn them on. The history holds one summary per minute, with no network names or addresses.")
                 : L("Simulation mode shows a fictional network. Nothing on this Mac is read and nothing is sent."))
        }
        .sheet(isPresented: $editingTargets) {
            NetworkQualitySheet(initial: network.qualityTargets, simulated: false) { targets in
                container.settingsStore.update {
                    $0.network.targets = targets.map(\.display)
                    $0.network.qualityChecks = true
                }
                container.applyNetworkSettings()
            }
        }
        .confirmationDialog(L("Clear the network history?"), isPresented: $confirmClear) {
            Button(L("Clear History"), role: .destructive) {
                monitor.clearHistory()
                toasts.show(L("Network history cleared"))
            }
        } message: {
            Text(L("The minute summaries of the last 7 days are deleted from this Mac. This cannot be undone."))
        }
    }

    private func setQuality(_ on: Bool) {
        container.settingsStore.update { $0.network.qualityChecks = on }
        container.applyNetworkSettings()
    }
}

// MARK: - Notifications

struct NotificationSettings: View {
    @Environment(AppContainer.self) private var container
    @State private var authorization: NotificationAuthorization = .notDetermined

    var body: some View {
        Form {
            Section {
                Toggle(L("Show macOS notifications"), isOn: Binding(get: { container.settings.notifications.systemNotifications }, set: { on in
                    container.settingsStore.update { $0.notifications.systemNotifications = on }
                    if on { Task { _ = await container.requestNotificationPermission(); authorization = await container.notificationAuthorization() } }
                }))
                if authorization == .denied {
                    Notice(tone: .warning, title: L("Notifications are blocked"), message: L("Allow NEXUS in System Settings › Notifications."))
                } else if authorization == .unavailable {
                    Text(L("System notifications are available when NEXUS runs as an app bundle.")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
                Picker(L("Minimum severity for banners"), selection: setting(container, \.notifications.minimumSystemSeverity)) {
                    ForEach(EventSeverity.allCases) { Text($0.title).tag($0) }
                }
                Picker(L("Repeat cooldown"), selection: setting(container, \.notifications.cooldownMinutes)) {
                    ForEach([5.0, 15, 30, 60, 240], id: \.self) { Text(L("%@ minutes", Int($0))).tag($0) }
                }
            } header: { Text(L("Delivery")) } footer: {
                Text(L("Notifications are generated locally; no push service is involved. Duplicate alerts are suppressed during the cooldown."))
            }
            Section(L("Quiet hours")) {
                Toggle(L("Silence banners during quiet hours"), isOn: setting(container, \.notifications.quietHours.enabled))
                if container.settings.notifications.quietHours.enabled {
                    timePicker(L("From"), \.notifications.quietHours.start)
                    timePicker(L("Until"), \.notifications.quietHours.end)
                }
            }
            Section(L("Categories")) {
                ForEach(EventCategory.current) { c in
                    Toggle(isOn: Binding(get: { !container.settings.notifications.disabledCategories.contains(c) }, set: { on in
                        container.settingsStore.update { if on { $0.notifications.disabledCategories.remove(c) } else { $0.notifications.disabledCategories.insert(c) } }
                    })) { Label(c.title, systemImage: c.symbol) }
                }
            }
        }
        .formStyle(.grouped)
        .task { authorization = await container.notificationAuthorization() }
    }

    private func timePicker(_ label: String, _ kp: WritableKeyPath<AppSettings, Int>) -> some View {
        Picker(label, selection: setting(container, kp)) {
            ForEach(Array(stride(from: 0, to: 1_440, by: 30)), id: \.self) { m in Text(NotificationsView.hm(m)).tag(m) }
        }
    }
}

// MARK: - Menu bar

struct MenuBarSettings: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        Form {
            Section {
                Toggle(L("Show NEXUS in the menu bar"), isOn: setting(container, \.showMenuBarExtra))
                Text(L("With the menu bar item on, closing the main window keeps NEXUS running at a low sampling rate."))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            }
            Section {
                ForEach(MenuBarItem.allCases) { item in
                    Toggle(item.title, isOn: Binding(get: { container.settings.menuBarItems.contains(item) }, set: { on in
                        container.settingsStore.update { s in
                            if on { if !s.menuBarItems.contains(item) { s.menuBarItems.append(item) } } else { s.menuBarItems.removeAll { $0 == item } }
                        }
                    }))
                }
            } header: { Text(L("Shown next to the icon")) } footer: {
                Text(L("Keep this short; every item takes menu bar space. All values are always visible in the panel."))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Privacy & data

struct PrivacySettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ToastCenter.self) private var toasts
    @State private var includeDetails = false
    @State private var footprint: (local: (Int, Int, Int), workspace: (Int, Int, Int))?
    @State private var importError: String?
    @State private var showInfrastructure = false
    @State private var confirmImport: Data?
    @State private var confirmErase = false

    var body: some View {
        Form {
            Section {
                Toggle(L("Aggregate network throughput"), isOn: setting(container, \.privacy.collectNetworkThroughput))
                Toggle(L("Disk read/write activity"), isOn: setting(container, \.privacy.collectDiskActivity))
                Toggle(L("Detailed battery readings"), isOn: setting(container, \.privacy.collectBatteryDetails))
            } header: { Text(L("Local collection")) } footer: {
                Text(L("Throughput is a system-wide byte count only. NEXUS never inspects connections, destinations, processes or other apps."))
            }
            Section {
                Toggle(L("Include hosts, usernames, key paths and check targets"), isOn: $includeDetails)
                HStack {
                    Button(L("Export Configuration…")) { export() }
                    Button(L("Import Configuration…")) { pickImport() }
                }
                Button(L("Import servers…")) { showInfrastructure = true }
                    .disabled(container.mode != .live)
                if container.mode != .live { Text(L("Switch to Live mode first.")).foregroundStyle(.secondary) }
                Text(L("Secrets are never exported. Imported servers arrive with monitoring switched off."))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            } header: { Text(L("Export & import")) }
            Section {
                if let f = footprint {
                    LabeledContent(L("Local history rows"), value: "\(f.local.0 + f.local.1)")
                    LabeledContent(L("Workspace history rows"), value: "\(f.workspace.0 + f.workspace.1)")
                    LabeledContent(L("Stored events"), value: "\(f.workspace.2)")
                }
                LabeledContent(L("Location"), value: container.directory.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                Button(L("Erase Local History…"), role: .destructive) { confirmErase = true }
            } header: { Text(L("Storage")) } footer: {
                Text(L("Folders are created with owner-only permissions (0700) and files with 0600."))
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented:$showInfrastructure) { InfrastructureSheet() }
        .task { footprint = await container.storageFootprint() }
        .alert(L("Import failed"), isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button(L("OK")) {}
        } message: { Text(importError ?? "") }
        .confirmationDialog(L("Replace this workspace's configuration?"), isPresented: Binding(get: { confirmImport != nil }, set: { if !$0 { confirmImport = nil } })) {
            Button(L("Import"), role: .destructive) {
                if let data = confirmImport {
                    do { try container.importConfiguration(data); toasts.show(L("Configuration imported")) } catch { importError = error.localizedDescription }
                }
            }
        } message: { Text(L("Servers, hosts, subscriptions, experiments and AI records in the current workspace will be replaced.")) }
        .confirmationDialog(L("Erase this Mac's metric history?"), isPresented: $confirmErase) {
            Button(L("Erase"), role: .destructive) { Task { await container.eraseLocalHistory(); footprint = await container.storageFootprint(); toasts.show(L("Local history erased")) } }
        }
    }

    private func export() {
        do {
            let data = try container.exportConfiguration(includeConnectionDetails: includeDetails)
            if FilePanels.save(data: data, suggestedName: "nexus-config.json") { toasts.show(L("Configuration exported")) }
        } catch {
            toasts.show(error.localizedDescription, tone: .critical)
        }
    }

    private func pickImport() {
        guard let url = FilePanels.chooseFile(title: L("Import NEXUS configuration"), allowedExtensions: ["json"]) else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count < 20_000_000 else { throw ValidationError.outOfRange("File size") }
            confirmImport = data
        } catch {
            importError = error.localizedDescription
        }
    }
}
