import SwiftUI

struct DashboardSpan: LayoutValueKey {
    static let defaultValue = 1
}

/// Row-packing grid: 4 columns on wide windows, 2 on medium, 1 on narrow. Items in a row share
/// the row's height so cards align without ragged bottoms.
struct DashboardGrid: Layout {
    var spacing: CGFloat = 16

    struct Placement {
        var index: Int
        var x: CGFloat
        var width: CGFloat
    }

    struct Row {
        var items: [Placement] = []
        var height: CGFloat = 0
    }

    static func columns(for width: CGFloat) -> Int {
        width >= 1_440 ? 4 : (width >= 700 ? 2 : 1)
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        let cols = Self.columns(for: width)
        let colWidth = (width - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        var rows: [Row] = []
        var current = Row()
        var used = 0
        for (i, sv) in subviews.enumerated() {
            // Two columns: every card takes one, so wide windows never stretch a few figures across the page.
            let span = cols < 4 ? 1 : min(cols, max(1, sv[DashboardSpan.self]))
            if used + span > cols {
                rows.append(current)
                current = Row()
                used = 0
            }
            let w = colWidth * CGFloat(span) + spacing * CGFloat(span - 1)
            let x = CGFloat(used) * (colWidth + spacing)
            let h = sv.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            current.items.append(Placement(index: i, x: x, width: w))
            current.height = max(current.height, h)
            used += span
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 1_000
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            for p in row.items {
                subviews[p.index].place(at: CGPoint(x: bounds.minX + p.x, y: y), anchor: .topLeading,
                                        proposal: ProposedViewSize(width: p.width, height: row.height))
            }
            y += row.height + spacing
        }
    }
}
