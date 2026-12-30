import AppKit
import MusterCore
import SwiftUI

struct TableBlock: View, Equatable {
    let header: [String]
    let rows: [[String]]
    let style: String
    let inline: @MainActor (String) -> AttributedString
    @State private var order = TableOrder()

    nonisolated static func == (lhs: TableBlock, rhs: TableBlock) -> Bool {
        lhs.header == rhs.header && lhs.rows == rhs.rows && lhs.style == rhs.style
    }

    var body: some View {
        let sorted = order.indices(rows).map { rows[$0] }
        VStack(spacing: 0) {
            TableGrid(header: header, rows: rows, inline: inline, order: $order)
            Divider()
            HStack(spacing: 2) {
                Text(TableReader.count(rows.count)).font(Theme.caption).foregroundStyle(Theme.secondary).monospacedDigit()
                Spacer(minLength: 8)
                TableExportMenu(title: "Table", header: header, rows: sorted, compact: true)
                TableExpandButton(title: "Table", header: header, rows: rows, order: $order, inline: inline)
            }
            .padding(.leading, Theme.Table.inset).padding(.trailing, 5)
            .frame(height: Theme.Table.footer)
            .textSelection(.disabled)
        }
        .renderPanel()
    }
}

/// The cells. Columns wrap to fit the width they are given; only a table with more columns than
/// can be read at that width scrolls sideways.
///
/// Which of the two it is comes from its text, measured here, and not from `ViewThatFits`: that one
/// built every cell again each time the window laid out, so typing in a chat with a table cost ten
/// times what it does in any other.
struct TableGrid: View {
    let header: [String]
    let rows: [[String]]
    let inline: @MainActor (String) -> AttributedString
    @Binding var order: TableOrder
    @State private var width: CGFloat = Theme.cardWidth

    var body: some View {
        let needed = TableColumns.narrowest(
            header.indices.map { column in
                Double(([header[column]] + rows.compactMap { $0.indices.contains(column) ? $0[column] : nil })
                    .map { TableMeasure.width(inline($0)) }.max() ?? 0) + Theme.Table.inset * 2
            },
            floor: Theme.Table.narrowestColumn
        ).reduce(0, +)
        Group {
            if needed > width {
                ScrollView(.horizontal) { cells(scrolls: true) }
            } else {
                cells(scrolls: false)
            }
        }
        .font(Theme.Table.cell)
        .lineSpacing(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width = $0 }
    }

    private func cells(scrolls: Bool) -> some View {
        let kinds = TableColumnKind.of(header: header, rows: rows)
        return TableLayout(columns: header.count, scrolls: scrolls) {
            ForEach(header.indices, id: \.self) { column in
                TableHeaderCell(title: inline(header[column]), kind: kinds[column], column: column,
                                isLast: column == header.count - 1, order: $order)
            }
            ForEach(order.indices(rows), id: \.self) { row in
                ForEach(header.indices, id: \.self) { column in
                    TableCell(text: rows[row].indices.contains(column) ? rows[row][column] : "", kind: kinds[column], inline: inline)
                        .padding(.horizontal, Theme.Table.inset).padding(.vertical, Theme.Table.rowPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: kinds[column] == .number ? .topTrailing : .topLeading)
                        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
                }
            }
        }
    }
}

/// How wide a text runs on one line, close enough to tell what fits: code is a little wider.
@MainActor
enum TableMeasure {
    static func width(_ text: AttributedString) -> CGFloat {
        let plain = String(text.characters)
        return ((plain as NSString).size(withAttributes: [.font: Theme.Table.measure]).width * 1.04).rounded(.up) + 2
    }
}

/// How a column reads: words, figures lined up on the right, or states with their color.
enum TableColumnKind {
    case words, number, status

    static func of(header: [String], rows: [[String]]) -> [TableColumnKind] {
        header.indices.map { column in
            let cells = rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
            if cells.contains(where: { $0.contains(where: \.isNumber) }),
               cells.allSatisfy({ $0.allSatisfy { $0.isNumber || " .,€$%£-+–—".contains($0) } }) { return .number }
            return TableStatus.isColumn(cells) ? .status : .words
        }
    }
}

struct TableCell: View {
    let text: String
    let kind: TableColumnKind
    let inline: @MainActor (String) -> AttributedString

    var body: some View {
        if kind == .status, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            let color = tint
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 5, height: 5)
                Text(inline(text)).font(Theme.chip).lineLimit(1)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .frame(height: Theme.Table.pill)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize()
        } else {
            MentionText(inline(text))
                .foregroundStyle(Theme.text).monospacedDigit()
                .multilineTextAlignment(kind == .number ? .trailing : .leading)
        }
    }

    private var tint: Color {
        switch TableStatus.of(text) {
        case .good: Theme.tint(.sage)
        case .waiting: Theme.tint(.amber)
        case .bad: Theme.danger
        case .neutral: Theme.secondary
        }
    }
}

