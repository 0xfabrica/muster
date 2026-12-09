import SwiftUI

/// A titled group of rows on one rounded ground, with hairlines between them, as System Settings
/// lays out a list. Its action is a quiet word at the title's end.
struct PanelSection<Content: View>: View {
    let title: String
    var action: (String, () -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(Theme.panelHeading)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                Spacer()
                if let action {
                    Button(action.0, action: action.1)
                        .buttonStyle(.textLink)
                        .font(Theme.smallButton)
                }
            }
            .padding(.horizontal, 4)
            _VariadicView.Tree(Separated()) { content }
                .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    /// Lays the rows out one under another with an inset hairline between each two.
    private struct Separated: _VariadicView_MultiViewRoot {
        func body(children: _VariadicView.Children) -> some View {
            VStack(spacing: 0) {
                ForEach(children) { child in
                    child
                    if child.id != children.last?.id {
                        Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 40)
                    }
                }
            }
        }
    }
}

/// One line in a group: an icon, a name (with optional subtitle), and a value at the end.
struct PanelRow<Trailing: View, Icon: View>: View {
    let title: String
    var subtitle: String? = nil
    let detail: String?
    var monospaced = false
    var truncation: Text.TruncationMode = .middle
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let icon: Icon

    init(
        title: String, subtitle: String? = nil, detail: String?, monospaced: Bool = false, truncation: Text.TruncationMode = .middle,
        @ViewBuilder trailing: () -> Trailing, @ViewBuilder icon: () -> Icon
    ) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.monospaced = monospaced
        self.truncation = truncation
        self.trailing = trailing()
        self.icon = icon()
    }

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(monospaced ? Theme.codeLine : Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(truncation)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let detail {
                Text(detail)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.vertical, subtitle == nil ? 0 : 7)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }
}

extension PanelRow where Icon == PanelSymbol {
    init(
        symbol: String, title: String, subtitle: String? = nil, detail: String?, tint: Color, monospaced: Bool = false,
        truncation: Text.TruncationMode = .middle,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(title: title, subtitle: subtitle, detail: detail, monospaced: monospaced, truncation: truncation, trailing: trailing) {
            PanelSymbol(name: symbol, tint: tint)
        }
    }
}

extension PanelRow where Icon == PanelSymbol, Trailing == EmptyView {
    init(
        symbol: String, title: String, subtitle: String? = nil, detail: String?, tint: Color, monospaced: Bool = false,
        truncation: Text.TruncationMode = .middle
    ) {
        self.init(symbol: symbol, title: title, subtitle: subtitle, detail: detail, tint: tint, monospaced: monospaced, truncation: truncation) { EmptyView() }
    }
}

struct PanelSymbol: View {
    let name: String
    let tint: Color

    var body: some View {
        Image(systemName: name)
            .font(Theme.Glyph.panelRow)
            .foregroundStyle(tint)
    }
}

/// A row that does something: an optional icon, a name, a value and a chevron, lit on hover.
struct PanelButtonRow: View {
    var symbol: String?
    let title: String
    var value: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 18)
                }
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(symbol == nil ? Theme.secondary : Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let value {
                    Text(value)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(hovering ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

/// What a group holds when it is empty, in its own row.
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.rowDetail)
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }
}

struct PanelField: View {
    let title: String
    @Binding var text: String
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(Theme.panelHeading)
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 4)
            TextField(title, text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

struct PanelGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.panelHeading)
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content }
                .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

struct PanelDivider: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 40)
    }
}

/// A row that opens something: its icon, name, a count or value, and a chevron.
struct PanelLinkRow: View {
    let symbol: String
    let title: String
    let value: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 6)
                Text(value)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(hovering ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
    }
}

struct PanelMenuRow<Items: View>: View {
    let symbol: String
    let title: String
    let value: String
    @ViewBuilder let items: Items

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 18)
            Text(title)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 6)
            Menu { items } label: {
                HStack(spacing: 4) {
                    Text(value).font(Theme.rowDetail).foregroundStyle(Theme.secondary).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(Theme.Glyph.chevron).foregroundStyle(Theme.tertiary)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.quiet)
            .menuIndicator(.hidden)
            .fixedSize()
            .clickable()
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }
}

private struct PanelToggleRow: View {
    let symbol: String
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 18)
            Text(title)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 6)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }
}

/// A glyph and a word, close together, for pill buttons.
private struct PillLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(Theme.Glyph.pill)
            configuration.title
        }
    }
}
