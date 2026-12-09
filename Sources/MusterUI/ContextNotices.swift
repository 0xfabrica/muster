import MusterCore
import SwiftUI

/// Where the harness changed what the model reads: cleared results, a digest, or the person's
/// compaction, whose summary shows on hover.
struct ContextNoteLine: View {
    let note: ContextNote

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: note.kind == .cleared ? "scissors" : "rectangle.compress.vertical")
                .font(Theme.Glyph.notice)
            Text(note.line)
                .font(Theme.notice)
        }
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Theme.raised, in: Capsule())
        .frame(maxWidth: .infinity)
        .help(note.summary ?? "Only what the teammate reads changed; your messages are all here.")
    }
}

/// The context is filling: how full, and Compact now, until the person closes it.
struct ContextWarning: View {
    @Environment(AppModel.self) private var model
    let use: ContextUse
    let agentID: UUID
    let isStreaming: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(Theme.secondary)
            Text("Context \(use.percent)% full")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.text)
            Text("Older messages get summarised soon.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Compact now") { model.compactNow(agentID) }
                .buttonStyle(.pill)
                .disabled(isStreaming)
            Button {
                model.dismissContextWarning(for: agentID)
            } label: {
                Image(systemName: "xmark")
                    .font(Theme.Glyph.dismiss)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.quiet)
            .help("Hide until it fills further")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct MissingKeyNotice: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let providerName: String
    @State private var key = ""
    @State private var checking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "key")
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(Theme.secondary)
                SecureField("\(providerName) key", text: $key, prompt: Text("Paste your \(providerName) key so \(agent.name) can think"))
                    .textFieldStyle(.plain)
                    .font(Theme.rowDetail)
                    .labelsHidden()
                    .onSubmit(save)
                ZStack {
                    if checking { ProgressView().controlSize(.small) }
                    Button("Save", action: save)
                        .buttonStyle(.pill)
                        .opacity(checking ? 0 : 1)
                        .disabled(checking || key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .fixedSize()
                SettingsLink {
                    Text("Settings")
                }
                .buttonStyle(TextLinkStyle(color: Theme.secondary))
                .help("Other brains, keys and tools on this Mac")
            }
            if let problem {
                Text(problem)
                    .font(Theme.meta)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
                    .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(Theme.settle, value: problem)
    }

    private func save() {
        let pasted = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else { return }
        problem = nil
        checking = true
        Task {
            do {
                try model.setAPIKey(pasted, for: agent.providerID)
                if let failure = await model.checkConnection(agent.providerID) {
                    problem = "Saved, but \(providerName) said: \(failure)"
                } else {
                    key = ""
                }
            } catch {
                problem = error.localizedDescription
            }
            checking = false
        }
    }
}
