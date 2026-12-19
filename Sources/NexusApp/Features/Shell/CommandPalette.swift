import SwiftUI
import NexusCore

/// ⌘K palette: jump to modules and entities, or run common actions.
struct CommandPalette: View {
    @Binding var isPresented: Bool
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let action: @MainActor () -> Void
    }

    private var items: [Item] {
        var list: [Item] = AppModule.allCases.filter { container.settings.isEnabled($0) }.map { m in
            Item(id: "m-\(m.rawValue)", title: m.title, subtitle: L("Go to module"), symbol: m.symbol) { router.open(m) }
        }
        let w = container.workspace
        list += w.servers.servers.map { s in
            Item(id: "s-\(s.id)", title: s.name, subtitle: L("Server · %@", s.tags.joined(separator: ", ")), symbol: "server.rack") { router.openServer(s.id) }
        }
        list += w.ssh.hosts.map { h in
            Item(id: "h-\(h.id)", title: h.name, subtitle: L("SSH host · %@", h.group), symbol: "terminal") {
                router.selectedHost = h.id; router.open(.ssh)
            }
        }
        list += w.network.topology.nodes.map { n in
            Item(id: "n-\(n.id)", title: n.name, subtitle: L("Network node · %@", n.kind.title), symbol: n.symbol) {
                router.selectedNode = n.id; router.open(.network)
            }
        }
        list += w.research.tasks.map { t in
            Item(id: "t-\(t.id)", title: t.name, subtitle: L("Experiment · %@ · %@", t.project, t.status.title), symbol: "flask") {
                router.selectedTask = t.id; router.open(.research)
            }
        }
        list += [
            Item(id: "a-read", title: L("Mark all notifications read"), subtitle: L("Action"), symbol: "checkmark.circle") { w.events.markAllRead() },
            Item(id: "a-pause", title: w.network.isPaused ? L("Resume network checks") : L("Pause network checks"), subtitle: L("Action"), symbol: w.network.isPaused ? "play.circle" : "pause.circle") {
                w.network.setPaused(!w.network.isPaused)
            },
            Item(id: "a-dash", title: L("Customize dashboard"), subtitle: L("Action"), symbol: "rectangle.3.group") {
                router.open(.dashboard); router.showCustomizeDashboard = true
            },
            Item(id: "a-lang", title: L("Switch language to %@", container.settings.language.other.nativeName), subtitle: "Language · 语言", symbol: "globe") {
                LanguageSwitcher.apply(container.settings.language.other, container: container)
            },
        ]
        return list
    }

    private var filtered: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(items.prefix(12)) }
        return items.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) }.prefix(14).map { $0 }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18).ignoresSafeArea().onTapGesture { isPresented = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(NX.textSecondary)
                    TextField(L("Search modules, servers, hosts, nodes, experiments…"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onSubmit { run(highlighted) }
                    Text(L("esc")).font(NX.Font.micro).foregroundStyle(NX.textTertiary)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(NX.hairlineStrong))
                }
                .padding(14)
                Divider()
                ScrollView {
                    VStack(spacing: 2) {
                        let list = filtered
                        if list.isEmpty {
                            Text(L("No matches")).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(20)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                            HStack(spacing: 10) {
                                Image(systemName: item.symbol).frame(width: 20).foregroundStyle(idx == highlighted ? NX.accent : NX.textSecondary)
                                Text(item.title).font(NX.Font.body)
                                Spacer()
                                Text(item.subtitle).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(idx == highlighted ? NX.selection : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture { run(idx) }
                            .onHover { if $0 { highlighted = idx } }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 360)
            }
            .frame(width: 600)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(NX.hairlineStrong))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
            .padding(.top, 90)
        }
        .onAppear { focused = true; highlighted = 0 }
        .onChange(of: query) { highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(0, filtered.count - 1)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(0, highlighted - 1); return .handled }
        .onKeyPress(.escape) { isPresented = false; return .handled }
    }

    private func run(_ idx: Int) {
        let list = filtered
        guard list.indices.contains(idx) else { return }
        isPresented = false
        list[idx].action()
    }
}

struct NexusCommands: Commands {
    let router: Router
    let container: AppContainer

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("New Item")) { router.newItemRequest += 1 }.keyboardShortcut("n")
        }
        CommandGroup(after: .sidebar) {
            Button(L("Command Palette…")) { router.showPalette.toggle() }.keyboardShortcut("k")
            Button(L("Refresh")) { router.refreshRequest += 1 }.keyboardShortcut("r")
            Divider()
            ForEach(Array(AppModule.allCases.prefix(9).enumerated()), id: \.element) { i, m in
                Button(m.title) { router.open(m) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
        }
    }
}
