import SwiftUI
import NexusCore

struct SSHView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var search = ""
    @State private var editing: SSHHost?
    @State private var confirmDelete: SSHHost?
    @State private var simulatedCommand: String?
    @State private var importResult: SSHConfigParseResult?
    @State private var showLiveOnly = false
    @State private var importError: String?

    private var store: SSHStore { container.workspace.ssh }

    private var filtered: [SSHHost] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.hosts }
        return store.hosts.filter { h in
            [h.name, h.configName, h.host, h.username, h.group, h.tags.joined(separator: " ")].contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        @Bindable var router = router
        let selected = filtered.first { $0.id == router.selectedHost } ?? filtered.first
        GeometryReader { geo in HStack(spacing: 0) {
            hostList(selected: selected?.id)
                .frame(width: geo.size.width < 860 ? 230 : 300)
            Divider()
            Group {
                if let h = selected {
                    SSHHostDetail(host: h, onConnect: { connect(h) }, onEdit: { editing = h }, onDelete: { confirmDelete = h })
                        .id(h.id)
                } else {
                    EmptyStateView(symbol: "terminal", title: L("No SSH hosts"),
                                   message: L("Add a host or import selected SSH entries in Live mode. Private keys stay with SSH.")) {
                        Button(L("Add Host…")) { editing = SSHHost(name: "", host: "", username: "") }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(NX.canvas)
        } }
        .navigationTitle(L("SSH"))
        .navigationSubtitle(LP("%@ host", "%@ hosts", store.hosts.count))
        .searchable(text: $search, placement: .toolbar, prompt: L("Search hosts"))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L("Add Host…")) { editing = SSHHost(name: "", host: "", username: "") }
                    Button(L("Import from SSH Config…")) { startImport() }
                } label: { Label(L("Add Host"), systemImage: "plus") }
                .help(L("Add a host manually, or import Host entries from an ssh_config file you choose"))
            }
        }
        .sheet(item: $editing) { h in SSHHostEditor(host: h, isNew: !store.hosts.contains { $0.id == h.id }) }
        .confirmationDialog(L("Delete %@?", confirmDelete?.name ?? ""), isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button(L("Delete"), role: .destructive) { if let h = confirmDelete { store.delete(h.id) } }
        } message: { Text(L("Only the saved connection is removed. Nothing on the host changes.")) }
        .alert(L("Simulation mode"), isPresented: Binding(get: { simulatedCommand != nil }, set: { if !$0 { simulatedCommand = nil } })) {
            Button(L("Copy Command")) { if let c = simulatedCommand { Pasteboard.copy(c); toasts.show(L("Command copied")) } }
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(L("No connection was made. In Live mode, NEXUS would open Terminal and run:\n\n%@", simulatedCommand ?? ""))
        }
        .sheet(isPresented: Binding(get: { importResult != nil }, set: { if !$0 { importResult = nil } })) {
            if let r = importResult { SSHConfigImportSheet(result: r) }
        }
        .alert(L("Import is available in Live mode"), isPresented: $showLiveOnly) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(L("Simulation mode only contains fictional machines. To keep real hosts separate from demo data, enable Live mode in Settings first, then import your ssh_config."))
        }
        .alert(L("Import failed"), isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button(L("OK")) {}
        } message: { Text(importError ?? "") }
        .onChange(of: router.newItemRequest) { editing = SSHHost(name: "", host: "", username: "") }
    }

    /// User-initiated only: the user picks the file; NEXUS reads it once, here, and keeps nothing but
    /// the selected Host entries' names, addresses, users, ports and key paths.
    private func startImport() {
        guard container.mode == .live else { showLiveOnly = true; return }
        let panel = NSOpenPanel()
        panel.title = L("Choose an ssh_config file")
        panel.message = L("Only Host, HostName, User, Port and IdentityFile are read. Proxy and forwarding settings are not stored.")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= SSHConfigParser.maxBytes else { throw ValidationError.outOfRange("File size") }
            importResult = SSHConfigParser.parse(String(decoding: data, as: UTF8.self))
        } catch {
            importError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func connect(_ h: SSHHost) {
        switch store.connect(h.id) {
        case .launched: toasts.show(L("Opening Terminal…"))
        case .simulated(let command): simulatedCommand = command
        case .failed(let reason): toasts.show(reason, tone: .critical)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ hosts: [SSHHost], selected: UUID?) -> some View {
        if !hosts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                    .padding(.leading, 8).padding(.top, 6)
                ForEach(hosts) { h in
                    SSHHostRow(host: h, selected: h.id == selected)
                        .contentShape(Rectangle())
                        .onTapGesture { router.selectedHost = h.id }
                        .onTapGesture(count: 2) { connect(h) }
                        .contextMenu {
                            Button(L("Connect in Terminal")) { connect(h) }
                            Button(L("Copy SSH Command")) {
                                if let c = try? SSHCommandBuilder.displayCommand(for: h) { Pasteboard.copy(c); toasts.show(L("Command copied")) }
                            }
                            Button(h.isFavorite ? L("Remove from Favorites") : L("Add to Favorites")) { store.toggleFavorite(h.id) }
                            Button(L("Edit…")) { editing = h }
                            Divider()
                            Button(L("Delete…"), role: .destructive) { confirmDelete = h }
                        }
                }
            }
        }
    }

    private func hostList(selected: UUID?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if search.isEmpty {
                    // Every host is listed once: favorites, then recent ones when the list is long, then the groups.
                    let favorites = store.favorites
                    let recent = store.hosts.count > 8 ? store.recent.filter { !$0.isFavorite } : []
                    let shown = Set((favorites + recent).map(\.id))
                    section(L("Favorites"), favorites, selected: selected)
                    section(L("Recent"), recent, selected: selected)
                    ForEach(store.groups, id: \.self) { g in
                        section(g, store.hosts.filter { $0.group == g && !shown.contains($0.id) }.sorted { $0.name < $1.name }, selected: selected)
                    }
                } else {
                    section(L("Results"), filtered, selected: selected)
                    if filtered.isEmpty {
                        Text(L("No hosts match “%@”.", search)).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(8)
                    }
                }
            }
            .padding(10)
        }
        .background(NX.canvas)
    }
}

