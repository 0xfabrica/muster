import AppKit
import MusterCore
import SwiftUI

/// A command or a page read in one line: what ran, how it ended, and its output on a click.
struct RunLine: View {
    let activity: Activity
    /// The subject as the line shows it; opened, the whole command.
    let shown: String
    @State private var expanded = false
    @State private var hovering = false

    private var failed: Bool { activity.status == .failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Theme.settle) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: activity.kind == .command ? "terminal" : "globe")
                        .font(Theme.Glyph.cardLine)
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 14)
                    Text(activity.kind == .command ? "Ran" : "Read")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                    Text(shown)
                        .font(Theme.codeLine)
                        .foregroundStyle(hovering ? Theme.secondary : Theme.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Group {
                        if activity.status == .running {
                            ProgressView().controlSize(.mini)
                        } else if failed {
                            Text("Failed").foregroundStyle(Theme.danger)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(Theme.Glyph.chevron)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                    }
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                }
                // Its icon lines up with the quiet lines around it.
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .frame(height: 28)
                .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
            .clickable()
            .help(expanded ? "Hide the output" : "Show the whole \(activity.kind == .command ? "command" : "address") and what came back")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text(activity.subject)
                        .font(Theme.codeLine)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let output = activity.output, !output.isEmpty {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        Text(output)
                            .font(Theme.codeSmall)
                            .foregroundStyle(failed ? Theme.danger : Theme.secondary)
                            .textSelection(.enabled)
                            .lineLimit(40)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
    }
}

/// Puts a file back as it was before a step, while its copy is kept; after that, says so
/// instead of offering a button that would fail (ADR 0041).
struct RestoreButton: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let activity: Activity
    let agentID: UUID
    let label: String

    var body: some View {
        if activity.status == .done, activity.checkpointed == true {
            if model.restorable[agentID]?.contains(message.id) == true {
                Button(label) { model.restore(message.id, of: agentID) }
                    .buttonStyle(.textLink)
                    .font(Theme.control)
                    .help("Put \((activity.subject as NSString).lastPathComponent) back as it was before this step")
            } else {
                Text("Too old to restore")
                    .font(Theme.meta)
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }
}

/// An edit or git diff's changed lines: removed in red, added in green, hunk headers subtle.
struct DiffText: View {
    let diff: String
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let lines = diff.components(separatedBy: "\n")
        let limit = expanded ? 80 : 8
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.prefix(limit).enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(Theme.codeSmall)
                        .foregroundStyle(color(for: line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(tint(for: line), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if !expanded, lines.count > limit {
                    Text("\(lines.count - limit) more lines")
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.top, 3)
                        .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.quiet)
        .textSelection(.enabled)
        .help(expanded ? "Show less" : "Show more")
    }

    private func isAddition(_ line: String) -> Bool {
        line.hasPrefix("+") && !line.hasPrefix("+++")
    }

    private func isDeletion(_ line: String) -> Bool {
        line.hasPrefix("-") && !line.hasPrefix("---")
    }

    private func color(for line: String) -> Color {
        if isAddition(line) { return Theme.added }
        if isDeletion(line) { return Theme.removed }
        if line.hasPrefix("@@") || line.hasPrefix("diff --git") { return Theme.tint(.sky) }
        return Theme.tertiary
    }

    private func tint(for line: String) -> Color {
        if isAddition(line) { return Theme.added.opacity(0.09) }
        if isDeletion(line) { return Theme.removed.opacity(0.09) }
        return .clear
    }
}

/// The person types a login into the chat, not to the teammate: it goes straight to the Keychain.
struct LoginForm: View {
    @Environment(AppModel.self) private var model
    @State private var site: String
    let cardID: UUID
    @State private var username = ""
    @State private var password = ""
    @State private var problem: String?

    init(site: String, cardID: UUID) {
        _site = State(initialValue: site)
        self.cardID = cardID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Site", text: $site)
            field("Username or email", text: $username)
            SecureField("Password", text: $password)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 8) {
                Text(problem ?? "Kept in your Keychain, never shown to the teammate.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(problem == nil ? Theme.tertiary : Theme.danger)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Button("Not now") { model.resolveApproval(cardID, approve: false) }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Save") {
                    do {
                        try model.answerLoginRequest(cardID, site: site, username: username, password: password)
                    } catch {
                        problem = error.localizedDescription
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(site.trimmingCharacters(in: .whitespaces).isEmpty || username.isEmpty || password.isEmpty)
            }
            .padding(.top, 2)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// An event as Calendar would show it: a page with the month and day, then the title, the
/// time and the place.
struct EventPreviewCard: View {
    let event: EventPreview

    private static let month: DateFormatter = {
        let format = DateFormatter()
        format.setLocalizedDateFormatFromTemplate("MMM")
        return format
    }()

    private var when: String {
        let day = event.start.formatted(.dateTime.weekday(.wide).day().month(.wide))
        guard !event.isAllDay else { return "\(day) · All day" }
        let from = event.start.formatted(date: .omitted, time: .shortened)
        guard let end = event.end else { return "\(day) · \(from)" }
        return "\(day) · \(from)–\(end.formatted(date: .omitted, time: .shortened))"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Text(Self.month.string(from: event.start).uppercased())
                    .font(Theme.dateTileMonth)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 15)
                    .background(Theme.danger)
                Text(event.start.formatted(.dateTime.day()))
                    .font(Theme.dateTileDay)
                    .foregroundStyle(Theme.text)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 42, height: 46)
            .background(Theme.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1))

            VStack(alignment: .leading, spacing: 3) {
                Text(event.title)
                    .font(Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Label(when, systemImage: "clock")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                if let location = event.location {
                    Label(location, systemImage: "mappin.and.ellipse")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .labelStyle(TightLabel())
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Labeled lines for a call's arguments, folded after five.
struct FieldList: View {
    let fields: [ArgumentFields.Field]
    let expanded: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array((expanded ? fields : Array(fields.prefix(5))).enumerated()), id: \.offset) { index, field in
                if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(field.label)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 84, alignment: .leading)
                    Text(field.value)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .lineLimit(expanded ? nil : 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
            }
            if fields.count > 5 {
                Button(expanded ? "Show less" : "\(fields.count - 5) more", action: onToggle)
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// An SF Symbol and its words with less space between them than the system's.
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(Theme.Glyph.tightLabel).frame(width: 13)
            configuration.title
        }
    }
}
