import SwiftUI

extension View {
    /// The grouped row used by Mac apps, on the window's own background.
    func settingsCard() -> some View {
        background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.settingsRadius, style: .continuous))
    }
}

/// A short label sitting just above its group, not floating in the gap between cards.
struct SettingsLabeledGroup<Content: View>: View {
    let title: String
    /// One quiet line under the title, about the whole group.
    var detail: String?
    /// Kept clear at the right of the title and its line, for a button laid over that corner.
    var trailing: CGFloat = 0
    @ViewBuilder let content: Content

    init(_ title: String, detail: String? = nil, trailing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                if let detail {
                    Text(detail)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 2)
            .padding(.trailing, trailing)
            SettingsGroup { content }
        }
    }
}

struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .settingsCard()
    }
}

struct SettingsHairline: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 16)
    }
}

struct SettingsValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(Theme.settingTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Text(value)
                .font(Theme.settingTitle)
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct SettingsFieldRow<Field: View>: View {
    let title: String
    @ViewBuilder var field: Field

    init(title: String, @ViewBuilder field: () -> Field) {
        self.title = title
        self.field = field()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
                .frame(width: 110, alignment: .leading)
            field
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

struct SettingsMenuRow<Menu: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var menu: Menu

    init(title: String, detail: String? = nil, @ViewBuilder menu: () -> Menu) {
        self.title = title
        self.detail = detail
        self.menu = menu()
    }

    var body: some View {
        HStack(spacing: 16) {
            SettingLabel(title: title, detail: detail)
            Spacer(minLength: 8)
            menu
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, detail == nil ? 9 : 12)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 16) {
            SettingLabel(title: title, detail: detail)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, detail == nil ? 11 : 12)
    }
}

/// A setting's name, and under it one or two lines on what it does.
private struct SettingLabel: View {
    let title: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.settingTitle)
                .foregroundStyle(Theme.text)
            if let detail {
                Text(detail)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsActionRow: View {
    let title: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(title.isEmpty ? "Not signed in" : title)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(button, action: action)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
