import SwiftUI
import NexusCore

struct Sidebar: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    /// My own work first, then the machines it runs on.
    private let sections: [(String, [AppModule])] = [
        ("", [.dashboard]),
        ("Work", [.research, .subscriptions, .aiUsage]),
        ("Devices", [.localMonitor, .servers, .network, .ssh]),
        ("System", [.notifications, .settings]),
    ]

    private var visible: [(String, [AppModule])] {
        sections.map { ($0.0, $0.1.filter { container.settings.isEnabled($0) || !$0.canDisable }) }.filter { !$0.1.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(visible, id: \.0) { title, modules in
                    if !title.isEmpty {
                        Text(L(title)).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(modules) { row($0) }
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.never)
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand(perform: step)
        .safeAreaInset(edge: .top, spacing: 0) { search }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private func row(_ module: AppModule) -> some View {
        let selected = router.module == module
        return Button { router.module = module } label: {
            HStack(spacing: 8) {
                Image(systemName: module.symbol).font(.system(size: 13)).frame(width: 20)
                    .foregroundStyle(selected ? NX.accent : NX.textSecondary)
                Text(module.title).font(NX.Font.body).fontWeight(selected ? .medium : .regular).foregroundStyle(selected ? NX.accent : NX.textPrimary)
                Spacer(minLength: 4)
                if let badge = badge(for: module) { badge.font(NX.Font.caption).foregroundStyle(NX.textTertiary) }
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: 7, selected: selected)
        .help("\(module.title) (\(shortcut(module)))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func step(_ direction: MoveCommandDirection) {
        let all = visible.flatMap(\.1)
        guard let i = all.firstIndex(of: router.module) else { return }
        switch direction {
        case .up where i > 0: router.module = all[i - 1]
        case .down where i + 1 < all.count: router.module = all[i + 1]
        default: break
        }
    }

    private func shortcut(_ m: AppModule) -> String {
        guard let i = AppModule.allCases.firstIndex(of: m), i < 9 else { return "⌘," }
        return "⌘\(i + 1)"
    }

    /// Only what waits for the user: something is down, due or unread.
    private func badge(for module: AppModule) -> Text? {
        // Read so that the counts follow midnight.
        let w = container.workspace, _ = container.now
        func count(_ n: Int, _ color: Color? = nil) -> Text? {
            guard n > 0 else { return nil }
            let text = Text("\(n)").monospacedDigit()
            return color.map { text.foregroundStyle($0) } ?? text
        }
        switch module {
        case .servers: return count(w.servers.offlineCount, NX.critical)
        case .network:
            guard w.network.isRunning, w.network.glance(now: .now).verdict.level == .problem else { return nil }
            return Text("!").foregroundStyle(NX.warning)
        case .notifications: return count(w.events.unreadCount)
        case .research: return count(w.research.agenda().today.count)
        case .subscriptions:
            return count(w.subscriptions.insights().filter {
                switch $0.kind {
                case .overdue: true
                case .trialEnding(let days): days <= 3
                default: false
                }
            }.count, NX.warning)
        default: return nil
        }
    }

    private var search: some View {
        Button { router.showPalette = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium))
                Text(L("Search or run")).font(NX.Font.callout)
                Spacer(minLength: 0)
                Text("⌘K").font(NX.Font.caption)
            }
            .foregroundStyle(NX.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(NX.track, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .accessibilityLabel(L("Command palette (⌘K)"))
    }

    private var footer: some View {
        let simulated = container.mode == .simulation
        return Button { router.open(.settings) } label: {
            HStack(spacing: 7) {
                BrandMark(size: 16)
                Text(simulated ? L("Simulation Mode") : L("Live Mode")).font(NX.Font.caption).foregroundStyle(simulated ? NX.simulated : NX.textSecondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .help((simulated ? L("Fictional data · no external access") : L("Real data · user-enabled sources")) + "\n" + L("Change mode in Settings › General"))
    }
}

/// The NEXUS mark: a hexagonal constellation of linked nodes.
struct BrandMark: View {
    var size: CGFloat

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let rect = CGRect(x: 0, y: 0, width: s, height: s)
            ctx.fill(Path(roundedRect: rect, cornerRadius: s * 0.24), with: .linearGradient(
                Gradient(colors: [Color(hex: 0x1A1D3A), Color(hex: 0x0B0C18)]), startPoint: .zero, endPoint: CGPoint(x: s, y: s)))
            let c = CGPoint(x: s / 2, y: s / 2)
            let r = s * 0.30
            var pts: [CGPoint] = []
            for i in 0..<6 {
                let a = Double(i) * .pi / 3 - .pi / 2
                pts.append(CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)))
            }
            var lines = Path()
            for p in pts { lines.move(to: c); lines.addLine(to: p) }
            lines.move(to: pts[0]); for p in pts.dropFirst() { lines.addLine(to: p) }; lines.closeSubpath()
            ctx.stroke(lines, with: .color(Color(hex: 0x8291FF).opacity(0.55)), lineWidth: max(0.8, s * 0.035))
            for (i, p) in pts.enumerated() {
                let d = s * 0.09
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)),
                         with: .color(i % 2 == 0 ? Color(hex: 0x9AA6FF) : Color(hex: 0x3FD8C2)))
            }
            let cd = s * 0.16
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - cd / 2, y: c.y - cd / 2, width: cd, height: cd)), with: .color(.white))
            ctx.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: s * 0.24), with: .color(.white.opacity(0.16)), lineWidth: 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
