import Foundation

/// Layered auto-layout: nodes are placed in columns by longest path from the sources,
/// then ordered within a column by the barycentre of their predecessors to reduce crossings.
public enum TopologyLayout {
    public static let columnSpacing = 240.0
    public static let rowSpacing = 130.0

    public static func layers(nodes: [TopologyNode], edges: [TopologyEdge]) -> [UUID: Int] {
        let ids = Set(nodes.map(\.id))
        var incoming: [UUID: [UUID]] = [:]
        var outgoing: [UUID: [UUID]] = [:]
        for e in edges where ids.contains(e.from) && ids.contains(e.to) && e.from != e.to {
            outgoing[e.from, default: []].append(e.to)
            incoming[e.to, default: []].append(e.from)
        }
        // Kahn's algorithm; nodes left over belong to cycles and are appended afterwards.
        var indegree = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, incoming[$0.id]?.count ?? 0) })
        var queue = nodes.filter { indegree[$0.id] == 0 }.map(\.id)
        var layer: [UUID: Int] = Dictionary(uniqueKeysWithValues: queue.map { ($0, 0) })
        var visited = Set<UUID>()
        while !queue.isEmpty {
            let n = queue.removeFirst()
            visited.insert(n)
            for m in outgoing[n] ?? [] {
                layer[m] = max(layer[m] ?? 0, (layer[n] ?? 0) + 1)
                indegree[m, default: 0] -= 1
                if indegree[m] == 0 { queue.append(m) }
            }
        }
        for n in nodes where !visited.contains(n.id) {
            let preds = (incoming[n.id] ?? []).compactMap { visited.contains($0) ? layer[$0] : nil }
            layer[n.id] = (preds.max() ?? -1) + 1
        }
        return layer
    }

    public static func apply(to doc: TopologyDocument) -> TopologyDocument {
        var doc = doc
        guard !doc.nodes.isEmpty else { return doc }
        let layer = layers(nodes: doc.nodes, edges: doc.edges)
        let maxLayer = layer.values.max() ?? 0
        var columns: [[UUID]] = Array(repeating: [], count: maxLayer + 1)
        for n in doc.nodes { columns[layer[n.id] ?? 0].append(n.id) }

        var rowIndex: [UUID: Double] = [:]
        for (c, column) in columns.enumerated() {
            let ordered: [UUID]
            if c == 0 {
                ordered = column
            } else {
                ordered = column.sorted { a, b in
                    barycentre(a, edges: doc.edges, rows: rowIndex) < barycentre(b, edges: doc.edges, rows: rowIndex)
                }
            }
            for (i, id) in ordered.enumerated() { rowIndex[id] = Double(i) }
            columns[c] = ordered
        }

        let tallest = Double(columns.map(\.count).max() ?? 1)
        for i in doc.nodes.indices {
            let id = doc.nodes[i].id
            let c = layer[id] ?? 0
            let count = Double(columns[c].count)
            let offset = (tallest - count) / 2
            doc.nodes[i].position = TopologyPoint(x: Double(c) * columnSpacing, y: ((rowIndex[id] ?? 0) + offset) * rowSpacing)
        }
        return doc
    }

    static func barycentre(_ id: UUID, edges: [TopologyEdge], rows: [UUID: Double]) -> Double {
        let preds = edges.filter { $0.to == id }.compactMap { rows[$0.from] }
        guard !preds.isEmpty else { return .greatestFiniteMagnitude / 2 }
        return preds.reduce(0, +) / Double(preds.count)
    }

    /// Bounding box of node centres, used for zoom-to-fit.
    public static func bounds(_ nodes: [TopologyNode]) -> (minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        guard let first = nodes.first else { return nil }
        var b = (first.position.x, first.position.y, first.position.x, first.position.y)
        for n in nodes {
            b.0 = min(b.0, n.position.x); b.1 = min(b.1, n.position.y)
            b.2 = max(b.2, n.position.x); b.3 = max(b.3, n.position.y)
        }
        return b
    }
}
