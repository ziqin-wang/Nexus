import SwiftUI
import NexusCore

struct NodeEditor: View {
    @State var node: TopologyNode
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var customType = ""
    @State private var error: String?

    static let symbols = ["laptopcomputer", "desktopcomputer", "server.rack", "externaldrive.connected.to.line.below", "point.3.connected.trianglepath.dotted",
                          "network", "wifi.router", "antenna.radiowaves.left.and.right", "cloud", "globe", "scope", "lock.shield", "cpu", "circle.hexagongrid", "building.2"]

    init(node: TopologyNode, isNew: Bool) {
        _node = State(initialValue: node)
        self.isNew = isNew
        if case .custom(let s) = node.kind { _customType = State(initialValue: s) }
    }

    private var kindTag: String {
        switch node.kind {
        case .localDevice: "local"
        case .remoteHost: "remote"
        case .networkService: "service"
        case .endpoint: "endpoint"
        case .custom: "custom"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L("Name"), text: $node.name)
                Picker(L("Type"), selection: Binding(get: { kindTag }, set: { tag in
                    switch tag {
                    case "local": node.kind = .localDevice
                    case "remote": node.kind = .remoteHost
                    case "service": node.kind = .networkService
                    case "endpoint": node.kind = .endpoint
                    default: node.kind = .custom(customType)
                    }
                    if tag != "custom" { node.symbol = node.kind.defaultSymbol }
                })) {
                    Text(L("Local Device")).tag("local")
                    Text(L("Remote Host")).tag("remote")
                    Text(L("Network Service")).tag("service")
                    Text(L("Endpoint")).tag("endpoint")
                    Text(L("Custom…")).tag("custom")
                }
                if kindTag == "custom" {
                    TextField(L("Custom type"), text: $customType).onChange(of: customType) { node.kind = .custom(customType) }
                }
                TextField(L("Zone / level"), text: $node.zone, prompt: Text(L("e.g. Edge, Site 2")))
                LabeledContent(L("Icon")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 8), spacing: 6) {
                        ForEach(Self.symbols, id: \.self) { sym in
                            Image(systemName: sym)
                                .frame(width: 28, height: 28)
                                .background(node.symbol == sym ? NX.selection : NX.track, in: RoundedRectangle(cornerRadius: 6))
                                .onTapGesture { node.symbol = sym }
                        }
                    }
                }
                LabeledContent(L("Colour")) {
                    HStack(spacing: 6) {
                        ForEach(NodeTint.allCases, id: \.self) { t in
                            Circle().fill(NX.tint(t)).frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(.white, lineWidth: node.tint == t ? 2 : 0))
                                .overlay(Circle().strokeBorder(NX.hairlineStrong))
                                .onTapGesture { node.tint = t }
                                .accessibilityLabel(t.rawValue)
                        }
                    }
                }
                TextField(L("Description"), text: $node.notes, axis: .vertical).lineLimit(2...4)
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Node") : L("Save")) {
                    do {
                        if isNew { try container.workspace.network.addNode(node) } else { try container.workspace.network.updateNode(node) }
                        dismiss()
                    } catch { self.error = (error as? LocalizedError)?.errorDescription }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 480, height: 520)
    }
}

struct ProbeEditor: View {
    @State var probe: ProbeConfig
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var baselineText = ""
    @State private var authHeader = ""
    @State private var statusCodes = ""
    @State private var latencyLimit = ""
    @State private var bodyContains = ""
    @State private var jsonPath = ""
    @State private var jsonComparison: Comparison = .equals
    @State private var jsonValue = ""
    @State private var baselineEnabled = false
    @State private var baselinePath = ""
    @State private var resolves = true

    init(probe: ProbeConfig, isNew: Bool) {
        _probe = State(initialValue: probe)
        self.isNew = isNew
        _baselineText = State(initialValue: probe.baseline ?? "")
        for e in probe.expectations {
            switch e {
            case .statusCodeIn(let c): _statusCodes = State(initialValue: c.map(String.init).joined(separator: ", "))
            case .latencyBelow(let ms): _latencyLimit = State(initialValue: String(Int(ms)))
            case .bodyContains(let s): _bodyContains = State(initialValue: s)
            case .jsonField(let p, let c, let v): _jsonPath = State(initialValue: p); _jsonComparison = State(initialValue: c); _jsonValue = State(initialValue: v)
            case .matchesBaseline(let p): _baselineEnabled = State(initialValue: true); _baselinePath = State(initialValue: p ?? "")
            case .resolves: _resolves = State(initialValue: true)
            }
        }
    }

