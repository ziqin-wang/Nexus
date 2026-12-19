import SwiftUI
import NexusCore

enum TopologySelection: Equatable {
    case node(UUID)
    case edge(UUID)
}

struct TopologyEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Binding var selection: TopologySelection?
    var onEditNode: (TopologyNode) -> Void
    var onAddCheck: (ProbeScope) -> Void
    var onEditProbe: (ProbeConfig) -> Void

    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var panStart: CGSize?
    @State private var zoomStart: CGFloat?
    @State private var dragStart: [UUID: TopologyPoint] = [:]
    @State private var connectMode = false
    @State private var connectSource: UUID?
    @State private var didFit = false
    @State private var showLegend = true

    static let nodeSize = CGSize(width: 156, height: 56)

    private var store: NetworkStore { container.workspace.network }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    background(size: geo.size)
                    edgesLayer
                    ForEach(store.topology.nodes) { node in
                        nodeView(node)
                            .position(viewPoint(node.position))
                    }
                    overlayControls(size: geo.size)
                }
                .clipped()
                .contentShape(Rectangle())
                .gesture(panGesture)
                .simultaneousGesture(zoomGesture)
                .onAppear { if !didFit { fit(size: geo.size); didFit = true } }
                .onChange(of: router.selectedNode) { _, id in
                    if let id { selection = .node(id) }
                }
            }
            if let selection {
                Divider()
                TopologyInspector(selection: selection, onClose: { self.selection = nil }, onEditNode: onEditNode,
                                  onAddCheck: onAddCheck, onEditProbe: onEditProbe)
                    .frame(width: 320)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeOut(duration: 0.18), value: selection == nil)
        .onAppear { if let id = router.selectedNode { selection = .node(id) } }
    }

    // MARK: Geometry

    private func viewPoint(_ p: TopologyPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.width, y: p.y * scale + offset.height)
    }

    private func fit(size: CGSize) {
        guard let b = TopologyLayout.bounds(store.topology.nodes), size.width > 0 else {
            offset = CGSize(width: size.width / 2, height: size.height / 2)
            return
        }
        let w = max(1, b.maxX - b.minX + Self.nodeSize.width + 120)
        let h = max(1, b.maxY - b.minY + Self.nodeSize.height + 140)
        scale = min(1.4, max(0.35, min(size.width / w, size.height / h)))
        let cx = (b.minX + b.maxX) / 2, cy = (b.minY + b.maxY) / 2
        offset = CGSize(width: size.width / 2 - cx * scale, height: size.height / 2 - cy * scale)
    }

    private func zoom(by factor: CGFloat, size: CGSize) {
        let new = min(2.5, max(0.3, scale * factor))
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let wx = (center.x - offset.width) / scale, wy = (center.y - offset.height) / scale
        scale = new
        offset = CGSize(width: center.x - wx * new, height: center.y - wy * new)
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                if panStart == nil { panStart = offset }
                offset = CGSize(width: (panStart?.width ?? 0) + v.translation.width, height: (panStart?.height ?? 0) + v.translation.height)
            }
            .onEnded { _ in panStart = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if zoomStart == nil { zoomStart = scale }
                scale = min(2.5, max(0.3, (zoomStart ?? 1) * v.magnification))
            }
            .onEnded { _ in zoomStart = nil }
    }

    // MARK: Layers

    private func background(size: CGSize) -> some View {
        Canvas { ctx, sz in
            let step = 24 * scale
            guard step > 6 else { return }
            let ox = offset.width.truncatingRemainder(dividingBy: step)
            let oy = offset.height.truncatingRemainder(dividingBy: step)
            var path = Path()
            var x = ox
            while x < sz.width {
                var y = oy
                while y < sz.height {
                    path.addEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
                    y += step
                }
                x += step
            }
            ctx.fill(path, with: .color(NX.hairlineStrong))
        }
        .background(NX.canvas)
        .onTapGesture(coordinateSpace: .local) { location in
            if let edge = hitEdge(at: location) {
                selection = .edge(edge.id)
            } else {
                selection = nil
                connectSource = nil
            }
        }
    }

    private func hitEdge(at p: CGPoint) -> TopologyEdge? {
        let nodes = Dictionary(uniqueKeysWithValues: store.topology.nodes.map { ($0.id, viewPoint($0.position)) })
        var best: (TopologyEdge, CGFloat)?
        for e in store.topology.edges {
            guard let a = nodes[e.from], let b = nodes[e.to] else { continue }
            let d = distance(p, a, b)
            if d < 8, d < (best?.1 ?? .infinity) { best = (e, d) }
        }
        return best?.0
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private var edgesLayer: some View {
        let nodes = Dictionary(uniqueKeysWithValues: store.topology.nodes.map { ($0.id, $0) })
        let statuses = Dictionary(uniqueKeysWithValues: store.topology.edges.map { ($0.id, store.edgeStatus($0)) })
        let selectedEdge: UUID? = { if case .edge(let id) = selection { return id }; return nil }()
        let half = CGSize(width: Self.nodeSize.width * scale / 2 + 4, height: Self.nodeSize.height * scale / 2 + 4)
        return ZStack {
            Canvas { ctx, _ in
                for e in store.topology.edges {
                    guard let a = nodes[e.from], let b = nodes[e.to], let st = statuses[e.id] else { continue }
                    let p1 = viewPoint(a.position), p2 = viewPoint(b.position)
                    let start = clip(from: p2, to: p1, half: half)
                    let end = clip(from: p1, to: p2, half: half)
                    let style = EdgeStyle(status: st)
                    var path = Path()
                    path.move(to: start)
                    path.addLine(to: end)
                    let selected = selectedEdge == e.id
                    if selected {
                        ctx.stroke(path, with: .color(NX.accent.opacity(0.25)), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    }
                    ctx.stroke(path, with: .color(style.color), style: StrokeStyle(lineWidth: style.width * max(0.8, scale), lineCap: .round, dash: style.dash.map { $0 * max(0.8, scale) }))
                    if e.isDirected {
                        let angle = atan2(end.y - start.y, end.x - start.x)
                        let len: CGFloat = 9 * max(0.8, scale)
                        var arrow = Path()
                        arrow.move(to: end)
                        arrow.addLine(to: CGPoint(x: end.x - len * cos(angle - .pi / 7), y: end.y - len * sin(angle - .pi / 7)))
                        arrow.addLine(to: CGPoint(x: end.x - len * cos(angle + .pi / 7), y: end.y - len * sin(angle + .pi / 7)))
                        arrow.closeSubpath()
                        ctx.fill(arrow, with: .color(style.color))
                    }
                }
            }
            .allowsHitTesting(false)
            ForEach(store.topology.edges) { e in
                if let a = nodes[e.from], let b = nodes[e.to], let st = statuses[e.id] {
                    let p1 = viewPoint(a.position), p2 = viewPoint(b.position)
                    edgeLabel(e, status: st)
                        .position(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
                        .onTapGesture { selection = .edge(e.id) }
                }
            }
        }
    }

    private func edgeLabel(_ e: TopologyEdge, status: EdgeStatus) -> some View {
        HStack(spacing: 3) {
            Image(systemName: status.verification.symbol).font(.system(size: 8, weight: .bold))
                .foregroundStyle(status.verification.isVerified ? NX.good : NX.textTertiary)
            if !e.label.isEmpty { Text(e.label).font(.system(size: 9.5, weight: .medium)).foregroundStyle(NX.textSecondary) }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(NX.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(NX.hairline))
        .scaleEffect(max(0.75, min(1.1, scale)))
        .help(status.verification.title)
    }

    /// Point where the segment from `a` towards `b` crosses `b`'s node rectangle.
    private func clip(from a: CGPoint, to b: CGPoint, half: CGSize) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        guard dx != 0 || dy != 0 else { return b }
        let tx = dx != 0 ? half.width / abs(dx) : .infinity
        let ty = dy != 0 ? half.height / abs(dy) : .infinity
        let t = min(1, min(tx, ty))
        return CGPoint(x: b.x - dx * t, y: b.y - dy * t)
    }

    // MARK: Nodes

    private func nodeView(_ node: TopologyNode) -> some View {
        let status = store.nodeStatus(node.id)
        let selected = selection == .node(node.id)
        let isSource = connectSource == node.id
        return HStack(spacing: 8) {
            IconTile(symbol: node.symbol, color: NX.tint(node.tint), size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(node.kind.title).font(.system(size: 10)).foregroundStyle(NX.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                Image(systemName: status.reachability.tone.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(status.reachability.tone.color)
                    .help(L("Reachability: %@", status.reachability.title))
                if case .abnormal = status.service {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(NX.critical).help(L("Service abnormal"))
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(width: Self.nodeSize.width, height: Self.nodeSize.height)
        .background(NX.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(isSource ? NX.warning : (selected ? NX.accent : NX.hairlineStrong), lineWidth: selected || isSource ? 2 : 1))
        .shadow(color: .black.opacity(0.08), radius: selected ? 8 : 3, y: 2)
        .scaleEffect(scale)
        .frame(width: Self.nodeSize.width * scale, height: Self.nodeSize.height * scale)
        .contentShape(Rectangle())
        .onTapGesture { tapNode(node.id) }
        .gesture(nodeDrag(node))
        .contextMenu {
            Button(L("Edit Node…")) { onEditNode(node) }
            Button(L("Add Check…")) { onAddCheck(.node(node.id)) }
            Button(L("Connect From Here")) { connectMode = true; connectSource = node.id }
            Divider()
            Button(L("Delete Node"), role: .destructive) { store.deleteNode(node.id); selection = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(node.name), \(node.kind.title), \(status.reachability.title)")
        .accessibilityAddTraits(.isButton)
    }

    private func tapNode(_ id: UUID) {
        if connectMode {
            if let src = connectSource, src != id {
                store.connect(src, id)
                connectSource = nil
            } else {
                connectSource = id
            }
        } else {
            selection = .node(id)
        }
    }

    private func nodeDrag(_ node: TopologyNode) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let start = dragStart[node.id] ?? node.position
                dragStart[node.id] = start
                store.moveNode(node.id, to: TopologyPoint(x: start.x + v.translation.width / scale, y: start.y + v.translation.height / scale))
            }
            .onEnded { _ in
                dragStart[node.id] = nil
                store.commitMoves()
            }
    }

    // MARK: Overlay controls

    private func overlayControls(size: CGSize) -> some View {
        VStack {
            HStack {
                if connectMode {
                    HStack(spacing: 8) {
                        Image(systemName: "link").foregroundStyle(NX.warning)
                        Text(connectSource == nil ? L("Click a source node, then a target node.") : L("Now click the target node.")).font(NX.Font.callout)
                        Button(L("Done")) { connectMode = false; connectSource = nil }.controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(NX.hairline))
                }
                Spacer()
            }
            .padding(12)
            Spacer()
            HStack(alignment: .bottom) {
                HStack(spacing: 2) {
                    controlButton("minus.magnifyingglass", L("Zoom out")) { zoom(by: 1 / 1.2, size: size) }
                    Text("\(Int(scale * 100))%").font(NX.Font.caption).monospacedDigit().frame(width: 40)
                    controlButton("plus.magnifyingglass", L("Zoom in")) { zoom(by: 1.2, size: size) }
                    Divider().frame(height: 16)
                    controlButton("arrow.up.left.and.down.right.magnifyingglass", L("Zoom to fit")) { withAnimation(.smooth) { fit(size: size) } }
                    controlButton("wand.and.stars", L("Auto layout")) { withAnimation(.smooth) { store.autoLayout(); fit(size: size) } }
                    controlButton(connectMode ? "link.circle.fill" : "link", L("Connect nodes")) { connectMode.toggle(); connectSource = nil }
                    controlButton("info.circle", L("Legend")) { showLegend.toggle() }
                }
                .padding(4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(NX.hairline))
                Spacer()
                if showLegend { legend.fixedSize() }
            }
            .padding(12)
        }
    }

    private func controlButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 26, height: 24)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("LINKS")).font(.system(size: 9, weight: .bold)).tracking(0.5).foregroundStyle(NX.textTertiary)
            legendRow(EdgeStyle.verified, L("Path verified by evidence"))
            legendRow(EdgeStyle.unverifiedOK, L("End-to-end OK, path unverified"))
            legendRow(EdgeStyle.configured, L("Configured only (no evidence)"))
            legendRow(EdgeStyle.failing, L("End-to-end failing"))
            legendRow(EdgeStyle.pausedStyle, L("Paused"))
            Divider()
            HStack(spacing: 10) {
                ForEach([Tone.good, .critical, .neutral, .paused], id: \.symbol) { t in
                    HStack(spacing: 3) {
                        Image(systemName: t.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(t.color)
                        Text(t == .good ? L("Online") : t == .critical ? L("Unreachable") : t == .neutral ? L("Unknown") : L("Paused")).font(.system(size: 10)).foregroundStyle(NX.textSecondary)
                    }
                }
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(NX.hairline))
    }

    private func legendRow(_ style: EdgeStyle, _ label: String) -> some View {
        HStack(spacing: 6) {
            Canvas { ctx, size in
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height / 2))
                p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                ctx.stroke(p, with: .color(style.color), style: StrokeStyle(lineWidth: style.width, lineCap: .round, dash: style.dash))
            }
            .frame(width: 26, height: 6)
            Text(label).font(.system(size: 10)).foregroundStyle(NX.textSecondary)
        }
    }
}

struct EdgeStyle {
    var color: Color
    var width: CGFloat
    var dash: [CGFloat]

    static let verified = EdgeStyle(color: NX.good, width: 2.5, dash: [])
    static let unverifiedOK = EdgeStyle(color: NX.series(0), width: 2, dash: [6, 4])
    static let configured = EdgeStyle(color: NX.unknown, width: 1.6, dash: [3, 4])
    static let failing = EdgeStyle(color: NX.critical, width: 2.2, dash: [6, 4])
    static let pausedStyle = EdgeStyle(color: NX.paused, width: 1.5, dash: [1, 4])

    init(color: Color, width: CGFloat, dash: [CGFloat]) {
        self.color = color
        self.width = width
        self.dash = dash
    }

    init(status: EdgeStatus) {
        switch (status.verification, status.endToEnd) {
        case (.paused, _), (_, .paused): self = .pausedStyle
        case (.verified, _): self = .verified
        case (_, .failed): self = .failing
        case (_, .succeeded): self = .unverifiedOK
        default: self = .configured
        }
    }
}

// MARK: - Inspector

struct TopologyInspector: View {
    var selection: TopologySelection
    var onClose: () -> Void
    var onEditNode: (TopologyNode) -> Void
    var onAddCheck: (ProbeScope) -> Void
    var onEditProbe: (ProbeConfig) -> Void
    @Environment(AppContainer.self) private var container

    private var store: NetworkStore { container.workspace.network }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                switch selection {
                case .node(let id):
                    if let node = store.topology.node(id) { nodeInspector(node) }
                case .edge(let id):
                    if let edge = store.topology.edges.first(where: { $0.id == id }) { edgeInspector(edge) }
                }
            }
            .padding(NX.Space.l)
        }
        .background(NX.surface)
    }

    private func closeRow(_ title: String) -> some View {
        HStack {
            Text(title).font(NX.Font.micro).tracking(0.5).foregroundStyle(NX.textTertiary)
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.borderless).help(L("Close inspector"))
        }
    }

    private func nodeInspector(_ node: TopologyNode) -> some View {
        let status = store.nodeStatus(node.id)
        let checks = store.probes(forNode: node.id)
        return VStack(alignment: .leading, spacing: NX.Space.m) {
            closeRow(L("NODE"))
            HStack(spacing: 10) {
                IconTile(symbol: node.symbol, color: NX.tint(node.tint), size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).font(NX.Font.sectionTitle)
                    Text([node.kind.title, node.zone].filter { !$0.isEmpty }.joined(separator: " · ")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
            }
            if !node.notes.isEmpty { Text(node.notes).font(NX.Font.callout).foregroundStyle(NX.textSecondary) }
            SemanticStatusRow(label: L("Reachability"), tone: status.reachability.tone, title: status.reachability.title, detail: status.reachability.detail())
            SemanticStatusRow(label: L("Service"), tone: status.service.tone, title: status.service.title, detail: status.service.detail())
            Text(L("Checks on this node")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).padding(.top, 4)
            if checks.isEmpty {
                Text(L("No checks yet. Without a check, this node's status stays unknown.")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            ForEach(checks) { p in ProbeMiniRow(probe: p).onTapGesture { onEditProbe(p) } }
            HStack {
                Button(L("Add Check…")) { onAddCheck(.node(node.id)) }
                Button(L("Edit…")) { onEditNode(node) }
                Spacer()
                Button(role: .destructive) { store.deleteNode(node.id); onClose() } label: { Image(systemName: "trash") }.help(L("Delete node"))
            }
            .controlSize(.small)
        }
    }

    private func edgeInspector(_ edge: TopologyEdge) -> some View {
        let status = store.edgeStatus(edge)
        let covering = NetworkStatusEvaluator.probesCovering(edge: edge, probes: store.probes)
        let from = store.topology.node(edge.from)?.name ?? "?"
        let to = store.topology.node(edge.to)?.name ?? "?"
        return VStack(alignment: .leading, spacing: NX.Space.m) {
            closeRow(L("LINK"))
            HStack(spacing: 6) {
                Text(from).font(NX.Font.sectionTitle)
                Image(systemName: edge.isDirected ? "arrow.right" : "arrow.left.and.right").foregroundStyle(NX.textSecondary)
                Text(to).font(NX.Font.sectionTitle)
            }
            TextField(L("Label"), text: Binding(get: { edge.label }, set: { var e = edge; e.label = String($0.prefix(30)); store.updateEdge(e) }))
                .textFieldStyle(.roundedBorder)
            Toggle(L("Directed"), isOn: Binding(get: { edge.isDirected }, set: { var e = edge; e.isDirected = $0; store.updateEdge(e) }))
                .toggleStyle(.switch).controlSize(.small)
            SemanticStatusRow(label: L("End-to-end"), tone: status.endToEnd.tone, title: status.endToEnd.title, detail: status.endToEnd.detail())
            SemanticStatusRow(label: L("Path verification"), tone: status.verification.tone, title: status.verification.title,
                              detail: status.verification.detail(), symbol: status.verification.symbol)
            Text(L("A link you draw records how you believe traffic flows. NEXUS shows it as verified only when an end-to-end check marked as path evidence passes with a matching baseline."))
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
            Text(L("Covering end-to-end checks")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).padding(.top, 4)
            if covering.isEmpty { Text(L("None")).font(NX.Font.caption).foregroundStyle(NX.textTertiary) }
            ForEach(covering) { p in ProbeMiniRow(probe: p).onTapGesture { onEditProbe(p) } }
            HStack {
                Button(L("Add End-to-End Check…")) { onAddCheck(.path([edge.from, edge.to])) }
                Spacer()
                Button(role: .destructive) { store.deleteEdge(edge.id); onClose() } label: { Image(systemName: "trash") }.help(L("Delete link"))
            }
            .controlSize(.small)
        }
    }
}

struct ProbeMiniRow: View {
    var probe: ProbeConfig
    @Environment(AppContainer.self) private var container

    var body: some View {
        let store = container.workspace.network
        let health = store.health(probe)
        let last = store.results[probe.id]?.last
        HStack(spacing: 8) {
            Image(systemName: probe.kind.symbol).frame(width: 16).foregroundStyle(NX.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(probe.name).font(NX.Font.callout).lineLimit(1)
                Text("\(probe.role.title) · \(last.map { "\(NXFormat.milliseconds($0.latencyMs)) · \(NXFormat.relative($0.timestamp))" } ?? L("no result"))")
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            }
            Spacer()
            StatusPill(tone: health.tone, text: health.title, compact: true)
        }
        .padding(8)
        .background(NX.track.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }
}
