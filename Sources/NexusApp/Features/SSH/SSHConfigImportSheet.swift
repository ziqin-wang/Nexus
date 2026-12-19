import SwiftUI
import NexusCore

/// Preview of the Host entries found in the ssh_config the user chose. Nothing is saved until
/// the user presses Import; proxy/forwarding values are never shown or stored.
struct SSHConfigImportSheet: View {
    var result: SSHConfigParseResult
    @Environment(AppContainer.self) private var container
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var addServers = true
    @State private var error: String?

    private func exists(_ alias: String) -> Bool { container.workspace.ssh.host(alias: alias) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Import from SSH Config")).font(NX.Font.sectionTitle)
                Text(L("Hosts keep exactly the names they have in your ssh_config. Only Host, HostName, User, Port and IdentityFile are used; proxy and forwarding settings are not stored or displayed."))
                    .font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
                if result.skippedIncludes > 0 {
                    Text(LP("%@ Include line was not followed; import that file separately if needed.", "%@ Include lines were not followed; import those files separately if needed.", result.skippedIncludes))
                        .font(NX.Font.caption).foregroundStyle(NX.warning)
                }
            }
            .padding(20)
            Divider()
            if result.entries.isEmpty {
                EmptyStateView(symbol: "doc.text.magnifyingglass", title: L("No Host entries found"),
                               message: L("Wildcard patterns such as “Host *” are defaults, not machines, so they are not listed."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(result.entries) { e in
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: Binding(get: { selected.contains(e.alias) }, set: { on in
                                if on { selected.insert(e.alias) } else { selected.remove(e.alias) }
                            }))
                            .labelsHidden().toggleStyle(.checkbox).disabled(exists(e.alias))
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(e.alias).font(NX.Font.mono).fontWeight(.semibold)
                                    if exists(e.alias) { TagChip(text: L("Already added")) }
                                    if e.usesJumpHost {
                                        StatusPill(tone: .info, text: L("Via jump host"), compact: true)
                                            .help(L("Connect in Terminal works through your ssh_config. Background monitoring does not read ssh_config, so this host is not added as a monitored server."))
                                    }
                                }
                                Text("\(e.user ?? NSUserName())@\(e.hostName ?? e.alias):\(e.port ?? 22)")
                                    .font(NX.Font.monoSmall).foregroundStyle(NX.textSecondary)
                                if let key = e.identityFile {
                                    Text(L("Key: %@ (path only, never read)", (key as NSString).lastPathComponent)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L("Also add them as servers (monitoring stays off until you turn it on)"), isOn: $addServers)
                if let error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical) }
                HStack {
                    Button(L("Select All")) { selected = Set(result.entries.map(\.alias).filter { !exists($0) }) }
                    Spacer()
                    Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(L("Import %@", selected.count)) { importSelected() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                }
            }
            .padding(16)
        }
        .frame(width: 560, height: 560)
        .onAppear { selected = Set(result.entries.map(\.alias).filter { !exists($0) }) }
    }

    private func importSelected() {
        let chosen = result.entries.filter { selected.contains($0.alias) }
        do {
            let (added, skipped) = try container.workspace.ssh.importEntries(chosen, defaultUser: NSUserName())
            var servers = 0
            if addServers {
                for h in added {
                    guard let entry = chosen.first(where: { $0.alias == h.alias }), !entry.usesJumpHost else { continue }
                    var s = ServerConfig(name: h.configName, host: h.host, port: h.port, username: h.username,
                                         auth: h.identityFile.map { .identityFile(path: $0) } ?? .agent, monitoringEnabled: false)
                    s.sshAlias = h.configName
                    if (try? container.workspace.servers.upsert(s)) != nil { servers += 1 }
                }
            }
            toasts.show(L("Imported %@ hosts, %@ servers; skipped %@", added.count, servers, skipped.count))
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
