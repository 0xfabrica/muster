import MusterCore
import SwiftUI

/// Everything the crew can add, in one window: connectors, skills and ready-made teammates.
/// A sheet over the main window, so the crew's chats stay exactly where they were.
public struct LibraryView: View {
    public enum Section: String, CaseIterable, Identifiable {
        case connectors, skills, teammates
        public var id: String { rawValue }

        var title: String {
            switch self {
            case .connectors: "Connectors"
            case .skills: "Skills"
            case .teammates: "Teammates"
            }
        }

        var symbol: String {
            switch self {
            case .connectors: "puzzlepiece.extension"
            case .skills: "book.closed"
            case .teammates: "person.2"
            }
        }

        var subtitle: String {
            switch self {
            case .connectors: "Apps your teammates can use as tools. Connect one once, switch it on per teammate."
            case .skills: "Instructions a teammate loads when a task calls for them. Any Agent Skills folder works."
            case .teammates: "Teammates ready to go: a job, instructions and the connectors it needs."
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismissSheet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill
    @State private var section: Section
    @State private var query = ""
    /// The ready-made teammate open in detail, if any.
    @State private var template: TeammateTemplate.ID?
    /// In the main window the library replaces the crew, like Settings, instead of a sheet.
    private let embedded: Bool
    private let onClose: () -> Void

    public init(section: Section = .connectors, template: TeammateTemplate.ID? = nil, embedded: Bool = false, onClose: @escaping () -> Void = {}) {
        _section = State(initialValue: template == nil ? section : .teammates)
        _template = State(initialValue: template)
        self.embedded = embedded
        self.onClose = onClose
    }

    private func dismiss() {
        if embedded { onClose() } else { dismissSheet() }
    }

    public var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle().fill(Theme.hairline).frame(width: 1)
            VStack(spacing: 0) {
                header
                SearchCapsule(text: $query, prompt: "Search \(section.title.lowercased())")
                    .padding(.horizontal, 28)
                    .padding(.bottom, 4)
                Group {
                    switch section {
                    case .connectors: ConnectorsPane(query: query)
                    case .skills: SkillsPane(query: query)
                    case .teammates: TeammatesPane(query: query, open: $template) { dismiss() }
                    }
                }
                .id(section)
                .transition(.subpage(reduceMotion: reduceMotion))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(Theme.page, value: section)
            }
            .background(Theme.canvas)
            .background(alignment: .top) {
                if embedded { WindowDragArea().frame(height: Theme.titleBand) }
            }
        }
        // Cards sit still until the pointer is in theirs: dozens of faces moving at once made
        // the library drag.
        .environment(\.avatarsStill, true)
        .frame(width: embedded ? nil : 1040, height: embedded ? nil : 700)
        .frame(maxWidth: embedded ? .infinity : nil, maxHeight: embedded ? .infinity : nil)
        .onChange(of: section) {
            query = ""
            template = nil
        }
        .onChange(of: query) { if !query.isEmpty { template = nil } }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            if embedded {
                HStack {
                    Spacer()
                    ChromeButton(symbol: "chevron.left", help: "Back to the crew", action: onClose)
                        .keyboardShortcut(.cancelAction)
                }
                .frame(height: Theme.titleBand)
                .padding(.horizontal, 4)
                .background(WindowDragArea())
            }
            Text("Library")
                .font(Theme.title)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10)
                .padding(.top, embedded ? 0 : 24)
                .padding(.bottom, 12)
            ForEach(Section.allCases) { item in
                RailRow(
                    title: item.title, symbol: item.symbol, count: count(of: item),
                    isSelected: section == item, pill: pill
                ) { withAnimation(Theme.page) { section = item } }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(width: embedded ? Theme.sidebarWidth : 200)
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
    }

    private func count(of section: Section) -> Int? {
        let value = switch section {
        case .connectors: model.connectors.count
        case .skills: model.skills.count
        case .teammates: 0
        }
        return value > 0 ? value : nil
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(section.title)
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Text(section.subtitle)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 12)
            if !embedded {
                ChromeButton(symbol: "xmark", help: "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.leading, 28)
        .padding(.trailing, 18)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }
}

private struct RailRow: View {
    let title: String
    let symbol: String
    let count: Int?
    let isSelected: Bool
    /// Shared by the rows, so the selection slides from one to the next.
    let pill: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.libraryRow)
                    .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                if let count {
                    Text("\(count)")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.selected)
                        .matchedGeometryEffect(id: "selection", in: pill)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.hover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}
