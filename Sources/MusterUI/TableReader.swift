import AppKit
import MusterCore
import SwiftUI
import UniformTypeIdentifiers

/// How much of each row the reader shows. The first two keep every row on one line, so the eye
/// runs down a column; the last shows every word.
enum TableDensity: String, CaseIterable {
    case compact, regular, full

    var title: String {
        switch self {
        case .compact: "Compact rows"
        case .regular: "Roomy rows"
        case .full: "Rows with all their text"
        }
    }

    var symbol: String {
        switch self {
        case .compact: "line.3.horizontal"
        case .regular: "equal"
        case .full: "text.alignleft"
        }
    }

    var rowPadding: CGFloat { self == .compact ? 5 : 10 }
}

/// A table with room to read it: search, sort, how much of each row to show, and a way out as
/// Markdown or CSV. The header stays while the rows scroll.
public struct TableReader: View {
    let title: String
    let header: [String]
    let rows: [[String]]
    @Binding var order: TableOrder
    let inline: @MainActor (String) -> AttributedString
    @Environment(\.dismiss) private var dismiss
    @AppStorage("tableDensity") private var density = TableDensity.regular
    @State private var query: String
    @State private var opened: Set<Int> = []
    @FocusState private var searching: Bool
    private let kinds: [TableColumnKind]
    private let widths: [CGFloat]
    /// Rows with more to say than one line holds: they get a chevron that opens them.
    private let long: Set<Int>
    private var gutter: CGFloat { long.isEmpty ? 0 : Theme.Table.gutter }

    public init(title: String, header: [String], rows: [[String]], order: Binding<TableOrder>, query: String = "",
                inline: @escaping @MainActor (String) -> AttributedString) {
        self.title = title
        self.header = header
        self.rows = rows
        _order = order
        _query = State(initialValue: query)
        self.inline = inline
        let kinds = TableColumnKind.of(header: header, rows: rows)
        let measured = rows.map { row in
            header.indices.map { column in
                row.indices.contains(column) ? TableMeasure.width(inline(row[column])) + (kinds[column] == .status ? 26 : 0) : 0
            }
        }
        let inset = Theme.Table.inset * 2
        let ideal = header.indices.map { column in
            max(TableMeasure.width(inline(header[column])) + 14, measured.map { $0[column] }.max() ?? 0) + inset
        }
        func fitted(_ available: CGFloat) -> [CGFloat] {
            TableColumns.widths(ideal: ideal.map(Double.init), available: available, floor: Theme.Table.scrollingColumn).map { CGFloat($0) }
        }
        func cut(_ widths: [CGFloat]) -> Set<Int> {
            Set(rows.indices.filter { row in widths.indices.contains { measured[row][$0] + inset > widths[$0] + 0.5 } })
        }
        // The chevrons take their room only when some row needs one.
        let whole = fitted(Theme.Render.readerWidth)
        let overflowing = cut(whole)
        self.kinds = kinds
        widths = overflowing.isEmpty ? whole : fitted(Theme.Render.readerWidth - Theme.Table.gutter)
        long = overflowing.isEmpty ? [] : cut(widths)
    }