/// A column's name, which sorts by it. The arrow shows on the sorted column and under the pointer,
/// in room it always keeps, so nothing moves.
struct TableHeaderCell: View {
    let title: AttributedString
    let kind: TableColumnKind
    let column: Int
    let isLast: Bool
    @Binding var order: TableOrder
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = order.column == column
        let arrow = Image(systemName: selected && order.descending ? "arrow.down" : "arrow.up")
            .font(Theme.Glyph.menuChevron)
            .foregroundStyle(selected ? Theme.text : Theme.tertiary)
            .opacity(selected || hovered ? 1 : 0)
        Button {
            withAnimation(reduceMotion ? nil : Theme.Render.transition) { order.cycle(column) }
        } label: {
            HStack(spacing: 4) {
                if kind == .number { arrow }
                Text(title).font(Theme.Table.header)
                    .foregroundStyle(selected || hovered ? Theme.text : Theme.secondary)
                    .multilineTextAlignment(kind == .number ? .trailing : .leading)
                if kind != .number { arrow }
            }
            .padding(.horizontal, Theme.Table.inset).padding(.vertical, Theme.Table.rowPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: kind == .number ? .trailing : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).clickable()
        .onHover { hovered = $0 }
        // Rectangles, not plain colors: inside a scroll view macOS rounds a color's corners.
        .background { Rectangle().fill(Theme.Render.toolbar) }
        .overlay(alignment: .trailing) {
            if !isLast { Rectangle().fill(Theme.hairlineStrong).frame(width: 1).padding(.vertical, 6) }
        }
        .help(!selected ? "Sort ascending" : order.descending ? "Restore original order" : "Sort descending")
        .accessibilityValue(!selected ? "Unsorted" : order.descending ? "Descending" : "Ascending")
    }
}

/// Places the cells, given row by row, in the widths `TableColumns` works out.
private struct TableLayout: Layout {
    let columns: Int
    let scrolls: Bool

    struct Cache {
        var ideal: [Double]
        var width: CGFloat?
        var widths: [Double] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var ideal = Array(repeating: 0.0, count: columns)
        for (index, cell) in subviews.enumerated() {
            ideal[index % columns] = max(ideal[index % columns], cell.sizeThatFits(.unspecified).width.rounded(.up))
        }
        return Cache(ideal: ideal)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let floor = scrolls ? Theme.Table.scrollingColumn : Theme.Table.narrowestColumn
        let narrowest = TableColumns.narrowest(cache.ideal, floor: floor).reduce(0, +)
        var width = proposal.width ?? narrowest
        if !width.isFinite { width = cache.ideal.reduce(0, +) }
        width = max(width, narrowest)
        measure(width, floor: floor, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(bounds.width, floor: scrolls ? Theme.Table.scrollingColumn : Theme.Table.narrowestColumn, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for (row, height) in cache.heights.enumerated() {
            var x = bounds.minX
            for column in 0..<columns where row * columns + column < subviews.count {
                let width = cache.widths[column]
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: height))
                x += width
            }
            y += height
        }
    }

    private func measure(_ width: CGFloat, floor: CGFloat, subviews: Subviews, cache: inout Cache) {
        guard cache.width != width else { return }
        let widths = TableColumns.widths(ideal: cache.ideal, available: width, floor: floor)
        cache.width = width
        cache.widths = widths
        cache.heights = stride(from: 0, to: subviews.count, by: max(columns, 1)).map { start in
            (start..<min(start + columns, subviews.count)).map {
                subviews[$0].sizeThatFits(ProposedViewSize(width: widths[$0 - start], height: nil)).height
            }.max() ?? 0
        }
    }
}

/// Opens the table in a sheet of its own, with the same order.
struct TableExpandButton: View {
    let title: String
    let header: [String]
    let rows: [[String]]
    @Binding var order: TableOrder
    var inline: @MainActor (String) -> AttributedString = { AttributedString($0) }
    @State private var expanded = false
    @State private var link: URL?
    @Environment(\.openURL) private var openURL

    var body: some View {
        RenderAction(title: "Expand table", icon: "arrow.up.left.and.arrow.down.right", compact: true) { expanded = true }
            .sheet(isPresented: $expanded, onDismiss: follow) {
                TableReader(title: title, header: header, rows: rows, order: $order, inline: inline)
                    // A link may open a sheet of the window's own, which waits for this one to go.
                    .environment(\.openURL, OpenURLAction { url in
                        link = url
                        expanded = false
                        return .handled
                    })
            }
    }

    private func follow() {
        guard let url = link else { return }
        link = nil
        openURL(url)
    }
}