    private var store: NetworkStore { container.workspace.network }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Check")) {
                    TextField(L("Name"), text: $probe.name, prompt: Text(L("e.g. Node C health API")))
                    Picker(L("Role"), selection: $probe.role) { ForEach(ProbeRole.allCases, id: \.self) { Text($0.title).tag($0) } }
                    Picker(L("Protocol"), selection: $probe.kind) { ForEach(ProbeKind.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) } }
                    scopePicker
                }
                Section(L("Target")) {
                    if probe.kind == .http {
                        TextField(L("URL"), text: Binding(get: { probe.target.url ?? "" }, set: { probe.target.url = $0 }), prompt: Text(L("https://service.example/health")))
                    } else {
                        TextField(L("Host"), text: $probe.target.host, prompt: Text(L("hostname or IP address")))
                        if probe.kind == .tcp {
                            TextField(L("Port"), value: Binding(get: { probe.target.port ?? 443 }, set: { probe.target.port = $0 }), format: .number.grouping(.never))
                        }
                    }
                    Picker(L("IP version"), selection: $probe.ipFamily) { ForEach(IPFamily.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .disabled(probe.kind == .http)
                    if probe.kind == .http {
                        Text(L("HTTP checks use the system resolver; force IPv4/IPv6 with a TCP, ICMP or DNS check. Redirects are reported, never followed."))
                            .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                    }
                    if probe.kind == .icmp {
                        Text(L("Uses an unprivileged ICMP socket. If macOS refuses, the check reports “permission” rather than guessing."))
                            .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                    }
                }
                Section(L("Schedule")) {
                    Picker(L("Interval"), selection: $probe.interval) { ForEach([15.0, 30, 60, 120, 300, 900, 3_600], id: \.self) { Text(NXFormat.duration($0)).tag($0) } }
                    Picker(L("Timeout"), selection: $probe.timeout) { ForEach([1.0, 2, 3, 5, 10, 20], id: \.self) { Text(L("%@ s", Int($0))).tag($0) } }
                    Stepper(LP("Down after %@ consecutive failure", "Down after %@ consecutive failures", probe.failureThreshold), value: $probe.failureThreshold, in: 1...20)
                }
                Section(L("Success conditions")) {
                    if probe.kind == .http {
                        TextField(L("Status codes"), text: $statusCodes, prompt: Text(L("200, 204 (default: 200–399)")))
                        TextField(L("Body contains"), text: $bodyContains)
                        HStack {
                            TextField(L("JSON field"), text: $jsonPath, prompt: Text(L("data.status")))
                            Picker("", selection: $jsonComparison) { ForEach(Comparison.allCases, id: \.self) { Text($0.symbol).tag($0) } }.labelsHidden().frame(width: 100)
                            TextField(L("Value"), text: $jsonValue).disabled(jsonComparison == .exists)
                        }
                    }
                    if probe.kind == .dns { Toggle(L("Name must resolve"), isOn: $resolves) }
                    TextField(L("Latency below (ms)"), text: $latencyLimit, prompt: Text(L("optional")))
                }
                Section {
                    Toggle(L("Compare with a baseline value"), isOn: $baselineEnabled)
                    if baselineEnabled {
                        if probe.kind == .http { TextField(L("JSON path (empty = whole body)"), text: $baselinePath) }
                        TextField(L("Expected baseline"), text: $baselineText, prompt: Text(probe.kind == .dns ? "192.0.2.10,192.0.2.11" : L("value you expect")))
                        if container.mode == .simulation && probe.role == .endToEnd {
                            Toggle(L("Treat a match as evidence that the path is in use"), isOn: $probe.verifiesPath)
                            Text(L("Only enable this if the baseline uniquely identifies the path (for example, an egress identifier echoed by the destination). Links are shown as verified only while such a check passes."))
                                .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                        }
                    }
                } header: { Text(L("Baseline consistency")) }
                Section(L("Alerts")) {
                    Toggle(L("Notify when down or baseline changes"), isOn: $probe.notify)
                    Picker(L("Cooldown"), selection: $probe.cooldownMinutes) { ForEach([5.0, 15, 30, 60, 240], id: \.self) { Text(L("%@ min", Int($0))).tag($0) } }
                }
                if container.mode == .live && probe.kind == .http {
                    Section {
                        SecureField(L("Authorization header value"), text: $authHeader, prompt: Text(L("stored in Keychain, optional")))
                    } header: { Text(L("Credentials")) } footer: { Text(L("Kept in the macOS Keychain; never written to files, exports or logs.")) }
                }
                Section {
                    Toggle(L("Enabled"), isOn: $probe.enabled)
                    if container.mode == .live && probe.enabled {
                        Label(L("When enabled, this check sends real %@ traffic to the target you entered every %@.", probe.kind.title, NXFormat.duration(probe.interval)), systemImage: "exclamationmark.triangle")
                            .font(NX.Font.caption).foregroundStyle(NX.warning)
                    }
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                if !isNew {
                    Button(L("Delete"), role: .destructive) { store.deleteProbe(probe.id); dismiss() }
                }
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Check") : L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 560, height: 720)
    }

    @ViewBuilder
    private var scopePicker: some View {
        let nodes = store.topology.nodes
        switch probe.role {
        case .endToEnd:
            LabeledContent(L("Path")) {
                VStack(alignment: .trailing, spacing: 6) {
                    Text(probe.pathNodes.isEmpty ? L("No nodes") : probe.pathNodes.map { store.topology.node($0)?.name ?? "?" }.joined(separator: " → "))
                        .font(NX.Font.callout)
                    HStack {
                        Menu(L("Add Hop")) {
                            ForEach(nodes) { n in Button(n.name) { probe.scope = .path(probe.pathNodes + [n.id]) } }
                        }
                        Button(L("Clear")) { probe.scope = .path([]) }.disabled(probe.pathNodes.isEmpty)
                    }
                    .controlSize(.small)
                }
            }
        default:
            Picker(L("Node"), selection: Binding<UUID?>(get: { probe.nodeID }, set: { probe.scope = $0.map { .node($0) } ?? .standalone })) {
                Text(L("None (standalone)")).tag(UUID?.none)
                ForEach(nodes) { n in Text(n.name).tag(UUID?.some(n.id)) }
            }
        }
    }

    private func save() {
        var p = probe
        var exps: [Expectation] = []
        do {
            let codes = statusCodes.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if p.kind == .http && !codes.isEmpty {
                guard codes.allSatisfy({ (100...599).contains($0) }) else { throw ValidationError.outOfRange("Status codes") }
                exps.append(.statusCodeIn(codes))
            }
            if let ms = Double(latencyLimit.trimmingCharacters(in: .whitespaces)), ms > 0 { exps.append(.latencyBelow(milliseconds: ms)) }
            if p.kind == .http && !bodyContains.isEmpty { exps.append(.bodyContains(String(bodyContains.prefix(200)))) }
            if p.kind == .http && !jsonPath.trimmingCharacters(in: .whitespaces).isEmpty {
                guard JSONPath.parse(jsonPath) != nil else { throw ValidationError.forbiddenCharacters("JSON path") }
                exps.append(.jsonField(path: jsonPath, comparison: jsonComparison, value: String(jsonValue.prefix(200))))
            }
            if p.kind == .dns && resolves { exps.append(.resolves) }
            if baselineEnabled {
                let path = baselinePath.trimmingCharacters(in: .whitespaces)
                if !path.isEmpty, JSONPath.parse(path) == nil { throw ValidationError.forbiddenCharacters("Baseline path") }
                exps.append(.matchesBaseline(path: path.isEmpty || p.kind != .http ? nil : path))
                p.baseline = baselineText
            } else {
                p.baseline = nil
                p.verifiesPath = false
            }
            p.expectations = exps
            if p.role == .endToEnd, p.pathNodes.count < 2 { throw ValidationError.outOfRange("Path (choose at least two hops)") }
            if p.role != .endToEnd, case .path = p.scope { p.scope = .standalone }
            if p.kind == .tcp && p.target.port == nil { p.target.port = 443 }
            p = try p.validated()
            if container.mode == .live && p.kind == .http && !authHeader.isEmpty {
                guard p.target.url?.lowercased().hasPrefix("https://") == true, !InputValidator.hasControlCharacters(authHeader) else { throw ValidationError.invalidURL }
                p.requiresHeader = true
                try KeychainSecretStore(service: "local.nexus.NEXUS").setSecret(authHeader, for: LiveProbeProvider.secretKey(for:p))
            }
            try store.upsertProbe(p)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
