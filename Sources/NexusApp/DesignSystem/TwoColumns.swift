import SwiftUI

/// Marks a part of `TwoColumns` that takes the whole width.
struct FullWidth: LayoutValueKey {
    static let defaultValue = false
}

/// Parts of a page side by side, below each other in a narrow window. The two of a row start on one line;
/// what takes the whole width stands between rows.
struct TwoColumns: Layout {
    var spacing: CGFloat = 48
    var lineSpacing: CGFloat = 30

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    static func columns(for width: CGFloat) -> Int { width >= 700 ? 2 : 1 }

    private func rows(_ width: CGFloat, _ views: Subviews) -> [Row] {
        let columns = Self.columns(for: width), column = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var rows = [Row]()
        for i in views.indices {
            let whole = views[i][FullWidth.self]
            if let last = rows.last, !whole, last.width == column, last.items.count < columns {
                rows[rows.count - 1].items.append(i)
            } else {
                rows.append(Row(items: [i], width: whole ? width : column))
            }
            let height = views[i].sizeThatFits(ProposedViewSize(width: rows[rows.count - 1].width, height: nil)).height
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, height)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 1_000
        let rows = rows(width, subviews)
        return CGSize(width: width, height: rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            for (column, i) in row.items.enumerated() {
                subviews[i].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (row.width + spacing), y: y), proposal: ProposedViewSize(width: row.width, height: nil))
            }
            y += row.height + lineSpacing
        }
    }
}
