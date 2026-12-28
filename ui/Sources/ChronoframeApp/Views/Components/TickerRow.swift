import SwiftUI

/// A row of live metric figures: each metric is a tile with a large
/// `TypeStyle.metric` value and an uppercase eyebrow label — used at the Run
/// hero where the numbers carry the weight of the moment.
/// Monospaced digits so numbers don't shimmy while updating.
struct TickerRow: View {
    struct Entry: Identifiable {
        let id: String
        let value: String
        let label: String
    }

    let entries: [Entry]

    var body: some View {
        FlowLayout(horizontalSpacing: DesignTokens.Spacing.lg, verticalSpacing: DesignTokens.Spacing.md) {
            ForEach(entries) { entry in
                tileView(entry)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.ColorSystem.utilityBand)
    }

    private func tileView(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.value)
                .scaledFont(.metric)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
            Text(LocalizedStringKey(entry.label))
                .textCase(.uppercase)
                .scaledFont(.label)
                .tracking(0.8)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
        }
        .frame(minWidth: DesignTokens.Layout.narrowMetricMinWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Minimal flow layout for the wrapping ticker tiles — SwiftUI's `Layout`
/// protocol requires iOS 16/macOS 13, which matches our deployment minimum.
private struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rows: [[CGSize]] = [[]]
        var currentRowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let needsBreak = currentRowWidth + size.width > maxWidth && !rows[rows.count - 1].isEmpty
            if needsBreak {
                totalHeight += rowHeight + verticalSpacing
                rows.append([])
                currentRowWidth = 0
                rowHeight = 0
            }
            rows[rows.count - 1].append(size)
            currentRowWidth += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        totalHeight += rowHeight
        var maxRowWidth: CGFloat = 0
        for row in rows {
            var rowWidth: CGFloat = 0
            for size in row {
                rowWidth += size.width
            }
            let gaps = CGFloat(max(row.count - 1, 0))
            rowWidth += horizontalSpacing * gaps
            if rowWidth > maxRowWidth { maxRowWidth = rowWidth }
        }
        let width = proposal.width ?? maxRowWidth
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x != bounds.minX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
