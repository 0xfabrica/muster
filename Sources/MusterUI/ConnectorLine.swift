import MusterCore
import SwiftUI

private struct StepsOpenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Snapshots only: folds and connector lines start open, and messages show their actions.
    public var stepsOpen: Bool {
        get { self[StepsOpenKey.self] }
        set { self[StepsOpenKey.self] = newValue }
    }
}

/// A call to a connected app in one line: the app, what it did, on what, and how many results. A
/// click opens what was asked and what came back, by name when it is a list.
struct ConnectorLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stepsOpen) private var startsOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let activity: Activity
    @State private var expanded = false
    @State private var hovering = false
    @State private var reader = false
    @State private var copied = false

    private static let shownRows = 5
    private var failed: Bool { activity.status == .failed }
    private var output: String { activity.output ?? "" }

    var body: some View {
        let result = RenderCache.toolResult(output)
        VStack(alignment: .leading, spacing: 0) {
            line(result)
            if !expanded, failed, !output.isEmpty {
                // The word is red; the reason stays quiet, on one line until it is opened.
                Text(output).font(Theme.caption).foregroundStyle(Theme.secondary)
                    .lineLimit(1).padding(.leading, 28).padding(.trailing, 8).padding(.bottom, 4)
                    .textSelection(.enabled)
            }
            if expanded {
                detail(result).renderPanel().padding(.vertical, 4).transition(.opacity)
            }
        }
        .onAppear { if startsOpen { expanded = true } }
        .settles($copied, to: false, after: 1.6)
        .sheet(isPresented: $reader) {
            CodeReader(title: "\(activity.app ?? "Connector") · \(activity.toolLabel)", language: result.isJSON ? "json" : nil, source: result.laidOut)
        }
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
    }

    private func line(_ result: ToolResult) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : Theme.Render.transition) { expanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                icon
                Text(activity.toolLabel)
                    .font(Theme.rowDetail)
                    .foregroundStyle(hovering || failed ? Theme.text : Theme.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let about = activity.arguments.flatMap(ArgumentFields.highlight) {
                    Text(about).font(Theme.rowDetail).foregroundStyle(Theme.tertiary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Group {
                    if activity.status == .running {
                        ProgressView().controlSize(.mini)
                    } else if failed {
                        Text("Failed").foregroundStyle(Theme.danger)
                    } else if let count = result.count {
                        Text(count).monospacedDigit()
                    }
                    Image(systemName: "chevron.right")
                        .font(Theme.Glyph.chevron)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(Theme.caption)
                .foregroundStyle(Theme.tertiary)
                .fixedSize()
            }
            .padding(.leading, Theme.Render.stepInset)
            .padding(.trailing, 8)
            .frame(height: Theme.Render.stepLine)
            .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Theme.quick, value: hovering)
        .clickable()
        .help(expanded ? "Hide what came back" : "Show what \(activity.app ?? "the app") was asked and what came back")
        .accessibilityLabel("\(activity.app ?? "Connector"), \(activity.toolLabel)")
        .accessibilityValue(failed ? "Failed" : result.count ?? "")
    }

    @ViewBuilder
    private var icon: some View {
        if let connector = model.connectors.first(where: { $0.name == activity.app }) {
            ConnectorIcon(connector: connector, size: 16)
        } else {
            Image(systemName: "puzzlepiece.extension").font(Theme.Glyph.cardLine)
                .foregroundStyle(Theme.tertiary).frame(width: 16)
        }
    }

    @ViewBuilder
    private func detail(_ result: ToolResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RenderBar(title: activity.app ?? "Connector", icon: "puzzlepiece.extension", detail: activity.subject) {
                if !output.isEmpty {
                    RenderAction(title: "Copy result", icon: "doc.on.doc", confirmed: copied) {
                        Pasteboard.copy(output)
                        copied = true
                    }
                    RenderAction(title: "Open result", icon: "arrow.up.left.and.arrow.down.right") { reader = true }
                }
            }
            if let arguments = activity.arguments, !arguments.isEmpty {
                asked(arguments).padding(Theme.Render.inset)
                if !output.isEmpty { Divider() }
            }
            if !output.isEmpty {
                came(result).padding(Theme.Render.inset)
            }
        }
    }

    @ViewBuilder
    private func asked(_ arguments: String) -> some View {
        if let event = EventPreview(json: arguments) {
            EventPreviewCard(event: event)
        } else if let fields = ArgumentFields.parse(arguments), !fields.isEmpty {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                    GridRow {
                        Text(field.label).foregroundStyle(Theme.tertiary)
                        Text(field.value).foregroundStyle(Theme.text).lineLimit(3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(Theme.rowDetail)
        } else {
            Text(arguments).font(Theme.codeSmall).foregroundStyle(Theme.secondary).lineLimit(6).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func came(_ result: ToolResult) -> some View {
        if failed {
            Text(output).font(Theme.rowDetail).foregroundStyle(Theme.danger).lineLimit(8).textSelection(.enabled)
        } else if !result.rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(result.rows.prefix(Self.shownRows).enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(row.title).foregroundStyle(Theme.text).lineLimit(1).textSelection(.enabled)
                        Spacer(minLength: 0)
                        if let detail = row.detail {
                            Text(detail).font(Theme.caption).foregroundStyle(Theme.tertiary).fixedSize()
                        }
                    }
                }
                Button("Open the full result") { reader = true }
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
            }
            .font(Theme.rowDetail)
        } else if let count = result.count {
            Text(count).font(Theme.rowDetail).foregroundStyle(Theme.secondary)
        } else {
            Text(result.laidOut)
                .font(result.isJSON ? Theme.codeSmall : Theme.rowDetail)
                .foregroundStyle(Theme.secondary).lineLimit(8).textSelection(.enabled)
        }
    }
}
