import MusterCore
import SwiftUI

/// What + offers: a file from the Mac, the crew's recent files, apps to lend, skills to load.
/// Public so `MusterSnapshot` can draw it outside its popover.
public struct PlusMenu: View {
    @Environment(AppModel.self) private var model
    let place: ComposerPlace
    let chips: [Suggestion]
    let onToggle: (Suggestion) -> Void
    let onImport: () -> Void

    public init(place: ComposerPlace, chips: [Suggestion] = [], onToggle: @escaping (Suggestion) -> Void = { _ in }, onImport: @escaping () -> Void = {}) {
        self.place = place
        self.chips = chips
        self.onToggle = onToggle
        self.onImport = onImport
    }

    private var isRoom: Bool { if case .room = place { true } else { false } }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MenuRow(icon: symbol("paperclip"), title: "File from your Mac…", detail: nil, checked: false, action: onImport)

            let files = model.teamFiles(limit: 5)
            if !files.isEmpty {
                header("Crew files")
                ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                    row(for: Suggestion(
                        reference: .file(agentID: file.agentID, path: file.path),
                        title: (file.path as NSString).lastPathComponent,
                        detail: model.agent(file.agentID)?.name ?? "", insert: ""
                    ))
                }
            }

            header("Apps")
            if isRoom {
                note("Rooms talk without apps. Use them in a teammate’s chat.")
            } else if model.connectors.filter(\.enabled).isEmpty {
                note("No apps yet.")
            } else {
                ForEach(model.connectors.filter(\.enabled).prefix(8)) { connector in
                    row(for: Suggestion(
                        reference: .connector(connector.id), title: connector.name,
                        detail: "for this message", insert: ""
                    ))
                }
            }

            header("Skills")
            if model.skills.isEmpty {
                note("No skills yet.")
            } else {
                ForEach(model.skills.prefix(8)) { skill in
                    row(for: Suggestion(reference: .skill(skill.id), title: skill.name, detail: "", insert: ""))
                }
            }

            Divider().padding(.vertical, 4)
            MenuRow(icon: symbol("books.vertical"), title: "Open the Library", detail: "⇧⌘K", checked: false) {
                NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": "connectors"])
            }
        }
        .padding(6)
        .frame(width: 300)
    }

    private func row(for suggestion: Suggestion) -> some View {
        MenuRow(
            icon: ReferenceIcon(reference: suggestion.reference, size: 20),
            title: suggestion.title,
            detail: suggestion.detail.isEmpty ? nil : suggestion.detail,
            checked: chips.contains(suggestion)
        ) { onToggle(suggestion) }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(Theme.menuSection)
            .foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.rowDetail)
            .foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(Theme.Glyph.menuRow).foregroundStyle(Theme.secondary)
    }
}

private struct MenuRow<Icon: View>: View {
    let icon: Icon
    let title: String
    let detail: String?
    let checked: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.frame(width: 22, height: 22)
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(hovering ? Color.white : (checked ? Theme.reference : Theme.text))
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(Theme.rowDetail)
                        .foregroundStyle(hovering ? Color.white.opacity(0.8) : Theme.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "checkmark")
                    .font(Theme.Glyph.menuCheck)
                    .foregroundStyle(hovering ? Color.white : Theme.reference)
                    .opacity(checked ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(hovering ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .clickable()
    }
}

/// The face of a reference: a teammate's character, an app's mark, or a symbol.
struct ReferenceIcon: View {
    @Environment(AppModel.self) private var model
    let reference: Reference
    var size: CGFloat = 20

    var body: some View {
        switch reference {
        case let .teammate(id):
            if let agent = model.agent(id) { AgentAvatar(agent: agent, size: size, gaze: .zero) }
        case .file:
            Image(systemName: "doc.text").font(Theme.Glyph.reference(size)).foregroundStyle(Theme.secondary)
        case .skill:
            Image(systemName: "book.closed").font(Theme.Glyph.reference(size)).foregroundStyle(Theme.secondary)
        case let .connector(id):
            if let connector = model.connector(id) { ConnectorIcon(connector: connector, size: size) }
        case let .slashCommand(command):
            Image(systemName: command.symbol).font(Theme.Glyph.reference(size)).foregroundStyle(Theme.secondary)
        }
    }
}

/// The floating list of what @ or / can insert.
struct SuggestionMenu: View {
    let options: [Suggestion]
    let highlighted: Int
    var onHoverIndex: ((Int) -> Void)? = nil
    let onChoose: (Suggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                let active = index == highlighted
                Button { onChoose(option) } label: {
                    HStack(spacing: 10) {
                        ReferenceIcon(reference: option.reference)
                            .frame(width: 22, height: 22)
                        Text(option.title)
                            .font(Theme.rowTitle)
                            .foregroundStyle(active ? Color.white : Theme.text)
                            .lineLimit(1)
                        Text(option.detail)
                            .font(Theme.rowDetail)
                            .foregroundStyle(active ? Color.white.opacity(0.82) : Theme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        Text(kind(of: option.reference))
                            .font(Theme.caption)
                            .foregroundStyle(active ? Color.white.opacity(0.82) : Theme.tertiary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                    .background(
                        active ? Color.accentColor : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { onHoverIndex?(index) }
                }
                .clickable()
            }
        }
        .modifier(FloatingPanel())
    }

    private func kind(of reference: Reference) -> String {
        switch reference {
        case .teammate: "Teammate"
        case .file: "File"
        case .skill: "Skill"
        case .connector: "App"
        case .slashCommand: "Action"
        }
    }
}

/// The menu with nothing to offer still opens, and says where to get something.
struct EmptyMenu: View {
    let trigger: ComposerToken.Trigger

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: trigger == .command ? "book.closed" : "person.2")
                .font(Theme.Glyph.menuRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
            Text(trigger == .command ? "No command or skill matches." : "No teammate or file matches.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            if trigger == .command {
                Button("Browse skills") {
                    NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": "skills"])
                }
                .buttonStyle(TextLinkStyle(color: Theme.reference))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .modifier(FloatingPanel())
    }
}

/// 8 pt rows inside 4 pt of padding in a 12 pt panel: concentric.
private struct FloatingPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(4)
            .frame(width: 440, alignment: .leading)
            .background(Theme.composer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }
}