    public var body: some View {
        let shown = visible
        VStack(spacing: 0) {
            bar(shown: shown)
            ScrollView(tableWidth > Theme.Render.readerWidth + 1 ? [.horizontal, .vertical] : .vertical) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(shown, id: \.self) { row in
                            TableReaderRow(
                                cells: header.indices.map { rows[row].indices.contains($0) ? rows[row][$0] : "" },
                                kinds: kinds, widths: widths, gutter: gutter, density: density,
                                opens: long.contains(row), isOpen: opened.contains(row), inline: inline
                            ) { if opened.remove(row) == nil { opened.insert(row) } }
                        }
                    } header: { columnTitles }
                }
                .frame(width: tableWidth, alignment: .leading)
            }
            .overlay {
                if shown.isEmpty {
                    Text("No row matches “\(query)”.").font(Theme.field).foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(width: Theme.Render.readerWidth, height: height)
        .sheetSurface()
        .background {
            Button("") { searching = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
    }

    private var visible: [Int] {
        let found = Set(TableSearch.indices(rows, matching: query))
        return order.indices(rows).filter(found.contains)
    }

    private var tableWidth: CGFloat { gutter + widths.reduce(0, +) }

    /// As tall as its rows on one line, within reason. It does not change as they open or are searched.
    private var height: CGFloat {
        let wanted = Theme.Table.readerBar + 34 + CGFloat(rows.count) * 40 + 12
        return min(max(wanted, 300), Theme.Render.readerHeight)
    }

    private func bar(shown: [Int]) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.title).foregroundStyle(Theme.text).lineLimit(1)
            Text(shown.count == rows.count ? Self.count(rows.count) : "\(shown.count) of \(rows.count)")
                .font(Theme.rowDetail).foregroundStyle(Theme.tertiary).monospacedDigit()
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(Theme.Glyph.search).foregroundStyle(Theme.tertiary)
                TextField("Search rows", text: $query).textFieldStyle(.plain).font(Theme.field).focused($searching)
                Text("⌘F").font(Theme.caption).foregroundStyle(Theme.tertiary).opacity(query.isEmpty && !searching ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .frame(width: 200, height: Theme.Table.control)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            DensityPicker(density: $density)
            TableExportMenu(title: title, header: header, rows: shown.map { rows[$0] })
            ChromeButton(symbol: "xmark", help: "Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, 18).padding(.trailing, 8)
        .frame(height: Theme.Table.readerBar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private var columnTitles: some View {
        HStack(spacing: 0) {
            if gutter > 0 { Rectangle().fill(Theme.Render.toolbar).frame(width: gutter) }
            ForEach(header.indices, id: \.self) { column in
                TableHeaderCell(title: inline(header[column]), kind: kinds[column], column: column,
                                isLast: column == header.count - 1, order: $order)
                    .frame(width: widths[column])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairlineStrong).frame(height: 1) }
    }

    static func count(_ rows: Int) -> String { rows == 1 ? "1 row" : "\(rows) rows" }
}

private struct TableReaderRow: View {
    let cells: [String]
    let kinds: [TableColumnKind]
    let widths: [CGFloat]
    let gutter: CGFloat
    let density: TableDensity
    let opens: Bool
    let isOpen: Bool
    let inline: @MainActor (String) -> AttributedString
    let onToggle: () -> Void
    @State private var hovering = false

    private var whole: Bool { density == .full || isOpen }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if gutter > 0 {
                // Empty or not, it keeps its room: the cells line up under their titles.
                ZStack { chevron }.frame(width: gutter)
            }
            ForEach(cells.indices, id: \.self) { column in
                TableCell(text: cells[column], kind: kinds[column], inline: inline)
                    .lineLimit(whole ? nil : 1)
                    // A path keeps its file and line, which is what tells one from another.
                    .truncationMode(cells[column].contains("/") && !cells[column].contains(" ") ? .middle : .tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Table.inset)
                    .padding(.vertical, kinds[column] == .status ? density.rowPadding - 2 : density.rowPadding)
                    .frame(width: widths[column], alignment: kinds[column] == .number ? .trailing : .leading)
            }
        }
        .font(Theme.Table.cell)
        .lineSpacing(2)
        .textSelection(.enabled)
        .background { Rectangle().fill(Theme.tileHover.shown(when: hovering)) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var chevron: some View {
        if opens, density != .full {
            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.rowChevron)
                    .foregroundStyle(hovering ? Theme.text : Theme.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: gutter, height: density.rowPadding * 2 + 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .help(isOpen ? "Show one line" : "Show all of this row")
            .accessibilityLabel(isOpen ? "Show one line" : "Show all of this row")
        }
    }
}

private struct DensityPicker: View {
    @Binding var density: TableDensity

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TableDensity.allCases, id: \.self) { choice in
                let isOn = density == choice
                Button { density = choice } label: {
                    Image(systemName: choice.symbol)
                        .font(Theme.Render.actionIcon)
                        .foregroundStyle(isOn ? Theme.text : Theme.secondary)
                        .frame(width: 28, height: Theme.Table.control - 4)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.Table.segment.shown(when: isOn))
                                .shadow(color: .black.opacity(isOn ? 0.08 : 0), radius: 1, y: 0.5)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.quiet)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        // 8 pt outside, 6 inside, 2 between: concentric.
        .padding(2)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The rows on screen, in their order, out of Muster: copied or saved.
struct TableExportMenu: View {
    let title: String
    let header: [String]
    let rows: [[String]]
    var compact = false
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("Copy as Markdown") { copy(TableExport.markdown(header: header, rows: rows)) }
            Button("Copy as CSV") { copy(TableExport.csv(header: header, rows: rows)) }
            Divider()
            Button("Save as CSV…", action: save)
        } label: {
            HStack(spacing: compact ? 4 : 6) {
                Image(systemName: copied ? "checkmark" : "arrow.down.to.line")
                    .font(compact ? Theme.Table.actionIcon : Theme.Render.actionIcon)
                    .foregroundStyle(copied ? Theme.tint(.sage) : compact && !hovering ? Theme.secondary : Theme.text)
                Text("Export").font(compact ? Theme.caption : Theme.secondaryButton)
                    .foregroundStyle(compact && !hovering ? Theme.secondary : Theme.text)
            }
            .padding(.horizontal, compact ? 6 : 11)
            .frame(height: compact ? Theme.Table.action : Theme.Table.control)
            .background((compact ? Theme.hairlineStrong : Theme.hover).shown(when: hovering), in: RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous))
            .overlay {
                if !compact { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.quiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .disabled(rows.isEmpty)
        .help(copied ? "Copied" : "Copy or save these rows")
        .settles($copied, to: false, after: 1.4)
    }

    private func copy(_ text: String) {
        Pasteboard.copy(text)
        copied = true
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "\(title).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TableExport.csv(header: header, rows: rows).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }
}
