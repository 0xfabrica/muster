import AppKit
import Charts
import MusterCore
import SwiftUI

/// Rows, with one button each when the teammate offered an action.
struct DataTableCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let table: DataTable
    let agentID: UUID
    @State private var order = TableOrder()

    var body: some View {
        VStack(spacing: 0) {
            RenderBar(title: table.title, icon: "tablecells") {
                TableExportMenu(title: table.title, header: table.columns, rows: order.indices(table.rows).map { table.rows[$0] }, compact: true)
                TableExpandButton(title: table.title, header: table.columns, rows: table.rows, order: $order)
            }
            // Rows with a button keep their own layout; any other table reads and sorts like the
            // ones in a reply.
            if table.actionLabel == nil {
                TableGrid(header: table.columns, rows: table.rows, inline: { AttributedString($0) }, order: $order)
            } else { VStack(spacing: 0) {
                cells(table.columns, header: true, index: nil)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    Divider()
                    cells(row, header: false, index: index)
                }
            }
            .padding(.horizontal, Theme.Render.inset)
            .padding(.vertical, 6) }
        }
        .frame(maxWidth: Theme.cardWidth)
        .renderPanel()
    }

    private func cells(_ values: [String], header: Bool, index: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(value)
                    .font(header ? Theme.meta : Theme.rowDetail)
                    .foregroundStyle(header ? Theme.tertiary : Theme.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if table.actionLabel != nil {
                action(index)
                    .frame(width: 132, alignment: .trailing)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func action(_ index: Int?) -> some View {
        if let index, let label = table.actionLabel {
            let used = table.acted.contains(index)
            if used {
                Label("Done", systemImage: "checkmark")
                    .font(Theme.chip)
                    .foregroundStyle(Theme.tertiary)
            } else {
                Button(label) {
                    model.actOnRow(index, messageID: message.id, agentID: agentID)
                }
                .buttonStyle(.pill)
            }
        } else {
            // The header keeps the button column's width, so its labels sit over their values.
            Color.clear.frame(height: 1)
        }
    }
}

/// A bar or a line, in one quiet color.
struct DataChartCard: View {
    let chart: DataChart
    /// The color of the teammate that drew it: its numbers read as its own.
    var tint: Color = Theme.secondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kind: DataChart.Kind?
    @State private var selection: String?
    private var mode: DataChart.Kind { kind ?? chart.kind }

    /// Fixed to the data, so the axis stays put while the bars grow into it (supports negative values).
    private var yDomain: ClosedRange<Double> {
        let low = min(chart.points.map(\.value).min() ?? 0, 0) * 1.1
        let high = max(chart.points.map(\.value).max() ?? 1, 1) * 1.1
        return low...high
    }

    var body: some View {
        VStack(spacing: 0) {
            RenderBar(title: chart.title, icon: "chart.xyaxis.line") {
                RenderAction(title: "Bar chart", icon: "chart.bar.fill", active: mode == .bar) { kind = .bar }
                RenderAction(title: "Line chart", icon: "chart.line.uptrend.xyaxis", active: mode == .line) { kind = .line }
            }
            HStack {
                if let point = chart.points.first(where: { $0.label == selection }) ?? chart.points.last {
                    Text(point.label).foregroundStyle(Theme.secondary).lineLimit(1)
                    Text(point.value.formatted()).foregroundStyle(Theme.text).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                }
                Spacer()
            }
            .font(Theme.cardHeader).padding(.horizontal, 16).frame(height: 34)
            plot.id(mode).transition(.opacity)
                .help("Hover over the chart to inspect values")
                .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .frame(maxWidth: Theme.cardWidth)
        .renderPanel()
        .animation(reduceMotion ? nil : Theme.Render.transition, value: mode)
    }

    private var plot: some View {
        Chart(Array(chart.points.enumerated()), id: \.offset) { item in
            let point = item.element
            let value = point.value
            if mode == .line {
                AreaMark(x: .value("Label", point.label), y: .value("Value", value))
                    .foregroundStyle(LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Label", point.label), y: .value("Value", value))
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
                PointMark(x: .value("Label", point.label), y: .value("Value", value))
                    .foregroundStyle(tint)
                    .symbolSize(selection == point.label ? 68 : 24)
            } else {
                BarMark(x: .value("Label", point.label), y: .value("Value", value), width: .ratio(0.45))
                    .foregroundStyle(tint.gradient)
                    .opacity(selection == nil || selection == point.label ? 1 : 0.4)
                    .clipShape(.rect(cornerRadius: 5))
            }
        }
        .chartYScale(domain: yDomain)
        .chartLegend(.hidden)
        .frame(height: 160)
        .chartXSelection(value: $selection)
        .animation(reduceMotion ? nil : Theme.quick, value: selection)
        .onDisappear { selection = nil }
    }
}

/// A write-up saved in the workspace. Open shows it in Finder.
struct DocumentCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let document: WorkDocument
    let agentID: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(Theme.Glyph.dataCard)
                    .foregroundStyle(Theme.secondary)
                Text(document.title)
                    .font(Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Button("Open") { reveal() }
                    .buttonStyle(SecondaryButtonStyle())
            }
            if !document.preview.isEmpty {
                Text(document.preview)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(4)
            }
            Text(document.path)
                .font(Theme.meta)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .renderPanel()
    }

    private func reveal() {
        guard let file = model.documentFile(message.id, agentID: agentID) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}
