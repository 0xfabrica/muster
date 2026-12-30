import MusterCore
import SwiftUI

/// Compact floating find bar (`⌘F`) for stepping through matches inside a teammate chat or room.
struct ConversationFindBar: View {
    @Binding var query: String
    let matchCount: Int
    let activeIndex: Int
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void
    @FocusState private var focused: Bool

    private var counterText: String {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        guard matchCount > 0 else { return "No matches" }
        return "\(activeIndex + 1) of \(matchCount)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(Theme.tertiary)

            TextField("Find in conversation…", text: $query)
                .textFieldStyle(.plain)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.text)
                .focused($focused)
                .frame(width: 190)
                .onSubmit { onNext() }
                .onKeyPress(.escape) {
                    onClose()
                    return .handled
                }

            if !counterText.isEmpty {
                Text(counterText)
                    .font(Theme.meta.monospacedDigit())
                    .foregroundStyle(matchCount == 0 ? Theme.danger : Theme.tertiary)
                    .fixedSize()
            }

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.quiet)
                .clickable()
                .help("Clear search")
            }

            Divider().frame(height: 14)

            FindNavButton(symbol: "chevron.up", help: "Previous match (⇧⌘G)", enabled: matchCount > 0, action: onPrevious)
            FindNavButton(symbol: "chevron.down", help: "Next match (⌘G)", enabled: matchCount > 0, action: onNext)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(Theme.Glyph.dismiss)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(PressableStyle())
            .clickable()
            .help("Close Find (Esc)")
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .onAppear { focused = true }
    }
}

private struct FindNavButton: View {
    let symbol: String
    let help: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(enabled ? (hovering ? Theme.text : Theme.secondary) : Theme.tertiary.opacity(0.45))
                .frame(width: 22, height: 22)
                .background(Theme.hover.shown(when: hovering && enabled), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable(enabled)
        .help(help)
    }
}
