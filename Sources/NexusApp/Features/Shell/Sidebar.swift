import SwiftUI
import NexusCore

struct Sidebar: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private let sections: [(String, [AppModule])] = [
        ("", [.dashboard]),
        ("Monitor", [.localMonitor, .servers, .network]),
        ("Operate", [.ssh, .research]),
        ("Track", [.aiUsage, .subscriptions]),
        ("System", [.notifications, .settings]),
    ]

    var body: some View {
        @Bindable var router = router
        List(selection: Binding(get: { router.module }, set: { if let m = $0 { router.module = m } })) {
            ForEach(sections, id: \.0) { section in
                Section(L(section.0)) {
                    ForEach(section.1.filter { container.settings.isEnabled($0) || !$0.canDisable }) { module in
                        row(module)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { brand }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private func row(_ module: AppModule) -> some View {
        Label {
            HStack {
                Text(module.title)
                Spacer()
                if let badge = badge(for: module) {
                    Text(badge.count.map { "\($0)" } ?? "!")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(badge.tone == .neutral ? NX.textSecondary : .white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(badge.tone == .neutral ? NX.track : badge.tone.color, in: Capsule())
                        .accessibilityLabel(badge.count.map { L("%@ items need attention", $0) } ?? L("Needs attention"))
                }
            }
        } icon: {
            Image(systemName: module.symbol)
        }
        .tag(module)
        .help("\(module.title) (\(shortcut(module)))")
    }

    private func shortcut(_ m: AppModule) -> String {
        guard let i = AppModule.allCases.firstIndex(of: m), i < 9 else { return "⌘," }
        return "⌘\(i + 1)"
    }

    /// A count, or nil for a single "!" (the network has a problem right now).
    private func badge(for module: AppModule) -> (count: Int?, tone: Tone)? {
        let w = container.workspace
        switch module {
        case .servers:
            let n = w.servers.offlineCount
            return n > 0 ? (n, .critical) : nil
        case .network:
            guard w.network.isRunning else { return nil }
            return w.network.glance(now: .now).verdict.level == .problem ? (nil, .warning) : nil
        case .notifications:
            let n = w.events.unreadCount
            return n > 0 ? (n, .neutral) : nil
        case .research:
            let n = w.research.running.count
            return n > 0 ? (n, .neutral) : nil
        default:
            return nil
        }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            BrandMark(size: 22)
            Text(L("NEXUS")).font(.system(size: 13, weight: .bold)).tracking(1.6)
            Spacer()
            Menu {
                ForEach(AppLanguage.allCases) { lang in
                    Button {
                        LanguageSwitcher.apply(lang, container: container)
                    } label: {
                        if lang == container.settings.language { Label(lang.nativeName, systemImage: "checkmark") } else { Text(lang.nativeName) }
                    }
                }
            } label: {
                Text(container.settings.language == .english ? "EN" : "中")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 18)
                    .background(NX.track, in: RoundedRectangle(cornerRadius: 5))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Language"))
            .accessibilityLabel(L("Language"))
            Button { router.showPalette = true } label: {
                Image(systemName: "command").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help(L("Command palette (⌘K)"))
            .accessibilityLabel(L("Command palette (⌘K)"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var footer: some View {
        Button { router.open(.settings) } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(container.mode == .simulation ? NX.simulated : NX.good)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 0) {
                    Text(container.mode == .simulation ? L("Simulation Mode") : L("Live Mode")).font(NX.Font.captionMedium)
                    Text(container.mode == .simulation ? L("Fictional data · no external access") : L("Real data · user-enabled sources"))
                        .font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                }
                Spacer()
            }
            .padding(10)
            .background(NX.track, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(12)
        .help(L("Change mode in Settings › General"))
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