struct SSHHostRow: View {
    var host: SSHHost
    var selected: Bool
    @Environment(AppContainer.self) private var container

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal").font(.system(size: 13)).foregroundStyle(selected ? NX.accent : NX.textTertiary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(host.name).font(NX.Font.bodyMedium).lineLimit(1)
                    if host.isFavorite { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(NX.warning) }
                }
                Text("\(host.configName) · \(host.username)@\(host.host)").font(NX.Font.monoSmall).foregroundStyle(NX.textSecondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            SSHHostStatus(host: host, compact: true)
        }
        .padding(8)
        .hoverHighlight(selected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Connection status reuses server monitoring when the same host is monitored; otherwise it is
/// "not checked" — NEXUS does not probe SSH hosts on its own.
struct SSHHostStatus: View {
    var host: SSHHost
    var compact = false
    @Environment(AppContainer.self) private var container

    var body: some View {
        let servers = container.workspace.servers.servers
        let match = servers.first { $0.sshAlias == host.configName } ?? servers.first { $0.host == host.host && $0.port == host.port }
        if let match, let rt = container.workspace.servers.runtime[match.id], match.monitoringEnabled {
            ServerStateBadge(state: rt.state, compact: compact)
                .help(L("Status from server monitoring of “%@”", match.name))
        } else {
            StatusPill(tone: .neutral, text: L("Not checked"), compact: compact)
                .help(L("NEXUS does not probe SSH hosts. Monitor the server to see its status here."))
        }
    }
}

struct SSHHostDetail: View {
    var host: SSHHost
    var onConnect: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        let command = (try? SSHCommandBuilder.displayCommand(for: host)) ?? L("Invalid configuration")
        Page {
            HStack(alignment: .top, spacing: NX.Space.m) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(host.name).font(NX.Font.pageTitle).lineLimit(1).minimumScaleFactor(0.8)
                        Button { container.workspace.ssh.toggleFavorite(host.id) } label: {
                            Image(systemName: host.isFavorite ? "star.fill" : "star").foregroundStyle(host.isFavorite ? NX.warning : NX.textTertiary)
                        }
                        .buttonStyle(.borderless)
                        .help(host.isFavorite ? L("Remove from Favorites") : L("Add to Favorites"))
                        SSHHostStatus(host: host)
                    }
                    HStack(spacing: 6) {
                        TagChip(text: host.group)
                        ForEach(host.tags, id: \.self) { TagChip(text: $0) }
                    }
                }
                Spacer()
                Button(action: onConnect) {
                    Label(L("Connect in Terminal"), systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help(container.mode == .simulation ? L("Simulation mode: shows the command instead of connecting") : L("Opens Terminal and connects (⌘↩)"))
            }

            Card {
                VStack(alignment: .leading, spacing: 0) {
                    CardHeader(L("Connection"), symbol: "network")
                        .padding(.bottom, NX.Space.s)
                    KeyValueRow(L("SSH config name (Host)")) {
                        HStack(spacing: 6) {
                            if host.connectViaAlias == true { TagChip(text: L("from ssh_config")) }
                            Text(host.configName).font(NX.Font.mono).textSelection(.enabled)
                        }
                    }
                    KeyValueRow(L("HostName")) { Text(host.host).font(NX.Font.mono).textSelection(.enabled) }
                    KeyValueRow(L("Port"), "\(host.port)")
                    KeyValueRow(L("User")) { Text(host.username).font(NX.Font.mono) }
                    KeyValueRow(L("Identity file")) {
                        Text(host.identityFile.map { ($0 as NSString).lastPathComponent } ?? L("Default (agent / ssh defaults)"))
                            .help(host.identityFile ?? "")
                    }
                    KeyValueRow(L("Last connected"), NXFormat.relative(host.lastConnectedAt))
                    KeyValueRow(L("Connections"), NXFormat.integer(host.connectCount))
                }
            }

            Card {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("Command"), symbol: "chevron.left.forwardslash.chevron.right") {
                        Button(L("Copy")) { Pasteboard.copy(command); toasts.show(L("Command copied")) }.controlSize(.small)
                    }
                    Text(command)
                        .font(NX.Font.mono)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    Text(L("Every field is validated and passed as a separate argument, so host names cannot inject shell commands. The key file is only referenced, never read."))
                        .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
            }

            Card {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    let snippet = SSHCommandBuilder.configSnippet(for: host)
                    CardHeader(L("ssh_config entry"), symbol: "doc.text") {
                        Button(L("Copy")) { Pasteboard.copy(snippet); toasts.show(L("Copied")) }.controlSize(.small)
                    }
                    Text(snippet)
                        .font(NX.Font.mono)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    Text(host.connectViaAlias == true
                         ? L("Imported from your ssh_config. “Connect in Terminal” runs ssh with this name, so your own configuration applies.")
                         : L("How this host would look in an ssh_config file. NEXUS never writes to ~/.ssh/config."))
                        .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                    let linked = container.workspace.servers.servers.filter { $0.sshAlias == host.configName }
                    if !linked.isEmpty {
                        HStack(spacing: 6) {
                            Text(L("Monitored as")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                            ForEach(linked) { s in
                                Button(s.name) { router.openServer(s.id) }.buttonStyle(.link).font(NX.Font.caption)
                            }
                        }
                    }
                }
            }

            if !host.notes.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: NX.Space.s) {
                        CardHeader(L("Notes"), symbol: "note.text")
                        Text(host.notes).font(NX.Font.body).textSelection(.enabled)
                    }
                }
            }

            HStack {
                Button(L("Edit…"), action: onEdit)
                Spacer()
                Button(L("Delete…"), role: .destructive, action: onDelete)
            }
        }
    }
}

