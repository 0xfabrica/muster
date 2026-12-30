import MusterCore
import SwiftUI

/// One circle that swaps its icon between send and stop, never resizing.
struct SendButton: View {
    enum Mode { case send, stop, dictate }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let mode: Mode
    let enabled: Bool
    var accentTint: Tint? = nil
    var subtle: Bool = false
    let action: () -> Void

    var body: some View {
        let fill: Color = subtle
            ? (hovering ? Theme.Conversation.buttonHover : Theme.Conversation.buttonFill)
            : Theme.userBubble(for: accentTint).opacity(enabled ? (hovering ? Theme.Conversation.sendHover : 1) : 0.18)
        let fg: Color = subtle ? Theme.secondary : Theme.userBubbleText(for: accentTint)
        Button(action: action) {
            ZStack {
                glyph(.send) { Image(systemName: "arrow.up").font(Theme.Glyph.send) }
                glyph(.stop) { RoundedRectangle(cornerRadius: 2, style: .continuous).frame(width: 9, height: 9) }
                glyph(.dictate) { Image(systemName: "mic.fill").font(Theme.Glyph.dictate) }
            }
            .foregroundStyle(fg)
            .frame(width: Theme.Conversation.button, height: Theme.Conversation.button)
            .background(fill, in: Circle())
            .frame(width: Theme.Conversation.target, height: Theme.Conversation.target)
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .keyboardShortcut(mode == .stop ? KeyboardShortcut(".", modifiers: .command) : nil)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(reduceMotion ? nil : Theme.settle, value: mode)
        .animation(Theme.quick, value: enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private var help: String {
        switch mode {
        case .send: "Send (↩)"
        case .stop: "Stop (⌘.)"
        case .dictate: "Dictate"
        }
    }

    /// One of the three glyphs, morphing in and out without moving the circle.
    private func glyph<Content: View>(_ shown: Mode, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .opacity(mode == shown ? 1 : 0)
            .scaleEffect(mode == shown ? 1 : 0.25)
            .blur(radius: mode == shown ? 0 : 4)
    }
}
