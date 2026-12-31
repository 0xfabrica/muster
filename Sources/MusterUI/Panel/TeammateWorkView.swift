import AppKit
import MusterCore
import SwiftUI

/// Everything this teammate has created in its chat (files, tables, charts, documents, voice
/// notes), searchable, filterable by kind, and grouped by when it was made.
struct TeammateWorkView: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    var now: Date?
    var onReveal: (UUID) -> Void = { _ in }

    @State private var query = ""
    @State private var filter: WorkItem.Kind?

    private var allItems: [WorkItem] { model.work(of: agent.id) }

    private var filtered: [WorkItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return allItems.filter { item in
            if let filter, item.kind != filter { return false }
            if !needle.isEmpty {
                let inTitle = item.title.localizedCaseInsensitiveContains(needle)
                let inPath = item.path?.localizedCaseInsensitiveContains(needle) == true
                if !inTitle && !inPath { return false }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.tertiary)
                    TextField("Search work…", text: $query)
                        .textFieldStyle(.plain)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.text)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(Theme.Glyph.panelRow)
                                .foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain)
                        .clickable()
                        .help("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                }

                Menu {
                    Button {
                        filter = nil
                    } label: {
                        if filter == nil { Label("All types", systemImage: "checkmark") } else { Text("All types") }
                    }
                    Divider()
                    ForEach(WorkItem.Kind.filterOrder, id: \.self) { kind in
                        Button {
                            filter = (filter == kind) ? nil : kind
                        } label: {
                            if filter == kind {
                                Label(kind.label, systemImage: "checkmark")
                            } else {
                                Label(kind.label, systemImage: kind.symbol)
                            }
                        }
                    }
                } label: {
                    Image(systemName: filter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(filter == nil ? Theme.secondary : Theme.tint(agent.tint))
                        .frame(width: 30, height: 30)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Theme.hairline, lineWidth: 1)
                        }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .clickable()
                .help(filter.map { "Filter: \($0.label)" } ?? "Filter by type")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            let sections = TeammateWork.grouped(filtered, now: now ?? .now)
            if sections.isEmpty {
                Spacer(minLength: 24)
                VStack(spacing: 8) {
                    Image(systemName: allItems.isEmpty ? "doc.on.doc" : "magnifyingglass")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Theme.tertiary)
                    Text(emptyMessage)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                Spacer(minLength: 24)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(sections, id: \.period) { section in
                            PanelSection(title: section.period.title) {
                                ForEach(section.items) { item in
                                    WorkItemRow(item: item) { open(item) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private var emptyMessage: String {
        if allItems.isEmpty {
            return "Files and pages from \(agent.name) appear here."
        }
        if let filter {
            return "No \(filter.label.lowercased()) match your filter."
        }
        return "Nothing matches “\(query)”."
    }

    private func open(_ item: WorkItem) {
        if item.kind == .file, let path = item.path,
           let url = try? model.localWorkspace(for: agent.id)?.resolve(path),
           FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
            return
        }
        onReveal(item.id)
    }
}

private struct WorkItemRow: View {
    let item: WorkItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.kind.symbol)
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .frame(width: 18)
                Text(item.title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .background(Theme.hover.shown(when: hovering))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(item.path ?? item.title)
    }
}

private extension WorkItem.Kind {
    static let filterOrder: [Self] = [.file, .document, .table, .chart, .voice]

    var label: String {
        switch self {
        case .file: "Files"
        case .document: "Documents"
        case .table: "Tables"
        case .chart: "Charts"
        case .voice: "Voice notes"
        }
    }

    var symbol: String {
        switch self {
        case .file: "doc.text"
        case .document: "doc.richtext"
        case .table: "tablecells"
        case .chart: "chart.bar"
        case .voice: "waveform"
        }
    }
}