struct SSHHostEditor: View {
    @State var host: SSHHost
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var tagsText = ""
    @State private var keyPath = ""
    @State private var error: String?

    init(host: SSHHost, isNew: Bool) {
        _host = State(initialValue: host)
        self.isNew = isNew
        _tagsText = State(initialValue: host.tags.joined(separator: ", "))
        _keyPath = State(initialValue: host.identityFile ?? "")
    }

    private var preview: String {
        var h = host
        h.identityFile = keyPath.isEmpty ? nil : keyPath
        return (try? SSHCommandBuilder.displayCommand(for: h)) ?? "—"
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Host")) {
                    TextField(L("Name"), text: $host.name, prompt: Text(L("Server Delta")))
                    TextField(L("SSH config name (Host)"), text: Binding(get: { host.alias ?? "" }, set: { host.alias = $0.isEmpty ? nil : $0 }),
                              prompt: Text(InputValidator.suggestedAlias(from: host.name.isEmpty ? "server-delta" : host.name)))
                    TextField(L("HostName"), text: $host.host, prompt: Text(L("hostname, IPv4 or IPv6")))
                    TextField(L("Port"), value: $host.port, format: .number.grouping(.never))
                    TextField(L("Username"), text: $host.username)
                    HStack {
                        TextField(L("Identity file (optional)"), text: $keyPath, prompt: Text("/Users/you/.ssh/id_ed25519"))
                        Button(L("Choose…")) { if let url = FilePanels.chooseFile(title: L("Choose an SSH identity file")) { keyPath = url.path } }
                    }
                }
                Section(L("Organisation")) {
                    TextField(L("Group"), text: $host.group, prompt: Text(L("General")))
                    TextField(L("Tags"), text: $tagsText, prompt: Text(L("comma separated")))
                    Toggle(L("Favorite"), isOn: $host.isFavorite)
                    TextField(L("Notes"), text: $host.notes, axis: .vertical).lineLimit(2...4)
                }
                Section(L("Preview")) {
                    Text(preview).font(NX.Font.monoSmall).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Host") : L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 500, height: 560)
    }

    private func save() {
        var h = host
        h.identityFile = keyPath.isEmpty ? nil : keyPath
        do {
            h.tags = try InputValidator.tags(fromCommaSeparated: tagsText)
            try container.workspace.ssh.upsert(h)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
