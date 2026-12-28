import SwiftUI
import NexusCore

/// ⌘K palette: jump to modules and entities, or run common actions.
struct CommandPalette: View {
    @Binding var isPresented: Bool
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var query = ""
    @State private var pointer: CGPoint?
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        /// Where it leads: its sign wears the colour of that module.
        var module: AppModule? = nil
        let action: @MainActor () -> Void
    }

    private var items: [Item] {
        let w = container.workspace, settings = container.settings
        var list: [Item] = []
        if settings.isEnabled(.research) {
            list += [
                Item(id: "n-todo", title: L("New to-do"), subtitle: L("Research Tasks"), symbol: "circle.badge.plus", module: .research) { router.module = .research; router.research.capture = .todo },
                Item(id: "n-exp", title: L("New experiment"), subtitle: L("Research Tasks"), symbol: "flask", module: .research) { router.module = .research; router.research.capture = .experiment },
                Item(id: "n-note", title: L("New log entry"), subtitle: L("Research Tasks"), symbol: "square.and.pencil", module: .research) { router.module = .research; router.research.capture = .note },
            ]
        }
        if settings.isEnabled(.subscriptions) {
            list.append(Item(id: "n-sub", title: L("Add subscription"), subtitle: L("Subscriptions"), symbol: "creditcard", module: .subscriptions) { router.module = .subscriptions; router.subscriptions.adding = true })
        }
        list += AppModule.allCases.filter { settings.isEnabled($0) }.map { m in
            Item(id: "m-\(m.rawValue)", title: m.title, subtitle: L("Go to module"), symbol: m.symbol, module: m) { router.open(m) }
        }
        if settings.isEnabled(.research) {
            list += w.research.projects.map { p in
                Item(id: "p-\(p.id)", title: p.name, subtitle: L("Project · %@", p.stage.title), symbol: "folder", module: .research) { router.openProject(p.id) }
            }
            list += w.research.tasks.map { t in
                Item(id: "t-\(t.id)", title: t.name, subtitle: L("Experiment · %@ · %@", t.project, t.status.title), symbol: "flask", module: .research) { router.openTask(t, in: w.research) }
            }
            list.append(Item(id: "a-report", title: L("Copy this week's research report"), subtitle: L("Action"), symbol: "doc.on.doc", module: .research) {
                Pasteboard.copy(w.research.report())
                toasts.show(L("Report copied as Markdown"))
            })
        }
        if settings.isEnabled(.subscriptions) {
            list += w.subscriptions.subscriptions.map { s in
                Item(id: "u-\(s.id)", title: s.name, subtitle: L("Subscription · %@", s.status(now: .now).title), symbol: "creditcard", module: .subscriptions) { router.openSubscription(s.id) }
            }
        }
        list += w.servers.servers.map { s in
            Item(id: "s-\(s.id)", title: s.name, subtitle: L("Server · %@", s.tags.joined(separator: ", ")), symbol: "server.rack", module: .servers) { router.openServer(s.id) }
        }
        list += w.ssh.hosts.map { h in
            Item(id: "h-\(h.id)", title: h.name, subtitle: L("SSH host · %@", h.group), symbol: "terminal", module: .ssh) {
                router.selectedHost = h.id; router.open(.ssh)
            }
        }
        list += [
            Item(id: "a-read", title: L("Mark all notifications read"), subtitle: L("Action"), symbol: "checkmark.circle", module: .notifications) { w.events.markAllRead() },
            Item(id: "a-net", title: L("Network quality checks…"), subtitle: L("Action"), symbol: "stopwatch", module: .network) {
                router.open(.network); router.network.confirmingQuality = true
            },
            Item(id: "a-dash", title: L("Customize dashboard"), subtitle: L("Action"), symbol: "rectangle.3.group", module: .dashboard) {
                router.open(.dashboard); router.showCustomizeDashboard = true
            },
            Item(id: "a-lang", title: L("Switch language to %@", container.settings.language.other.nativeName), subtitle: "Language · 语言", symbol: "globe") {
                LanguageSwitcher.apply(container.settings.language.other, container: container)
            },
        ]
        return list
    }

    /// Names that start with the text come first; if nothing fits, the text itself becomes a to-do.
    private var filtered: [Item] {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let all = items
        guard !typed.isEmpty else { return Array(all.prefix(14)) }
        let starts = all.filter { $0.title.range(of: typed, options: [.caseInsensitive, .anchored]) != nil }
        let contains = all.filter { i in !starts.contains { $0.id == i.id } && (i.title.localizedCaseInsensitiveContains(typed) || i.subtitle.localizedCaseInsensitiveContains(typed)) }
        var out = Array((starts + contains).prefix(12))
        if container.settings.isEnabled(.research) {
            out.append(Item(id: "c-todo", title: L("Add to-do “%@”", typed), subtitle: L("Research Tasks"), symbol: "circle.badge.plus", module: .research) {
                router.module = .research
                router.research.captureText = typed
                router.research.capture = .todo
            })
        }
        return out
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { isPresented = false }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(NX.textSecondary)
                    TextField(L("Search, or type what to do…"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onSubmit { run(highlighted) }
                }
                .padding(14)
                Divider()
                ScrollViewReader { proxy in ScrollView {
                    VStack(spacing: 2) {
                        let list = filtered
                        if list.isEmpty {
                            Text(L("No matches")).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(20)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                            Button { run(idx) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.symbol).frame(width: 20).foregroundStyle(item.module.map { NX.module($0) } ?? NX.textSecondary)
                                    Text(item.title).font(NX.Font.body)
                                    Spacer()
                                    Text(item.subtitle).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(idx == highlighted ? NX.selection : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .onContinuousHover(coordinateSpace: .global) { phase in
                                // Only a pointer that moves picks a row; one the list opened or scrolled under does not.
                                guard case .active(let at) = phase else { return }
                                if let last = pointer, last != at { highlighted = idx }
                                pointer = at
                            }
                            .id(idx)
                            .accessibilityAddTraits(idx == highlighted ? .isSelected : [])
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { _, now in proxy.scrollTo(now) } }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(NX.hairlineStrong))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
            .padding(.top, 90)
        }
        .takesFocus($focused)
        .onAppear { highlighted = 0 }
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
